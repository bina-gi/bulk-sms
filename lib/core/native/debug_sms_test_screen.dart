import 'dart:async';

import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/core/utils/phone_normalizer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Debug-only screen for verifying SIM discovery, permissions, and single
/// test SMS dispatch per SIM. Never exposed in release builds (`kDebugMode`).
class DebugSmsTestScreen extends ConsumerStatefulWidget {
  /// Creates a [DebugSmsTestScreen].
  const DebugSmsTestScreen({super.key});

  @override
  ConsumerState<DebugSmsTestScreen> createState() => _DebugSmsTestScreenState();
}

class _DebugSmsTestScreenState extends ConsumerState<DebugSmsTestScreen> {
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _messageController = TextEditingController(
    text: 'Bulk SMS test message',
  );

  SmsPermissionStatus? _permissions;
  List<SimInfo> _sims = const [];
  int? _selectedSubId;
  bool _isBusy = false;
  String? _statusMessage;
  Timer? _tickerTimer;
  int _tickCount = 0;
  bool _tickerRunning = false;
  final List<SmsDispatchEvent> _eventLog = [];
  StreamSubscription<SmsDispatchEvent>? _eventSub;

  @override
  void initState() {
    super.initState();
    if (kDebugMode) {
      _eventSub = ref.read(smsBridgeProvider).events.listen((event) {
        if (!mounted) {
          return;
        }
        setState(() => _eventLog.insert(0, event));
      });
      Future.microtask(_refreshStatusAndSims);
    }
  }

  @override
  void dispose() {
    _tickerTimer?.cancel();
    _eventSub?.cancel();
    _phoneController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _refreshStatusAndSims() async {
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    try {
      final permissionService = ref.read(smsPermissionServiceProvider);
      final perms = await permissionService.checkPermissions();
      List<SimInfo> sims = const [];
      if (perms.phoneStateGranted) {
        sims = await ref.read(smsBridgeProvider).getAvailableSims();
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _permissions = perms;
        _sims = sims;
        _selectedSubId = sims.any((s) => s.subscriptionId == _selectedSubId)
            ? _selectedSubId
            : (sims.isNotEmpty ? sims.first.subscriptionId : null);
        _isBusy = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _isBusy = false;
        _statusMessage = AppException.from(error).message;
      });
    }
  }

  Future<void> _startTestTicker() async {
    if (_tickerRunning) {
      return;
    }
    const maxTicks = 120;
    try {
      await ref
          .read(smsPermissionServiceProvider)
          .requestNotificationPermission();
      await ref
          .read(smsBridgeProvider)
          .startForegroundService(
            title: 'Bulk SMS Ticker Test',
            text: 'Tick 0 / $maxTicks — lock screen or swipe to verify',
            progress: 0,
            max: maxTicks,
          );
      if (!mounted) {
        return;
      }
      setState(() {
        _tickCount = 0;
        _tickerRunning = true;
      });
      _tickerTimer?.cancel();
      _tickerTimer = Timer.periodic(const Duration(seconds: 1), (timer) async {
        final next = _tickCount + 1;
        if (next > maxTicks) {
          await _stopTestTicker();
          return;
        }
        if (mounted) {
          setState(() => _tickCount = next);
        }
        try {
          await ref
              .read(smsBridgeProvider)
              .updateNotification(
                title: 'Bulk SMS Ticker Test',
                text: 'Tick $next / $maxTicks — lock screen or swipe to verify',
                progress: next,
                max: maxTicks,
              );
        } catch (error) {
          _tickerTimer?.cancel();
          if (mounted) {
            setState(() {
              _tickerRunning = false;
              _statusMessage = AppException.from(error).message;
            });
          }
        }
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _statusMessage = AppException.from(error).message);
    }
  }

  Future<void> _stopTestTicker() async {
    _tickerTimer?.cancel();
    _tickerTimer = null;
    await ref.read(smsBridgeProvider).stopForegroundService();
    if (!mounted) {
      return;
    }
    setState(() => _tickerRunning = false);
  }

  Future<void> _requestPermissions() async {
    final perms = await ref
        .read(smsPermissionServiceProvider)
        .requestPermissions();
    if (!mounted) {
      return;
    }
    setState(() => _permissions = perms);
    await _refreshStatusAndSims();
  }

  Future<void> _sendTestSms() async {
    if (_isBusy) {
      return;
    }
    final normalized = PhoneNormalizer.normalize(_phoneController.text);
    if (!normalized.isValid) {
      setState(() => _statusMessage = normalized.error!.message);
      return;
    }
    final subId = _selectedSubId;
    if (subId == null) {
      setState(() => _statusMessage = 'Select a SIM card first.');
      return;
    }
    final body = _messageController.text;
    if (body.isEmpty) {
      setState(() => _statusMessage = 'Enter a test message.');
      return;
    }

    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });

    final nowId = DateTime.now().millisecondsSinceEpoch;
    try {
      await ref
          .read(smsBridgeProvider)
          .sendSms(
            logId: nowId,
            attemptId: nowId,
            phoneNumber: normalized.normalized!,
            message: body,
            subscriptionId: subId,
          );
      if (!mounted) {
        return;
      }
      setState(() {
        _isBusy = false;
        _statusMessage = 'Dispatched attempt $nowId via subscription $subId.';
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _isBusy = false;
        _statusMessage = AppException.from(error).message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!kDebugMode) {
      return const SizedBox.shrink();
    }

    final perms = _permissions;
    return Scaffold(
      appBar: AppBar(title: const Text('Debug SMS Test')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Permissions',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'SEND_SMS: ${perms?.sendSmsGranted ?? false} • '
                    'READ_PHONE_STATE: ${perms?.phoneStateGranted ?? false} • '
                    'NOTIFICATIONS: ${perms?.notificationGranted ?? false}',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton.tonal(
                        onPressed: _isBusy ? null : _requestPermissions,
                        child: const Text('Request Permissions'),
                      ),
                      TextButton(
                        onPressed: () => ref
                            .read(smsPermissionServiceProvider)
                            .openAppSettings(),
                        child: const Text('App Settings'),
                      ),
                      TextButton(
                        onPressed: _isBusy ? null : _refreshStatusAndSims,
                        child: const Text('Refresh SIMs'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Detected SIMs (${_sims.length})',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (_sims.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('No active SIMs detected.'),
                    )
                  else
                    for (final sim in _sims)
                      RadioListTile<int>(
                        value: sim.subscriptionId,
                        groupValue: _selectedSubId,
                        onChanged: (value) =>
                            setState(() => _selectedSubId = value),
                        title: Text(sim.label),
                        subtitle: Text(
                          'subId=${sim.subscriptionId}, slot=${sim.slotIndex}',
                        ),
                      ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _phoneController,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Recipient Phone (+251 / 09 / 07)',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _messageController,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Test Message'),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _isBusy ? null : _sendTestSms,
            child: const Text('Send Test SMS'),
          ),
          if (_statusMessage != null) ...[
            const SizedBox(height: 8),
            Text(_statusMessage!),
          ],
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Foreground Ticker Test',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _tickerRunning
                        ? 'Ticker running: tick $_tickCount'
                        : 'Ticker stopped (last tick: $_tickCount)',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton.tonal(
                        onPressed: _tickerRunning ? null : _startTestTicker,
                        child: const Text('Start Test Ticker'),
                      ),
                      TextButton(
                        onPressed: _tickerRunning ? _stopTestTicker : null,
                        child: const Text('Stop Test Ticker'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('Native Events', style: Theme.of(context).textTheme.titleMedium),
          for (final event in _eventLog)
            ListTile(
              dense: true,
              title: Text(
                'log=${event.logId} attempt=${event.attemptId}: ${event.status.channelValue}',
              ),
              subtitle: event.errorCode != null
                  ? Text(event.errorCode!.dbValue)
                  : null,
            ),
        ],
      ),
    );
  }
}
