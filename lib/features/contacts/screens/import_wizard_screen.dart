import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/features/contacts/screens/import_wizard_controller.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Three-step wizard screen for importing contacts from `.csv` or `.xlsx`.
class ImportWizardScreen extends ConsumerWidget {
  /// Creates an [ImportWizardScreen].
  const ImportWizardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(importWizardControllerProvider);
    final controller = ref.read(importWizardControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Import Contacts')),
      body: switch (state.step) {
        ImportWizardStep.pickFile => _PickFileStep(
          state: state,
          onPickFile: controller.pickFile,
        ),
        ImportWizardStep.mapColumns => _MapColumnsStep(
          state: state,
          controller: controller,
        ),
        ImportWizardStep.importing => const LoadingView(
          message: 'Importing contacts...',
        ),
        ImportWizardStep.summary => _ImportSummaryStep(
          summary: state.summary!,
          onImportAnother: controller.reset,
          onDone: () => Navigator.of(context).maybePop(state.summary),
        ),
      },
    );
  }
}

class _PickFileStep extends StatelessWidget {
  const _PickFileStep({required this.state, required this.onPickFile});

  final ImportWizardState state;
  final VoidCallback onPickFile;

  @override
  Widget build(BuildContext context) {
    final error = state.error;

    if (state.isLoading) {
      return const LoadingView(message: 'Reading file...');
    }

    return Column(
      children: [
        if (error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: _ErrorBanner(error: error),
          ),
        Expanded(
          child: EmptyStateView(
            icon: Icons.upload_file_outlined,
            title: 'Import Contacts from CSV or Excel',
            subtitle:
                'Choose a .csv or .xlsx file from your device. No broad storage permission is required.',
            actionLabel: 'Choose CSV or Excel File',
            onAction: state.isLoading ? null : onPickFile,
          ),
        ),
      ],
    );
  }
}

class _MapColumnsStep extends StatelessWidget {
  const _MapColumnsStep({required this.state, required this.controller});

  final ImportWizardState state;
  final ImportWizardController controller;

  @override
  Widget build(BuildContext context) {
    final file = state.selectedFile!;
    final preview = state.preview!;
    final validationError = state.mappingValidationError;
    final error = state.error;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.description_outlined),
              title: Text(file.name),
              subtitle: Text(
                '${file.fileType.dbValue.toUpperCase()} • ${preview.totalColumnCount} columns',
              ),
              trailing: TextButton(
                onPressed: state.isLoading ? null : controller.pickFile,
                child: const Text('Change'),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (error != null) ...[
            _ErrorBanner(error: error),
            const SizedBox(height: 12),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('First row is header'),
            value: state.hasHeader,
            onChanged: state.isLoading ? null : controller.toggleHasHeader,
          ),
          const SizedBox(height: 8),
          Text(
            'Preview (first ${ImportPreview.maxPreviewRows} rows)',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          _PreviewTable(preview: preview),
          const SizedBox(height: 16),
          _ColumnDropdown(
            label: 'Phone Number (Required)',
            value: state.phoneColumnIndex,
            headers: preview.headers,
            includeNoneOption: true,
            noneLabel: 'Select phone column',
            onChanged: state.isLoading ? null : controller.setPhoneColumn,
          ),
          const SizedBox(height: 12),
          _ColumnDropdown(
            label: 'Name (Optional)',
            value: state.nameColumnIndex,
            headers: preview.headers,
            includeNoneOption: true,
            noneLabel: 'None (leave blank)',
            onChanged: state.isLoading ? null : controller.setNameColumn,
          ),
          const SizedBox(height: 12),
          _ColumnDropdown(
            label: 'Group / Tag (Optional)',
            value: state.groupTagColumnIndex,
            headers: preview.headers,
            includeNoneOption: true,
            noneLabel: 'Default (${file.name})',
            onChanged: state.isLoading ? null : controller.setGroupTagColumn,
          ),
          const SizedBox(height: 16),
          Text(
            'Duplicate phone numbers',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          SegmentedButton<DuplicateStrategy>(
            segments: const [
              ButtonSegment(
                value: DuplicateStrategy.skip,
                label: Text('Skip duplicates'),
              ),
              ButtonSegment(
                value: DuplicateStrategy.update,
                label: Text('Update name & tag'),
              ),
            ],
            selected: {state.duplicateStrategy},
            onSelectionChanged: state.isLoading
                ? null
                : (selection) =>
                      controller.setDuplicateStrategy(selection.first),
          ),
          if (validationError != null) ...[
            const SizedBox(height: 12),
            Text(
              validationError,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: state.isLoading ? null : controller.startImport,
            child: const Text('Import Contacts'),
          ),
        ],
      ),
    );
  }
}

class _PreviewTable extends StatelessWidget {
  const _PreviewTable({required this.preview});

  final ImportPreview preview;

  @override
  Widget build(BuildContext context) {
    if (preview.rows.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'No preview data rows available.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return Card(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columns: [
            for (final header in preview.headers)
              DataColumn(label: Text(header)),
          ],
          rows: [
            for (final row in preview.rows)
              DataRow(cells: [for (final cell in row) DataCell(Text(cell))]),
          ],
        ),
      ),
    );
  }
}

class _ColumnDropdown extends StatelessWidget {
  const _ColumnDropdown({
    required this.label,
    required this.value,
    required this.headers,
    required this.includeNoneOption,
    required this.noneLabel,
    required this.onChanged,
  });

  final String label;
  final int? value;
  final List<String> headers;
  final bool includeNoneOption;
  final String noneLabel;
  final ValueChanged<int?>? onChanged;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<int?>(
      initialValue: value,
      decoration: InputDecoration(labelText: label),
      items: [
        if (includeNoneOption)
          DropdownMenuItem<int?>(value: null, child: Text(noneLabel)),
        for (var i = 0; i < headers.length; i++)
          DropdownMenuItem<int?>(
            value: i,
            child: Text('${i + 1}: ${headers[i]}'),
          ),
      ],
      onChanged: onChanged,
    );
  }
}

class _ImportSummaryStep extends StatefulWidget {
  const _ImportSummaryStep({
    required this.summary,
    required this.onImportAnother,
    required this.onDone,
  });

  final ImportSummary summary;
  final VoidCallback onImportAnother;
  final VoidCallback onDone;

  @override
  State<_ImportSummaryStep> createState() => _ImportSummaryStepState();
}

class _ImportSummaryStepState extends State<_ImportSummaryStep> {
  bool _showInvalidRows = false;

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    final theme = Theme.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Import Complete', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 12),
                  _SummaryRow('Total Rows', summary.totalRows),
                  _SummaryRow('Imported', summary.importedCount),
                  _SummaryRow('Duplicates Skipped', summary.skippedCount),
                  _SummaryRow('Duplicates Updated', summary.updatedCount),
                  if (summary.restoredCount > 0)
                    _SummaryRow('Restored from Archive', summary.restoredCount),
                  _SummaryRow('Invalid Rows', summary.invalidCount),
                ],
              ),
            ),
          ),
          if (summary.invalidRows.isNotEmpty) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () =>
                  setState(() => _showInvalidRows = !_showInvalidRows),
              icon: Icon(
                _showInvalidRows ? Icons.expand_less : Icons.expand_more,
              ),
              label: Text(
                _showInvalidRows
                    ? 'Hide Invalid Rows (${summary.invalidCount})'
                    : 'View Invalid Rows (${summary.invalidCount})',
              ),
            ),
            if (_showInvalidRows) ...[
              const SizedBox(height: 8),
              Card(
                child: ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: summary.invalidRows.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final invalid = summary.invalidRows[index];
                    final rawDisplay = invalid.rawPhone.isEmpty
                        ? '(blank)'
                        : invalid.rawPhone;
                    return ListTile(
                      dense: true,
                      title: Text('Row ${invalid.rowNumber}: $rawDisplay'),
                      subtitle: Text(invalid.reason.message),
                    );
                  },
                ),
              ),
            ],
          ],
          const SizedBox(height: 20),
          FilledButton(onPressed: widget.onDone, child: const Text('Done')),
          const SizedBox(height: 8),
          TextButton(
            onPressed: widget.onImportAnother,
            child: const Text('Import Another File'),
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow(this.label, this.count);

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label),
          Text('$count', style: Theme.of(context).textTheme.titleSmall),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.error});

  final AppException error;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: colors.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                error.message,
                style: TextStyle(color: colors.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
