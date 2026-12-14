import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_phoenix/flutter_phoenix.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../services/backup/backup_file_picker.dart';
import '../../../services/backup/backup_service.dart';
import '../../../services/backup/sossoldi_csv_reader.dart';
import '../../../services/database/sossoldi_database.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/snack_bars/snack_bar.dart';
import 'widgets/backup_option_card.dart';

class ImportPage extends StatefulWidget {
  const ImportPage({super.key});

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> {
  Future<bool> _confirmOverwrite() async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.warningOverwrite),
        content: Text(l10n.warningOverwriteContent),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.proceedImport),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  /// Confirms, lets the user pick a file and runs [import] on it.
  /// [import] returns the message shown when it succeeds.
  Future<void> _import({
    List<String>? extensions,
    required Future<String> Function(File file) import,
  }) async {
    final l10n = AppLocalizations.of(context)!;
    if (!await _confirmOverwrite() || !mounted) return;
    final file = await BackupFilePicker.pickFile(
      context,
      extensions: extensions,
    );
    if (file == null || !mounted) return;

    BackupFilePicker.showLoading(context, 'Importing data...');
    try {
      final message = await import(file);
      if (!mounted) return;
      BackupFilePicker.hideLoading(context);
      await BackupFilePicker.showSuccess(context, message);
      if (mounted) Phoenix.rebirth(context);
    } on CsvImportException catch (e) {
      if (!mounted) return;
      BackupFilePicker.hideLoading(context);
      await _showCsvErrors(e.issues);
    } catch (e) {
      if (!mounted) return;
      BackupFilePicker.hideLoading(context);
      showSnackBar(context, message: l10n.errorOccurred(e.toString()));
    }
  }

  static const _maxShownErrors = 5;

  // TODO: il link funziona solo quando sossoldi.com punta al nuovo sito con
  // la pagina docs/csv-import; verificarlo prima del rilascio.
  static const _errorCodesUrl = 'https://sossoldi.com/docs/csv-import/';

  static Future<bool> _openErrorCode(String anchor) => launchUrl(
    Uri.parse('$_errorCodesUrl#$anchor'),
    mode: LaunchMode.externalApplication,
  );

  static String _errorText(AppLocalizations l10n, CsvImportError error) =>
      switch (error) {
        CsvImportError.fileEmpty => l10n.csvErrorFileEmpty,
        CsvImportError.headerTableMissing => l10n.csvErrorHeaderTableMissing,
        CsvImportError.headerDuplicate => l10n.csvErrorHeaderDuplicate,
        CsvImportError.rowLength => l10n.csvErrorRowLength,
        CsvImportError.tableUnknown => l10n.csvErrorTableUnknown,
        CsvImportError.columnUnknown => l10n.csvErrorColumnUnknown,
        CsvImportError.columnMissing => l10n.csvErrorColumnMissing,
        CsvImportError.valueMissing => l10n.csvErrorValueMissing,
        CsvImportError.numberInvalid => l10n.csvErrorNumberInvalid,
        CsvImportError.integerInvalid => l10n.csvErrorIntegerInvalid,
        CsvImportError.booleanInvalid => l10n.csvErrorBooleanInvalid,
        CsvImportError.dateInvalid => l10n.csvErrorDateInvalid,
        CsvImportError.valueNotAllowed => l10n.csvErrorValueNotAllowed,
        CsvImportError.idDuplicate => l10n.csvErrorIdDuplicate,
        CsvImportError.idInvalid => l10n.csvErrorIdInvalid,
        CsvImportError.amountNegative => l10n.csvErrorAmountNegative,
        CsvImportError.accountNotFound => l10n.csvErrorAccountNotFound,
        CsvImportError.categoryNotFound => l10n.csvErrorCategoryNotFound,
        CsvImportError.categoryParentLoop => l10n.csvErrorCategoryParentLoop,
        CsvImportError.transferDestinationMissing =>
          l10n.csvErrorTransferDestinationMissing,
        CsvImportError.transferDestinationUnexpected =>
          l10n.csvErrorTransferDestinationUnexpected,
        CsvImportError.mainAccountMultiple => l10n.csvErrorMainAccountMultiple,
        CsvImportError.mainCurrencyMultiple =>
          l10n.csvErrorMainCurrencyMultiple,
        CsvImportError.databaseRejected => l10n.csvErrorDatabaseRejected,
      };

  Future<void> _showCsvErrors(List<CsvImportIssue> issues) {
    final shown = issues.take(_maxShownErrors).toList();
    return showDialog<void>(
      context: context,
      builder: (context) {
        final theme = Theme.of(context);
        final l10n = AppLocalizations.of(context)!;
        return AlertDialog(
          title: Text(l10n.csvImportFailedTitle),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.csvImportFailedIntro(issues.length)),
                TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () => _openErrorCode('error-codes'),
                  child: Text(l10n.csvErrorCodesLink),
                ),
                const SizedBox(height: 4),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => const Divider(height: 16),
                    itemBuilder: (context, i) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InkWell(
                          onTap: () =>
                              _openErrorCode(shown[i].code.toLowerCase()),
                          child: Text(
                            shown[i].code,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.primary,
                              decoration: TextDecoration.underline,
                              decorationColor: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                        SelectableText.rich(
                          TextSpan(
                            children: [
                              if (shown[i].location.isNotEmpty)
                                TextSpan(
                                  text: '${shown[i].location}\n',
                                  style: theme.textTheme.bodySmall,
                                ),
                              TextSpan(text: _errorText(l10n, shown[i].error)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (issues.length > shown.length) ...[
                  const SizedBox(height: 12),
                  Text(l10n.csvMoreErrors(issues.length - shown.length)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(
                    text:
                        '${shown.join('\n')}\n\n'
                        '${l10n.csvErrorCodesFooter('$_errorCodesUrl#error-codes')}',
                  ),
                );
                if (context.mounted) {
                  showSnackBar(context, message: l10n.csvErrorsCopied);
                }
              },
              child: Text(l10n.csvCopyErrors),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.close),
            ),
          ],
        );
      },
    );
  }

  Future<String> _importMoneyManager(File file) async {
    final skipped = await BackupService().importMoneyManager(file);
    return skipped == 0
        ? 'Data imported successfully'
        : 'Data imported. $skipped rows could not be read and were skipped.';
  }

  Future<String> _importSossoldiCsv(File file) async {
    await SossoldiDatabase.instance.importFromCSV(file.path);
    return 'Data imported successfully';
  }

  Future<String> _importSossoldiDatabase(File file) async {
    await BackupService().importDatabase(file);
    return 'Data imported successfully';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BackupOptionsScaffold(
      title: l10n.backupImportTitle,
      options: [
        BackupOptionCard(
          title: l10n.backupFromMoneyManager,
          description: l10n.backupFromMoneyManagerDescription,
          icon: Icons.savings,
          onTap: () =>
              _import(extensions: ['xlsx', 'csv'], import: _importMoneyManager),
        ),
        BackupOptionCard(
          title: l10n.backupFromSossoldiCsv,
          description: l10n.backupFromSossoldiCsvDescription,
          icon: Icons.description,
          onTap: () => _import(extensions: ['csv'], import: _importSossoldiCsv),
        ),
        BackupOptionCard(
          title: l10n.backupFromSossoldiDatabase,
          description: l10n.backupFromSossoldiDatabaseDescription,
          icon: Icons.storage,
          onTap: () => _import(import: _importSossoldiDatabase),
        ),
      ],
    );
  }
}
