import 'dart:convert';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_report_controller.dart';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Filter scope for exporting a campaign report CSV (`SPEC 3.7`).
enum CampaignCsvExportScope {
  /// Exports every `send_logs` row belonging to the campaign.
  full('full'),

  /// Exports only `send_logs` rows with `status = 'failed'`.
  unsuccessful('unsuccessful');

  const CampaignCsvExportScope(this.fileSuffix);

  /// File-name suffix indicating the exported slice.
  final String fileSuffix;
}

/// Result returned when saving a campaign report via Android SAF.
sealed class CsvExportOutcome {
  const CsvExportOutcome();
}

/// Export file was chosen and written cleanly.
final class CsvExportSaved extends CsvExportOutcome {
  /// Creates a [CsvExportSaved].
  const CsvExportSaved({required this.fileName, required this.rowCount});

  /// Suggested/saved CSV file name.
  final String fileName;

  /// Number of log data rows included in the CSV.
  final int rowCount;
}

/// User dismissed the Android save dialog without saving.
final class CsvExportCancelled extends CsvExportOutcome {
  /// Creates a [CsvExportCancelled].
  const CsvExportCancelled();
}

/// Abstraction over `FilePicker.saveFile` for deterministic testing.
abstract interface class CsvSaveGateway {
  /// Prompts the user to save [bytes] with [fileName] and returns the chosen
  /// path/URI, or `null` when cancelled.
  Future<String?> saveCsv({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
  });
}

/// Default [CsvSaveGateway] backed by `file_picker`'s Android save dialog.
class FilePickerCsvSaveGateway implements CsvSaveGateway {
  /// Creates a [FilePickerCsvSaveGateway].
  const FilePickerCsvSaveGateway();

  @override
  Future<String?> saveCsv({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
  }) {
    return FilePicker.saveFile(
      dialogTitle: dialogTitle,
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: const ['csv'],
      bytes: bytes,
    );
  }
}

/// Generates UTF-8 BOM CSV bytes with formula-injection neutralization and saves
/// campaign reports via Android's system save dialog.
class CampaignCsvExporter {
  /// Creates a [CampaignCsvExporter].
  const CampaignCsvExporter({
    required CampaignRepository campaignRepository,
    required SendLogRepository sendLogRepository,
    required CsvSaveGateway saveGateway,
  }) : _campaignRepo = campaignRepository,
       _sendLogRepo = sendLogRepository,
       _saveGateway = saveGateway;

  /// UTF-8 Byte Order Mark so Excel / LibreOffice open Amharic cleanly.
  static const List<int> utf8Bom = [0xEF, 0xBB, 0xBF];

  static final RegExp _canonicalEthPhonePattern = RegExp(r'^\+251[79]\d{8}$');

  final CampaignRepository _campaignRepo;
  final SendLogRepository _sendLogRepo;
  final CsvSaveGateway _saveGateway;

  /// Neutralizes spreadsheet formula triggers (`=`, `+`, `-`, `@`) by
  /// prefixing `'`, while keeping canonical Ethiopian `+251XXXXXXXXX` numbers
  /// intact (`DECISIONS.md #5`).
  static String sanitizeCell(String value) {
    if (value.isEmpty) {
      return value;
    }
    if (_canonicalEthPhonePattern.hasMatch(value)) {
      return value;
    }
    final trimmedLeft = value.trimLeft();
    if (trimmedLeft.isNotEmpty) {
      final first = trimmedLeft[0];
      if (first == '=' || first == '+' || first == '-' || first == '@') {
        return "'$value";
      }
    }
    return value;
  }

  /// Builds RFC-4180 CSV content prefixed with a UTF-8 BOM for [campaign],
  /// [messages], and [logs].
  static Uint8List buildCsvBytes({
    required Campaign campaign,
    required List<CampaignMessage> messages,
    required List<SendLog> logs,
    required CampaignCsvExportScope scope,
  }) {
    final messageById = {for (final m in messages) m.id!: m};
    final filteredLogs = scope == CampaignCsvExportScope.unsuccessful
        ? logs
              .where((l) => l.status == SendLogStatus.failed)
              .toList(growable: false)
        : logs;

    final rows = <List<String>>[
      const [
        'Campaign',
        'Sequence',
        'Message',
        'Recipient Name',
        'Phone Number',
        'SIM Slot',
        'Status',
        'Error Code',
        'Error Reason',
        'Sent At (Local)',
      ],
    ];

    for (final log in filteredLogs) {
      final msg = messageById[log.messageId];
      final sequence = msg != null ? '${msg.sequenceOrder}' : '';
      final body = msg?.body ?? '';
      final simSlot = log.simSlotIndex != null
          ? 'SIM ${log.simSlotIndex! + 1}'
          : '';
      final errorCode = log.errorCode?.dbValue ?? '';
      final errorReason = log.status == SendLogStatus.failed
          ? describeSmsErrorCode(log.errorCode)
          : '';
      final sentAt = log.sentAt != null
          ? DateTime.fromMillisecondsSinceEpoch(
              log.sentAt!,
            ).toLocal().toIso8601String()
          : '';

      rows.add([
        sanitizeCell(campaign.title),
        sequence,
        sanitizeCell(body),
        sanitizeCell(log.nameSnapshot),
        sanitizeCell(log.phoneSnapshot),
        simSlot,
        log.status.dbValue,
        errorCode,
        sanitizeCell(errorReason),
        sentAt,
      ]);
    }

    final csvString = const ListToCsvConverter().convert(rows);
    final encoded = utf8.encode(csvString);
    final bytes = Uint8List(utf8Bom.length + encoded.length);
    bytes.setRange(0, utf8Bom.length, utf8Bom);
    bytes.setRange(utf8Bom.length, bytes.length, encoded);
    return bytes;
  }

  /// Loads [campaignId] logs, builds UTF-8 BOM CSV bytes for [scope], and
  /// invokes the Android save dialog.
  Future<CsvExportOutcome> exportCampaign({
    required int campaignId,
    required CampaignCsvExportScope scope,
  }) async {
    final campaign = await _campaignRepo.findById(campaignId);
    if (campaign == null) {
      throw AppValidationException('Campaign $campaignId was not found.');
    }
    final messages = await _campaignRepo.getMessages(campaignId);
    final logs = await _sendLogRepo.findByCampaign(campaignId);

    final filteredCount = scope == CampaignCsvExportScope.unsuccessful
        ? logs.where((l) => l.status == SendLogStatus.failed).length
        : logs.length;

    final bytes = buildCsvBytes(
      campaign: campaign,
      messages: messages,
      logs: logs,
      scope: scope,
    );

    final safeSlug = campaign.title
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final baseName = safeSlug.isEmpty ? 'campaign_$campaignId' : safeSlug;
    final fileName = '${baseName}_${scope.fileSuffix}.csv';

    final savedPath = await _saveGateway.saveCsv(
      dialogTitle: scope == CampaignCsvExportScope.unsuccessful
          ? 'Export Unsuccessful SMS CSV'
          : 'Export Full Campaign CSV',
      fileName: fileName,
      bytes: bytes,
    );
    if (savedPath == null) {
      return const CsvExportCancelled();
    }
    return CsvExportSaved(fileName: fileName, rowCount: filteredCount);
  }
}

/// Injectable [CsvSaveGateway] provider.
final csvSaveGatewayProvider = Provider<CsvSaveGateway>(
  (ref) => const FilePickerCsvSaveGateway(),
);

/// Provides [CampaignCsvExporter].
final campaignCsvExporterProvider = Provider<CampaignCsvExporter>(
  (ref) => CampaignCsvExporter(
    campaignRepository: ref.watch(campaignRepositoryProvider),
    sendLogRepository: ref.watch(sendLogRepositoryProvider),
    saveGateway: ref.watch(csvSaveGatewayProvider),
  ),
);
