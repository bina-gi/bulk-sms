import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:flutter/material.dart';

/// Shared centered error presentation with an optional retry button.
class ErrorStateView extends StatelessWidget {
  /// Creates an [ErrorStateView].
  const ErrorStateView({
    super.key,
    required this.error,
    this.title = 'Something went wrong',
    this.retryLabel = 'Retry',
    this.onRetry,
  });

  /// Error object; [AppException] messages are extracted directly.
  final Object error;

  /// Heading shown above the error details.
  final String title;

  /// Label for the retry action button.
  final String retryLabel;

  /// Optional callback invoked when the retry button is pressed.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final appError = AppException.from(error);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 56, color: colors.error),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                appError.message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: Text(retryLabel),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
