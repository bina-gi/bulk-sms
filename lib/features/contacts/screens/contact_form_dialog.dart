import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/utils/phone_normalizer.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter/material.dart';

/// Callback invoked when submitting [ContactFormDialog].
typedef SubmitContactCallback =
    Future<void> Function({
      required String rawPhone,
      required String name,
      required String groupTag,
    });

/// Opens the Add / Edit contact dialog and runs [onSubmit] on confirmation.
Future<void> showContactFormDialog(
  BuildContext context, {
  Contact? existing,
  required SubmitContactCallback onSubmit,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) =>
        ContactFormDialog(existing: existing, onSubmit: onSubmit),
  );
}

/// Modal dialog for adding a new contact or editing an existing one.
class ContactFormDialog extends StatefulWidget {
  /// Creates a [ContactFormDialog].
  const ContactFormDialog({super.key, this.existing, required this.onSubmit});

  /// Contact to edit, or `null` when creating a new contact.
  final Contact? existing;

  /// Async persistence callback validated by the caller/controller.
  final SubmitContactCallback onSubmit;

  @override
  State<ContactFormDialog> createState() => _ContactFormDialogState();
}

class _ContactFormDialogState extends State<ContactFormDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _tagController;

  bool _isSaving = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.existing?.name ?? '');
    _phoneController = TextEditingController(
      text: widget.existing?.phoneNumber ?? '',
    );
    _tagController = TextEditingController(
      text: widget.existing?.groupTag ?? '',
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _tagController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSaving || !(_formKey.currentState?.validate() ?? false)) {
      return;
    }

    setState(() {
      _isSaving = true;
      _submitError = null;
    });

    try {
      await widget.onSubmit(
        rawPhone: _phoneController.text,
        name: _nameController.text,
        groupTag: _tagController.text,
      );
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      final appError = AppException.from(error);
      if (mounted) {
        setState(() {
          _isSaving = false;
          _submitError = appError.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.existing != null;
    final colors = Theme.of(context).colorScheme;

    return AlertDialog(
      title: Text(isEditing ? 'Edit Contact' : 'Add Contact'),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _phoneController,
                enabled: !_isSaving,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Phone Number *',
                  hintText: '09XXXXXXXX or +2519XXXXXXXX',
                ),
                validator: (value) {
                  final result = PhoneNormalizer.normalize(value ?? '');
                  return result.isValid ? null : result.error!.message;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _nameController,
                enabled: !_isSaving,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name (Optional)'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _tagController,
                enabled: !_isSaving,
                decoration: const InputDecoration(
                  labelText: 'Group / Tag (Optional)',
                ),
              ),
              if (_submitError != null) ...[
                const SizedBox(height: 12),
                Text(
                  _submitError!,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: colors.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _isSaving ? null : _submit,
          child: Text(isEditing ? 'Save' : 'Add'),
        ),
      ],
    );
  }
}
