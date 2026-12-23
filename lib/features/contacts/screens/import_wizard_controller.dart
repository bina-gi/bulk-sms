import 'dart:io';
import 'dart:typed_data';

import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/services/contact_import_service.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Wizard step for the three-step contact import flow.
enum ImportWizardStep {
  /// Step 1: pick a `.csv` or `.xlsx` document.
  pickFile,

  /// Step 2: inspect 5-row preview, toggle header, map columns, pick duplicate rule.
  mapColumns,

  /// Step 3a: background parsing & transactional SQLite persistence in progress.
  importing,

  /// Step 3b: display import counts and expandable invalid rows.
  summary,
}

/// Selected contact file metadata and raw bytes loaded from the document picker.
class PickedImportFile {
  /// Creates a [PickedImportFile].
  const PickedImportFile({
    required this.name,
    required this.bytes,
    required this.fileType,
  });

  /// Original file name including extension.
  final String name;

  /// Raw file bytes.
  final Uint8List bytes;

  /// Resolved import format (`csv` or `xlsx`).
  final ImportFileType fileType;
}

/// Abstraction over platform document picking for `.csv` and `.xlsx` files.
abstract class ContactFilePicker {
  /// Picks a single `.csv` or `.xlsx` file, or returns `null` if cancelled.
  Future<PickedImportFile?> pickContactFile();
}

/// Default [ContactFilePicker] backed by Android SAF via `file_picker`.
class PlatformContactFilePicker implements ContactFilePicker {
  /// Creates a [PlatformContactFilePicker].
  const PlatformContactFilePicker();

  @override
  Future<PickedImportFile?> pickContactFile() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['csv', 'xlsx'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) {
      return null;
    }

    final file = result.files.single;
    final fileType = resolveImportFileType(file.name);
    final bytes = await _readPlatformFileBytes(file);

    return PickedImportFile(name: file.name, bytes: bytes, fileType: fileType);
  }

  Future<Uint8List> _readPlatformFileBytes(PlatformFile file) async {
    if (file.bytes != null) {
      return file.bytes!;
    }
    if (file.path != null && file.path!.isNotEmpty) {
      return File(file.path!).readAsBytes();
    }
    throw const AppImportException(
      'Unable to read the selected file contents.',
      code: 'UNREADABLE_FILE',
    );
  }
}

/// Maps a [fileName] extension to [ImportFileType], throwing
/// [AppImportException] if unsupported.
ImportFileType resolveImportFileType(String fileName) {
  final dotIndex = fileName.lastIndexOf('.');
  final ext = dotIndex >= 0
      ? fileName.substring(dotIndex + 1).toLowerCase()
      : '';
  return switch (ext) {
    'csv' => ImportFileType.csv,
    'xlsx' => ImportFileType.xlsx,
    _ => throw const AppImportException(
      'Unsupported file type. Please choose a .csv or .xlsx file.',
      code: 'UNSUPPORTED_FILE_TYPE',
    ),
  };
}

/// Immutable state for [ImportWizardController].
class ImportWizardState {
  /// Creates an [ImportWizardState].
  const ImportWizardState({
    this.step = ImportWizardStep.pickFile,
    this.isLoading = false,
    this.selectedFile,
    this.preview,
    this.hasHeader = true,
    this.phoneColumnIndex,
    this.nameColumnIndex,
    this.groupTagColumnIndex,
    this.duplicateStrategy = DuplicateStrategy.skip,
    this.summary,
    this.error,
  });

  /// Current wizard step.
  final ImportWizardStep step;

  /// Whether an async pick, preview, or import operation is running.
  final bool isLoading;

  /// Currently selected file, if any.
  final PickedImportFile? selectedFile;

  /// 5-row preview computed for [selectedFile].
  final ImportPreview? preview;

  /// Whether the first row is treated as a header row.
  final bool hasHeader;

  /// Mapped phone number column index (required).
  final int? phoneColumnIndex;

  /// Optional mapped contact name column index.
  final int? nameColumnIndex;

  /// Optional mapped group/tag column index.
  final int? groupTagColumnIndex;

  /// Duplicate resolution rule (`skip` or `update`).
  final DuplicateStrategy duplicateStrategy;

  /// Completed import summary when [step] is [ImportWizardStep.summary].
  final ImportSummary? summary;

  /// Most recent error, if any.
  final AppException? error;

  /// Validates column mapping selections and returns an error message, or `null`.
  String? get mappingValidationError {
    if (phoneColumnIndex == null) {
      return 'Please select the Phone Number column.';
    }
    if (nameColumnIndex != null && nameColumnIndex == phoneColumnIndex) {
      return 'Phone Number and Name must be mapped to different columns.';
    }
    if (groupTagColumnIndex != null &&
        groupTagColumnIndex == phoneColumnIndex) {
      return 'Phone Number and Group / Tag must be mapped to different columns.';
    }
    if (nameColumnIndex != null &&
        groupTagColumnIndex != null &&
        nameColumnIndex == groupTagColumnIndex) {
      return 'Name and Group / Tag must be mapped to different columns.';
    }
    return null;
  }

  /// Whether mapping is valid and the wizard is ready to start importing.
  bool get canStartImport =>
      !isLoading &&
      selectedFile != null &&
      preview != null &&
      mappingValidationError == null;

  /// Returns a copy with updated fields.
  ImportWizardState copyWith({
    ImportWizardStep? step,
    bool? isLoading,
    PickedImportFile? selectedFile,
    bool clearSelectedFile = false,
    ImportPreview? preview,
    bool clearPreview = false,
    bool? hasHeader,
    int? phoneColumnIndex,
    bool clearPhoneColumn = false,
    int? nameColumnIndex,
    bool clearNameColumn = false,
    int? groupTagColumnIndex,
    bool clearGroupTagColumn = false,
    DuplicateStrategy? duplicateStrategy,
    ImportSummary? summary,
    bool clearSummary = false,
    AppException? error,
    bool clearError = false,
  }) {
    return ImportWizardState(
      step: step ?? this.step,
      isLoading: isLoading ?? this.isLoading,
      selectedFile: clearSelectedFile
          ? null
          : (selectedFile ?? this.selectedFile),
      preview: clearPreview ? null : (preview ?? this.preview),
      hasHeader: hasHeader ?? this.hasHeader,
      phoneColumnIndex: clearPhoneColumn
          ? null
          : (phoneColumnIndex ?? this.phoneColumnIndex),
      nameColumnIndex: clearNameColumn
          ? null
          : (nameColumnIndex ?? this.nameColumnIndex),
      groupTagColumnIndex: clearGroupTagColumn
          ? null
          : (groupTagColumnIndex ?? this.groupTagColumnIndex),
      duplicateStrategy: duplicateStrategy ?? this.duplicateStrategy,
      summary: clearSummary ? null : (summary ?? this.summary),
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Riverpod provider for [ContactFilePicker].
final contactFilePickerProvider = Provider<ContactFilePicker>(
  (ref) => const PlatformContactFilePicker(),
);

/// Riverpod controller driving the 3-step contact import wizard.
class ImportWizardController extends Notifier<ImportWizardState> {
  @override
  ImportWizardState build() => const ImportWizardState();

  /// Opens the platform document picker and generates a 5-row preview.
  Future<void> pickFile() async {
    if (state.isLoading) {
      return;
    }

    final keepAlive = ref.keepAlive();
    state = state.copyWith(isLoading: true, clearError: true);

    try {
      final picked = await ref
          .read(contactFilePickerProvider)
          .pickContactFile();
      if (!ref.mounted) {
        return;
      }
      if (picked == null) {
        // User cancelled the picker cleanly without error.
        state = state.copyWith(isLoading: false);
        return;
      }

      if (picked.bytes.isEmpty) {
        throw const AppImportException(
          'The selected file is empty.',
          code: 'EMPTY_FILE',
        );
      }

      final preview = await ref
          .read(contactImportServiceProvider)
          .previewFile(
            bytes: picked.bytes,
            fileType: picked.fileType,
            hasHeader: true,
          );
      if (!ref.mounted) {
        return;
      }

      if (preview.totalColumnCount == 0) {
        throw const AppImportException(
          'The selected file contains no rows.',
          code: 'EMPTY_ROWS',
        );
      }

      state = ImportWizardState(
        step: ImportWizardStep.mapColumns,
        isLoading: false,
        selectedFile: picked,
        preview: preview,
        hasHeader: true,
        duplicateStrategy: DuplicateStrategy.skip,
      );
    } catch (error, stackTrace) {
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        error: AppException.from(error, stackTrace),
      );
    } finally {
      keepAlive.close();
    }
  }

  /// Updates the "First row is header" toggle and recomputes the preview.
  Future<void> toggleHasHeader(bool value) async {
    final file = state.selectedFile;
    if (state.isLoading || file == null) {
      return;
    }

    final keepAlive = ref.keepAlive();
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final preview = await ref
          .read(contactImportServiceProvider)
          .previewFile(
            bytes: file.bytes,
            fileType: file.fileType,
            hasHeader: value,
          );
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        hasHeader: value,
        preview: preview,
      );
    } catch (error, stackTrace) {
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        error: AppException.from(error, stackTrace),
      );
    } finally {
      keepAlive.close();
    }
  }

  /// Sets the mapped phone number column index.
  void setPhoneColumn(int? index) {
    state = state.copyWith(
      phoneColumnIndex: index,
      clearPhoneColumn: index == null,
      clearError: true,
    );
  }

  /// Sets the optional contact name column index.
  void setNameColumn(int? index) {
    state = state.copyWith(
      nameColumnIndex: index,
      clearNameColumn: index == null,
      clearError: true,
    );
  }

  /// Sets the optional group/tag column index.
  void setGroupTagColumn(int? index) {
    state = state.copyWith(
      groupTagColumnIndex: index,
      clearGroupTagColumn: index == null,
      clearError: true,
    );
  }

  /// Updates the duplicate resolution rule.
  void setDuplicateStrategy(DuplicateStrategy strategy) {
    state = state.copyWith(duplicateStrategy: strategy, clearError: true);
  }

  /// Validates mapping and executes the transactional import in a background isolate.
  ///
  /// Blocks double submission while [ImportWizardState.isLoading] is `true` or
  /// while already in [ImportWizardStep.importing].
  Future<void> startImport() async {
    if (state.isLoading || state.step == ImportWizardStep.importing) {
      return;
    }

    final file = state.selectedFile;
    if (file == null) {
      return;
    }

    final validationError = state.mappingValidationError;
    if (validationError != null) {
      state = state.copyWith(
        error: AppValidationException(
          validationError,
          code: 'INVALID_COLUMN_MAPPING',
        ),
      );
      return;
    }

    final keepAlive = ref.keepAlive();
    state = state.copyWith(
      step: ImportWizardStep.importing,
      isLoading: true,
      clearError: true,
    );

    try {
      final summary = await ref
          .read(contactImportServiceProvider)
          .importContacts(
            bytes: file.bytes,
            fileName: file.name,
            fileType: file.fileType,
            mapping: ImportColumnMapping(
              phoneColumnIndex: state.phoneColumnIndex!,
              nameColumnIndex: state.nameColumnIndex,
              groupTagColumnIndex: state.groupTagColumnIndex,
              hasHeader: state.hasHeader,
              defaultGroupTag: file.name,
              duplicateStrategy: state.duplicateStrategy,
            ),
          );
      if (!ref.mounted) {
        return;
      }

      if (summary.totalRows == 0) {
        state = state.copyWith(
          step: ImportWizardStep.mapColumns,
          isLoading: false,
          error: const AppImportException(
            'No data rows found to import. Check the header toggle or file contents.',
            code: 'NO_DATA_ROWS',
          ),
        );
        return;
      }

      state = state.copyWith(
        step: ImportWizardStep.summary,
        isLoading: false,
        summary: summary,
      );
    } catch (error, stackTrace) {
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        step: ImportWizardStep.mapColumns,
        isLoading: false,
        error: AppException.from(error, stackTrace),
      );
    } finally {
      keepAlive.close();
    }
  }

  /// Resets the wizard back to Step 1 (`pickFile`).
  void reset() {
    if (state.isLoading) {
      return;
    }
    state = const ImportWizardState();
  }
}

/// Auto-disposed Riverpod provider for [ImportWizardController].
final importWizardControllerProvider =
    NotifierProvider.autoDispose<ImportWizardController, ImportWizardState>(
      ImportWizardController.new,
    );
