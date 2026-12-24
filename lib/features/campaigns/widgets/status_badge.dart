import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:flutter/material.dart';

/// Semantic tone used by [StatusBadge] when rendering campaign or failure states.
enum StatusBadgeTone {
  /// Active dispatch (`Running`).
  running,

  /// Temporarily halted (`Paused`).
  paused,

  /// Finished (`Completed`).
  completed,

  /// Stopped permanently (`Cancelled`).
  cancelled,

  /// Neutral state (for example `Draft`).
  neutral,

  /// Failure state (`Failed`).
  failed,
}

/// Color specification for [StatusBadge] in a given theme brightness.
@immutable
class StatusBadgeColors {
  /// Creates a [StatusBadgeColors] tuple.
  const StatusBadgeColors({
    required this.background,
    required this.foreground,
    required this.border,
  });

  /// Pill fill color.
  final Color background;

  /// Label text color.
  final Color foreground;

  /// 1 dp outline border color.
  final Color border;
}

/// Rounded pill badge displaying a campaign or delivery status with 1 dp border
/// and light/dark high-contrast palettes.
class StatusBadge extends StatelessWidget {
  /// Creates a [StatusBadge] directly from a [label] and [tone].
  const StatusBadge({
    super.key,
    required this.label,
    required this.tone,
    this.semanticsLabel,
  });

  /// Creates a [StatusBadge] mapped from a [CampaignStatus].
  factory StatusBadge.fromCampaignStatus(CampaignStatus status, {Key? key}) {
    final (label, tone) = switch (status) {
      CampaignStatus.running => ('Running', StatusBadgeTone.running),
      CampaignStatus.paused => ('Paused', StatusBadgeTone.paused),
      CampaignStatus.completed => ('Completed', StatusBadgeTone.completed),
      CampaignStatus.cancelled => ('Cancelled', StatusBadgeTone.cancelled),
      CampaignStatus.draft => ('Draft', StatusBadgeTone.neutral),
    };
    return StatusBadge(
      key: key,
      label: label,
      tone: tone,
      semanticsLabel: 'Status: $label',
    );
  }

  /// Visible pill text.
  final String label;

  /// Color tone determining background, text, and border colors.
  final StatusBadgeTone tone;

  /// Optional accessibility label announced to screen readers.
  final String? semanticsLabel;

  /// Resolves the [StatusBadgeColors] for [tone] and [brightness].
  static StatusBadgeColors colorsFor(
    StatusBadgeTone tone,
    Brightness brightness,
  ) {
    if (brightness == Brightness.dark) {
      return switch (tone) {
        StatusBadgeTone.running => const StatusBadgeColors(
          background: Color(0xFF0D2B4E),
          foreground: Color(0xFF90CAF9),
          border: Color(0xFF1E88E5),
        ),
        StatusBadgeTone.paused => const StatusBadgeColors(
          background: Color(0xFF3E2700),
          foreground: Color(0xFFFFD54F),
          border: Color(0xFFFFB300),
        ),
        StatusBadgeTone.completed => const StatusBadgeColors(
          background: Color(0xFF0D3314),
          foreground: Color(0xFFA5D6A7),
          border: Color(0xFF43A047),
        ),
        StatusBadgeTone.cancelled ||
        StatusBadgeTone.neutral => const StatusBadgeColors(
          background: Color(0xFF2C2C2C),
          foreground: Color(0xFFE0E0E0),
          border: Color(0xFF616161),
        ),
        StatusBadgeTone.failed => const StatusBadgeColors(
          background: Color(0xFF4A1114),
          foreground: Color(0xFFEF9A9A),
          border: Color(0xFFE53935),
        ),
      };
    }

    return switch (tone) {
      StatusBadgeTone.running => const StatusBadgeColors(
        background: Color(0xFFE3F2FD),
        foreground: Color(0xFF0D47A1),
        border: Color(0xFF90CAF9),
      ),
      StatusBadgeTone.paused => const StatusBadgeColors(
        background: Color(0xFFFFF8E1),
        foreground: Color(0xFF8A4B00),
        border: Color(0xFFFFD54F),
      ),
      StatusBadgeTone.completed => const StatusBadgeColors(
        background: Color(0xFFE8F5E9),
        foreground: Color(0xFF1B5E20),
        border: Color(0xFFA5D6A7),
      ),
      StatusBadgeTone.cancelled ||
      StatusBadgeTone.neutral => const StatusBadgeColors(
        background: Color(0xFFF5F5F5),
        foreground: Color(0xFF424242),
        border: Color(0xFFBDBDBD),
      ),
      StatusBadgeTone.failed => const StatusBadgeColors(
        background: Color(0xFFFFEBEE),
        foreground: Color(0xFFB71C1C),
        border: Color(0xFFEF9A9A),
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final palette = colorsFor(tone, brightness);

    return Semantics(
      label: semanticsLabel ?? 'Status: $label',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.background,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: palette.border, width: 1),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: palette.foreground,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
