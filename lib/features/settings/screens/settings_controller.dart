import 'dart:async';

import 'package:bulk_sms/core/constants/app_limits.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_history_controller.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/composer/providers/composer_providers.dart';
import 'package:bulk_sms/features/contacts/screens/contacts_controller.dart';
import 'package:bulk_sms/features/settings/data/settings_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Application version string matching `pubspec.yaml` (`version: 1.0.0+1`).
final appVersionProvider = Provider<String>((ref) => '1.0.0+1');

/// Injectable [BackupSaveGateway] provider.
final backupSaveGatewayProvider = Provider<BackupSaveGateway>(
  (ref) => const FilePickerBackupSaveGateway(),
);

/// Immutable state driving [SettingsScreen].
final class SettingsState {
  /// Creates a [SettingsState].
  const SettingsState({
    this.defaultDelaySeconds = 3,
    this.permissionStatus,
    this.usedToday = 0,
    this.dailyLimit = kDailySmsLimit,
    this.isSending = false,
    this.isLoading = true,
    this.isBusy = false,
    this.appVersion = '1.0.0+1',
    this.errorMessage,
  });

  /// Persisted default delay in seconds (`1..30`).
  final int defaultDelaySeconds;

  /// Snapshot of runtime SMS, phone state, and notification permissions.
  final SmsPermissionStatus? permissionStatus;

  /// Number of `send_attempts` dispatched in the current local calendar day.
  final int usedToday;

  /// Daily send cap ([kDailySmsLimit]).
  final int dailyLimit;

  /// True when a campaign is actively sending (disables Clear Data & Backup).
  final bool isSending;

  /// True during initial load.
  final bool isLoading;

  /// True while backup or clear-data is running.
  final bool isBusy;

  /// App version label.
  final String appVersion;

  /// Optional non-fatal error message.
  final String? errorMessage;

  /// Returns a copy with updated fields.
  SettingsState copyWith({
    int? defaultDelaySeconds,
    SmsPermissionStatus? permissionStatus,
    int? usedToday,
    int? dailyLimit,
    bool? isSending,
    bool? isLoading,
    bool? isBusy,
    String? appVersion,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return SettingsState(
      defaultDelaySeconds: defaultDelaySeconds ?? this.defaultDelaySeconds,
      permissionStatus: permissionStatus ?? this.permissionStatus,
      usedToday: usedToday ?? this.usedToday,
      dailyLimit: dailyLimit ?? this.dailyLimit,
      isSending: isSending ?? this.isSending,
      isLoading: isLoading ?? this.isLoading,
      isBusy: isBusy ?? this.isBusy,
      appVersion: appVersion ?? this.appVersion,
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Controller for [SettingsScreen] managing preferences, permissions, daily
/// usage, SQLite backup export, and Clear Data cleanup.
class SettingsController extends Notifier<SettingsState> {
  StreamSubscription<QueueEngineState>? _engineSub;
  int _loadSeq = 0;

  @override
  SettingsState build() {
    final engine = ref.read(queueEngineProvider);
    _engineSub?.cancel();
    _engineSub = engine.stateStream.listen((engineState) {
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(isSending: engineState.isRunning);
      unawaited(_refreshUsageAndSending());
    });
    ref.onDispose(() {
      _engineSub?.cancel();
      _engineSub = null;
    });
    Future.microtask(() {
      if (_loadSeq == 0 && ref.mounted) {
        refresh();
      }
    });
    return SettingsState(
      defaultDelaySeconds: ref
          .read(defaultCampaignDelaySecondsProvider)
          .clamp(1, 30),
      appVersion: ref.read(appVersionProvider),
      dailyLimit: engine.dailySendLimit,
    );
  }

  /// Reloads persisted delay, permissions, daily usage, and active sending flag.
  Future<void> refresh() async {
    final seq = ++_loadSeq;
    try {
      final settingsRepo = ref.read(settingsRepositoryProvider);
      final engine = ref.read(queueEngineProvider);
      final campaignRepo = ref.read(campaignRepositoryProvider);
      final fallbackDelay = ref
          .read(defaultCampaignDelaySecondsProvider)
          .clamp(1, 30);

      final persistedDelay = await settingsRepo.getDefaultDelaySeconds();
      final usedToday = await engine.getAttemptsTodayCount();
      final dbHasRunning = await campaignRepo.hasRunningCampaign();
      final perms = await _checkPermissionsSafe();

      if (!ref.mounted || seq != _loadSeq) {
        return;
      }
      state = state.copyWith(
        defaultDelaySeconds: (persistedDelay ?? fallbackDelay).clamp(1, 30),
        permissionStatus: perms,
        usedToday: usedToday,
        dailyLimit: engine.dailySendLimit,
        isSending: engine.state.isRunning || dbHasRunning,
        isLoading: false,
        appVersion: ref.read(appVersionProvider),
        clearErrorMessage: true,
      );
    } catch (error) {
      if (!ref.mounted || seq != _loadSeq) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        errorMessage: AppException.from(error).message,
      );
    }
  }

  Future<void> _refreshUsageAndSending() async {
    try {
      final engine = ref.read(queueEngineProvider);
      final usedToday = await engine.getAttemptsTodayCount();
      final dbHasRunning = await ref
          .read(campaignRepositoryProvider)
          .hasRunningCampaign();
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        usedToday: usedToday,
        isSending: engine.state.isRunning || dbHasRunning,
      );
    } catch (_) {
      // Ignore transient refresh failure during active transitions.
    }
  }

  /// Updates and persists the default inter-message delay (`1..30` seconds).
  Future<void> updateDefaultDelay(int seconds) async {
    ++_loadSeq;
    final safeSeconds = seconds.clamp(1, 30);
    state = state.copyWith(
      defaultDelaySeconds: safeSeconds,
      clearErrorMessage: true,
    );
    try {
      await ref
          .read(settingsRepositoryProvider)
          .setDefaultDelaySeconds(
            safeSeconds,
            updatedAtMs: ref
                .read(queueClockProvider)
                .now()
                .millisecondsSinceEpoch,
          );
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
    }
  }

  /// Requests SMS, phone state, and notification permissions, then refreshes.
  Future<void> requestPermissions() async {
    try {
      final perms = await ref
          .read(smsPermissionServiceProvider)
          .requestPermissions();
      if (ref.mounted) {
        state = state.copyWith(
          permissionStatus: perms,
          clearErrorMessage: true,
        );
      }
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
    }
  }

  /// Opens Android App Settings and refreshes permission status afterward.
  Future<void> openAppSettings() async {
    try {
      await ref.read(smsPermissionServiceProvider).openAppSettings();
      await refresh();
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
    }
  }

  /// Safely exports a SQLite backup through the Android save dialog.
  Future<DatabaseBackupOutcome> exportDatabaseBackup() async {
    if (state.isBusy) {
      return const DatabaseBackupCancelled();
    }
    if (await _isActivelySending()) {
      const msg = 'Pause or stop sending before exporting a database backup.';
      state = state.copyWith(errorMessage: msg);
      throw const AppValidationException(msg);
    }

    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      return await ref
          .read(settingsRepositoryProvider)
          .exportBackup(
            saveGateway: ref.read(backupSaveGatewayProvider),
            now: ref.read(queueClockProvider).now(),
          );
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
      rethrow;
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  /// Permanently clears all database tables when sending is NOT active.
  Future<void> clearAllData() async {
    if (state.isBusy) {
      return;
    }
    if (await _isActivelySending()) {
      const msg = 'Cannot clear data while a campaign is sending.';
      state = state.copyWith(isSending: true, errorMessage: msg);
      throw const AppValidationException(msg);
    }

    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      await ref.read(settingsRepositoryProvider).clearAllData();
      if (!ref.mounted) {
        return;
      }
      await ref.read(contactsControllerProvider.notifier).refresh();
      await ref.read(campaignHistoryControllerProvider.notifier).refresh();
      await refresh();
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
      rethrow;
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  Future<bool> _isActivelySending() async {
    if (ref.read(queueEngineProvider).state.isRunning) {
      return true;
    }
    return ref.read(campaignRepositoryProvider).hasRunningCampaign();
  }

  Future<SmsPermissionStatus?> _checkPermissionsSafe() async {
    try {
      return await ref.read(smsPermissionServiceProvider).checkPermissions();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }
}

/// Riverpod provider for [SettingsController].
final settingsControllerProvider =
    NotifierProvider<SettingsController, SettingsState>(SettingsController.new);
