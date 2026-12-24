import 'dart:math' as math;

import 'package:bulk_sms/core/constants/app_limits.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/core/utils/sms_segment_counter.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/composer/providers/composer_providers.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Single editable message draft inside the campaign composer.
final class ComposerMessageDraft {
  /// Creates a [ComposerMessageDraft].
  const ComposerMessageDraft({required this.id, required this.body});

  /// Stable local identifier for preserving widget/controller identity.
  final int id;

  /// Raw message template text (may include `{name}`).
  final String body;

  /// Segment breakdown computed on the raw template text.
  SmsSegmentInfo get segmentInfo => SmsSegmentCounter.analyze(body);

  /// Returns a copy with updated [body].
  ComposerMessageDraft copyWith({String? body}) =>
      ComposerMessageDraft(id: id, body: body ?? this.body);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComposerMessageDraft &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          body == other.body;

  @override
  int get hashCode => Object.hash(id, body);
}

/// Result returned when attempting to start a campaign from Compose.
sealed class ComposeStartOutcome {
  const ComposeStartOutcome();
}

/// Campaign was persisted and handed off cleanly to `QueueEngine`.
final class ComposeStartSucceeded extends ComposeStartOutcome {
  /// Creates a [ComposeStartSucceeded].
  const ComposeStartSucceeded(this.campaignId);

  /// Newly created campaign ID.
  final int campaignId;
}

/// Required Android SMS/phone permissions were denied.
final class ComposeStartPermissionDenied extends ComposeStartOutcome {
  /// Creates a [ComposeStartPermissionDenied].
  const ComposeStartPermissionDenied({required this.permanentlyDenied});

  /// Whether Android permanently denied permission (requires App Settings).
  final bool permanentlyDenied;
}

/// Validation or runtime precondition prevented starting.
final class ComposeStartFailed extends ComposeStartOutcome {
  /// Creates a [ComposeStartFailed].
  const ComposeStartFailed(this.message);

  /// User-facing explanation.
  final String message;
}

/// Prefill payload used when opening the composer to resend a finished campaign.
final class ComposePrefill {
  /// Creates a [ComposePrefill].
  const ComposePrefill({
    required this.title,
    required this.messageBodies,
    required this.simMode,
    this.simSubscriptionId,
    required this.delaySeconds,
    this.excludedArchivedCount = 0,
    this.isResend = true,
  });

  /// Prefilled editable campaign title.
  final String title;

  /// Ordered editable message templates.
  final List<String> messageBodies;

  /// Prefilled SIM mode.
  final SimMode simMode;

  /// Prefilled single-SIM subscription ID when [simMode] is [SimMode.single].
  final int? simSubscriptionId;

  /// Prefilled inter-message delay in seconds.
  final int delaySeconds;

  /// Number of archived contacts excluded while building recipients.
  final int excludedArchivedCount;

  /// Whether this session is resending an earlier campaign (displays duplicate warning).
  final bool isResend;
}

/// Immutable state driving `ComposeCampaignScreen`.
final class ComposeCampaignState {
  /// Creates a [ComposeCampaignState].
  const ComposeCampaignState({
    this.contacts = const [],
    this.title = '',
    this.messages = const [ComposerMessageDraft(id: 1, body: '')],
    this.availableSims = const [],
    this.simMode = SimMode.single,
    this.selectedSubscriptionId,
    this.delaySeconds = 3,
    this.remainingDailyAllowance = kDailySmsLimit,
    this.dailyLimit = kDailySmsLimit,
    this.excludedArchivedCount = 0,
    this.isResend = false,
    this.isLoading = true,
    this.isSubmitting = false,
    this.permissionStatus,
    this.errorMessage,
  });

  /// Active selected recipient contacts.
  final List<Contact> contacts;

  /// Editable campaign title.
  final String title;

  /// Ordered list of 1..N message cards.
  final List<ComposerMessageDraft> messages;

  /// Active SIM cards returned by Android `SubscriptionManager`.
  final List<SimInfo> availableSims;

  /// Selected SIM routing mode (`single` or `alternate`).
  final SimMode simMode;

  /// Chosen `subscriptionId` when [simMode] is [SimMode.single].
  final int? selectedSubscriptionId;

  /// Delay in seconds (`1..30`) between SMS dispatches.
  final int delaySeconds;

  /// Remaining SMS attempts available in the current local calendar day.
  final int remainingDailyAllowance;

  /// Configured daily send cap ([kDailySmsLimit]).
  final int dailyLimit;

  /// Archived contacts omitted when prefilling a resend campaign.
  final int excludedArchivedCount;

  /// True when opened from a finished campaign's Resend flow.
  final bool isResend;

  /// Whether initial contacts/SIM/quota loading is in progress.
  final bool isLoading;

  /// True while creating & starting the campaign (blocks double taps).
  final bool isSubmitting;

  /// Latest permission snapshot.
  final SmsPermissionStatus? permissionStatus;

  /// Optional non-fatal load or submit error message.
  final String? errorMessage;

  /// Number of selected active recipients.
  int get recipientCount => contacts.length;

  /// True when exactly 1 active SIM is present (locks routing; hides alternate).
  bool get isSingleSimLocked => availableSims.length == 1;

  /// True when 2+ active SIMs allow alternating split mode.
  bool get allowsAlternateSim => availableSims.length >= 2;

  /// Total individual SMS queue entries (`contacts x messages`).
  int get totalQueuedMessages => contacts.length * messages.length;

  /// Total estimated SMS segments across all recipients and message cards.
  int get totalEstimatedSegments {
    if (contacts.isEmpty || messages.isEmpty) {
      return 0;
    }
    var total = 0;
    for (final draft in messages) {
      final body = draft.body;
      if (body.trim().isEmpty) {
        continue;
      }
      if (!body.contains('{name}')) {
        final segs = math.max(1, draft.segmentInfo.segmentCount);
        total += segs * contacts.length;
      } else {
        for (final contact in contacts) {
          final segs = math.max(
            1,
            SmsSegmentCounter.analyzeWithPlaceholders(
              body,
              name: contact.name,
            ).segmentCount,
          );
          total += segs;
        }
      }
    }
    return total;
  }

  /// True when queued messages exceed [remainingDailyAllowance] for today.
  bool get exceedsDailyAllowance =>
      totalQueuedMessages > 0 && totalQueuedMessages > remainingDailyAllowance;

  /// First validation blocker preventing start, or `null` when valid.
  String? get validationMessage {
    if (contacts.isEmpty) {
      return 'Select at least one active recipient to start.';
    }
    if (title.trim().isEmpty) {
      return 'Enter a campaign title.';
    }
    if (messages.isEmpty || messages.any((m) => m.body.trim().isEmpty)) {
      return 'Every message card must contain non-empty text.';
    }
    if (availableSims.isEmpty) {
      return 'No active SIM card detected. Grant phone permission or insert a SIM.';
    }
    if (simMode == SimMode.alternate && availableSims.length < 2) {
      return 'Alternate SIM mode requires at least 2 active SIM cards.';
    }
    if (simMode == SimMode.single &&
        (selectedSubscriptionId == null ||
            !availableSims.any(
              (s) => s.subscriptionId == selectedSubscriptionId,
            ))) {
      return 'Select a SIM card.';
    }
    return null;
  }

  /// Whether the Start Sending button should be enabled.
  bool get canStart => !isLoading && !isSubmitting && validationMessage == null;

  /// Returns a copy with updated fields.
  ComposeCampaignState copyWith({
    List<Contact>? contacts,
    String? title,
    List<ComposerMessageDraft>? messages,
    List<SimInfo>? availableSims,
    SimMode? simMode,
    int? selectedSubscriptionId,
    bool clearSelectedSubscriptionId = false,
    int? delaySeconds,
    int? remainingDailyAllowance,
    int? dailyLimit,
    int? excludedArchivedCount,
    bool? isResend,
    bool? isLoading,
    bool? isSubmitting,
    SmsPermissionStatus? permissionStatus,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return ComposeCampaignState(
      contacts: contacts ?? this.contacts,
      title: title ?? this.title,
      messages: messages ?? this.messages,
      availableSims: availableSims ?? this.availableSims,
      simMode: simMode ?? this.simMode,
      selectedSubscriptionId: clearSelectedSubscriptionId
          ? null
          : (selectedSubscriptionId ?? this.selectedSubscriptionId),
      delaySeconds: delaySeconds ?? this.delaySeconds,
      remainingDailyAllowance:
          remainingDailyAllowance ?? this.remainingDailyAllowance,
      dailyLimit: dailyLimit ?? this.dailyLimit,
      excludedArchivedCount:
          excludedArchivedCount ?? this.excludedArchivedCount,
      isResend: isResend ?? this.isResend,
      isLoading: isLoading ?? this.isLoading,
      isSubmitting: isSubmitting ?? this.isSubmitting,
      permissionStatus: permissionStatus ?? this.permissionStatus,
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Controller managing validation, message list edits, SIM routing rules,
/// permission checks, and campaign creation via [QueueEngine].
class ComposeCampaignController extends Notifier<ComposeCampaignState> {
  int _nextDraftId = 2;
  bool _initialized = false;

  @override
  ComposeCampaignState build() => const ComposeCampaignState();

  /// Loads selected [selectedContactIds], default delay/title (or [prefill] for
  /// resending a finished campaign), daily quota, and active SIM cards.
  Future<void> initialize(
    Set<int> selectedContactIds, {
    ComposePrefill? prefill,
  }) async {
    if (_initialized) {
      return;
    }
    _initialized = true;

    final now = ref.read(queueClockProvider).now().toLocal();
    final fallbackDelay = ref
        .read(defaultCampaignDelaySecondsProvider)
        .clamp(1, 30);
    final engine = ref.read(queueEngineProvider);
    final contactRepo = ref.read(contactRepositoryProvider);
    final settingsRepo = ref.read(settingsRepositoryProvider);

    final initialDrafts = prefill != null && prefill.messageBodies.isNotEmpty
        ? [
            for (final body in prefill.messageBodies)
              ComposerMessageDraft(id: _nextDraftId++, body: body),
          ]
        : const [ComposerMessageDraft(id: 1, body: '')];
    if (prefill == null) {
      _nextDraftId = 2;
    }

    state = state.copyWith(
      title: prefill?.title ?? _formatAutoTitle(now),
      messages: initialDrafts,
      simMode: prefill?.simMode ?? SimMode.single,
      selectedSubscriptionId: prefill?.simSubscriptionId,
      delaySeconds: (prefill?.delaySeconds ?? fallbackDelay).clamp(1, 30),
      dailyLimit: engine.dailySendLimit,
      excludedArchivedCount: prefill?.excludedArchivedCount ?? 0,
      isResend: prefill?.isResend ?? false,
      isLoading: true,
      clearErrorMessage: true,
    );

    try {
      final storedDelay = await settingsRepo.getDefaultDelaySeconds();
      final effectiveDelay = prefill != null
          ? prefill.delaySeconds.clamp(1, 30)
          : (storedDelay ?? fallbackDelay).clamp(1, 30);
      final contacts = await contactRepo.findByIds(selectedContactIds);
      final usedToday = await engine.getAttemptsTodayCount();
      final remaining = math.max(0, engine.dailySendLimit - usedToday);

      if (!ref.mounted) {
        return;
      }

      final (sims, perms, simError) = await _loadPermissionsAndSims();
      if (!ref.mounted) {
        return;
      }

      state = _applySimRules(
        state.copyWith(
          contacts: contacts,
          delaySeconds: effectiveDelay,
          remainingDailyAllowance: remaining,
          permissionStatus: perms,
          isLoading: false,
          errorMessage: simError,
          clearErrorMessage: simError == null,
        ),
        sims,
      );
    } catch (error) {
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        errorMessage: AppException.from(error).message,
      );
    }
  }

  /// Replaces the editable recipient [contacts] list.
  void setRecipients(List<Contact> contacts) {
    state = state.copyWith(
      contacts: List<Contact>.unmodifiable(contacts),
      clearErrorMessage: true,
    );
  }

  /// Requests permissions if missing and refreshes active SIM cards and quota.
  Future<void> refreshPermissionsAndSims({bool requestIfDenied = false}) async {
    final permService = ref.read(smsPermissionServiceProvider);
    final engine = ref.read(queueEngineProvider);

    try {
      var perms = await permService.checkPermissions();
      if (requestIfDenied && !perms.allGranted) {
        perms = await permService.requestPermissions();
      }
      final usedToday = await engine.getAttemptsTodayCount();
      final remaining = math.max(0, engine.dailySendLimit - usedToday);
      final (sims, resolvedPerms, simError) = await _loadPermissionsAndSims(
        prechecked: perms,
      );
      if (!ref.mounted) {
        return;
      }
      state = _applySimRules(
        state.copyWith(
          remainingDailyAllowance: remaining,
          permissionStatus: resolvedPerms,
          errorMessage: simError,
          clearErrorMessage: simError == null,
        ),
        sims,
      );
    } catch (error) {
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(errorMessage: AppException.from(error).message);
    }
  }

  /// Updates the editable campaign title.
  void setTitle(String title) {
    state = state.copyWith(title: title, clearErrorMessage: true);
  }

  /// Appends a new empty message card.
  void addMessage() {
    final next = [
      ...state.messages,
      ComposerMessageDraft(id: _nextDraftId++, body: ''),
    ];
    state = state.copyWith(messages: next, clearErrorMessage: true);
  }

  /// Removes the message card at [index] when more than one card exists.
  void removeMessage(int index) {
    if (state.messages.length <= 1 ||
        index < 0 ||
        index >= state.messages.length) {
      return;
    }
    final next = List<ComposerMessageDraft>.of(state.messages)..removeAt(index);
    state = state.copyWith(messages: next, clearErrorMessage: true);
  }

  /// Moves a message card from [fromIndex] to [toIndex].
  void moveMessage(int fromIndex, int toIndex) {
    if (fromIndex < 0 ||
        fromIndex >= state.messages.length ||
        toIndex < 0 ||
        toIndex >= state.messages.length ||
        fromIndex == toIndex) {
      return;
    }
    final next = List<ComposerMessageDraft>.of(state.messages);
    final moved = next.removeAt(fromIndex);
    next.insert(toIndex, moved);
    state = state.copyWith(messages: next, clearErrorMessage: true);
  }

  /// Updates the template body of message card at [index].
  void updateMessageBody(int index, String body) {
    if (index < 0 || index >= state.messages.length) {
      return;
    }
    final next = List<ComposerMessageDraft>.of(state.messages);
    next[index] = next[index].copyWith(body: body);
    state = state.copyWith(messages: next, clearErrorMessage: true);
  }

  /// Selects a single active SIM subscription ID.
  void selectSingleSim(int subscriptionId) {
    if (!state.availableSims.any((s) => s.subscriptionId == subscriptionId)) {
      return;
    }
    state = state.copyWith(
      simMode: SimMode.single,
      selectedSubscriptionId: subscriptionId,
      clearErrorMessage: true,
    );
  }

  /// Enables alternate dual-SIM mode when 2+ active SIMs are available.
  void selectAlternateSim() {
    if (!state.allowsAlternateSim) {
      return;
    }
    state = state.copyWith(
      simMode: SimMode.alternate,
      clearSelectedSubscriptionId: true,
      clearErrorMessage: true,
    );
  }

  /// Sets inter-message dispatch delay in seconds (clamped 1..30).
  void setDelaySeconds(int seconds) {
    state = state.copyWith(
      delaySeconds: seconds.clamp(1, 30),
      clearErrorMessage: true,
    );
  }

  /// Checks permissions, validates state, creates campaign + queue atomically,
  /// and starts execution through [QueueEngine]. Blocks double submission.
  Future<ComposeStartOutcome> startCampaign() async {
    if (state.isSubmitting) {
      return const ComposeStartFailed('Campaign start is already in progress.');
    }

    final preValidation = state.validationMessage;
    if (preValidation != null) {
      state = state.copyWith(errorMessage: preValidation);
      return ComposeStartFailed(preValidation);
    }

    state = state.copyWith(isSubmitting: true, clearErrorMessage: true);

    try {
      final permService = ref.read(smsPermissionServiceProvider);
      var perms = await permService.checkPermissions();
      if (!perms.allGranted) {
        perms = await permService.requestPermissions();
      }
      if (!ref.mounted) {
        return const ComposeStartFailed('Cancelled.');
      }
      state = state.copyWith(permissionStatus: perms);
      if (!perms.allGranted) {
        state = state.copyWith(isSubmitting: false);
        return ComposeStartPermissionDenied(
          permanentlyDenied: perms.permanentlyDenied,
        );
      }

      final freshSims = await ref.read(smsBridgeProvider).getAvailableSims();
      if (!ref.mounted) {
        return const ComposeStartFailed('Cancelled.');
      }
      final updatedWithSims = _applySimRules(state, freshSims);
      state = updatedWithSims;
      final postSimValidation = updatedWithSims.validationMessage;
      if (postSimValidation != null) {
        state = state.copyWith(
          isSubmitting: false,
          errorMessage: postSimValidation,
        );
        return ComposeStartFailed(postSimValidation);
      }

      final List<SimInfo> chosenSims;
      if (updatedWithSims.simMode == SimMode.alternate) {
        chosenSims = updatedWithSims.availableSims;
      } else {
        final chosen = updatedWithSims.availableSims.firstWhere(
          (s) => s.subscriptionId == updatedWithSims.selectedSubscriptionId,
        );
        chosenSims = [chosen];
      }

      final campaignRepo = ref.read(campaignRepositoryProvider);
      final engine = ref.read(queueEngineProvider);
      final clock = ref.read(queueClockProvider);

      final created = await campaignRepo.createCampaignWithQueue(
        title: updatedWithSims.title.trim(),
        contacts: updatedWithSims.contacts,
        messageBodies: updatedWithSims.messages
            .map((m) => m.body)
            .toList(growable: false),
        simMode: updatedWithSims.simMode,
        sims: chosenSims,
        delayMs: updatedWithSims.delaySeconds * 1000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );

      final campaignId = created.campaign.id!;
      await engine.startCampaign(campaignId);

      if (ref.mounted) {
        state = state.copyWith(isSubmitting: false);
      }
      return ComposeStartSucceeded(campaignId);
    } catch (error) {
      final message = AppException.from(error).message;
      if (ref.mounted) {
        state = state.copyWith(isSubmitting: false, errorMessage: message);
      }
      return ComposeStartFailed(message);
    }
  }

  Future<(List<SimInfo>, SmsPermissionStatus?, String?)>
  _loadPermissionsAndSims({SmsPermissionStatus? prechecked}) async {
    final permService = ref.read(smsPermissionServiceProvider);
    final bridge = ref.read(smsBridgeProvider);

    SmsPermissionStatus? perms = prechecked;
    try {
      perms ??= await permService.checkPermissions();
    } on MissingPluginException {
      return (const <SimInfo>[], null, null);
    } on PlatformException catch (error) {
      return (const <SimInfo>[], null, error.message);
    }

    if (!perms.phoneStateGranted) {
      return (
        const <SimInfo>[],
        perms,
        'Grant Phone State permission to detect available SIM cards.',
      );
    }

    try {
      final sims = await bridge.getAvailableSims();
      return (sims, perms, null);
    } on AppPermissionException catch (error) {
      return (const <SimInfo>[], perms, error.message);
    } on MissingPluginException {
      return (const <SimInfo>[], perms, null);
    } catch (error) {
      return (const <SimInfo>[], perms, AppException.from(error).message);
    }
  }

  ComposeCampaignState _applySimRules(
    ComposeCampaignState base,
    List<SimInfo> sims,
  ) {
    if (sims.isEmpty) {
      return base.copyWith(
        availableSims: const [],
        simMode: SimMode.single,
        clearSelectedSubscriptionId: true,
      );
    }
    if (sims.length == 1) {
      return base.copyWith(
        availableSims: sims,
        simMode: SimMode.single,
        selectedSubscriptionId: sims.first.subscriptionId,
      );
    }

    if (base.simMode == SimMode.alternate) {
      return base.copyWith(
        availableSims: sims,
        simMode: SimMode.alternate,
        clearSelectedSubscriptionId: true,
      );
    }

    final validExisting = sims.any(
      (s) => s.subscriptionId == base.selectedSubscriptionId,
    );
    return base.copyWith(
      availableSims: sims,
      simMode: SimMode.single,
      selectedSubscriptionId: validExisting
          ? base.selectedSubscriptionId
          : sims.first.subscriptionId,
    );
  }

  static String _formatAutoTitle(DateTime local) {
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Campaign ${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }
}

/// Riverpod provider for [ComposeCampaignController].
final composeCampaignControllerProvider =
    NotifierProvider.autoDispose<
      ComposeCampaignController,
      ComposeCampaignState
    >(ComposeCampaignController.new);
