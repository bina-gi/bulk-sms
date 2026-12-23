import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Default inter-message delay in seconds (1..30 s). Overridden by Settings
/// when configured, otherwise defaults to 3 seconds (`SPEC 3.5`).
final defaultCampaignDelaySecondsProvider = Provider<int>((ref) => 3);
