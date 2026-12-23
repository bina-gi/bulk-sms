import 'package:flutter/material.dart';

/// Displays a modal confirmation dialog and returns `true` only if confirmed.
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  bool isDestructive = false,
  String? requiredConfirmationText,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => ConfirmDialog(
      title: title,
      message: message,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      isDestructive: isDestructive,
      requiredConfirmationText: requiredConfirmationText,
    ),
  );
  return result ?? false;
}

/// Reusable confirmation dialog supporting optional typed confirmation.
class ConfirmDialog extends StatefulWidget {
  /// Creates a [ConfirmDialog].
  const ConfirmDialog({
    super.key,
    required this.title,
    required this.message,
    this.confirmLabel = 'Confirm',
    this.cancelLabel = 'Cancel',
    this.isDestructive = false,
    this.requiredConfirmationText,
  });

  /// Dialog heading.
  final String title;

  /// Descriptive body text explaining the action.
  final String message;

  /// Label for the positive confirmation button.
  final String confirmLabel;

  /// Label for the cancel button.
  final String cancelLabel;

  /// Styles the confirmation button as destructive when `true`.
  final bool isDestructive;

  /// When non-null, the user must type this exact text to enable confirmation.
  final String? requiredConfirmationText;

  @override
  State<ConfirmDialog> createState() => _ConfirmDialogState();
}

class _ConfirmDialogState extends State<ConfirmDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _matchesRequiredText = false;

  @override
  void initState() {
    super.initState();
    _matchesRequiredText = widget.requiredConfirmationText == null;
    if (widget.requiredConfirmationText != null) {
      _controller.addListener(_onTextChanged);
    }
  }

  void _onTextChanged() {
    final expected = widget.requiredConfirmationText;
    final matches = expected == null || _controller.text.trim() == expected;
    if (matches != _matchesRequiredText) {
      setState(() => _matchesRequiredText = matches);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final requiredText = widget.requiredConfirmationText;

    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.message),
          if (requiredText != null) ...[
            const SizedBox(height: 16),
            Text(
              'Type "$requiredText" to confirm:',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(hintText: requiredText),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          onPressed: _matchesRequiredText
              ? () => Navigator.of(context).pop(true)
              : null,
          style: widget.isDestructive
              ? FilledButton.styleFrom(
                  backgroundColor: colors.error,
                  foregroundColor: colors.onError,
                )
              : null,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
