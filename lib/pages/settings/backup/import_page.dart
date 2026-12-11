import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_phoenix/flutter_phoenix.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../services/backup/backup_file_picker.dart';
import '../../../services/backup/backup_service.dart';
import '../../../services/backup/sossoldi_csv_reader.dart';
import '../../../services/database/sossoldi_database.dart';
import '../../../ui/snack_bars/snack_bar.dart';
import 'widgets/backup_option_card.dart';

class ImportPage extends StatefulWidget {
  const ImportPage({super.key});

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> {
  Future<bool> _confirmOverwrite() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Warning: Data Overwrite'),
        content: const Text(
          'Importing this file will permanently replace your existing data. '
          'This action cannot be undone. Ensure you have a backup before '
          'proceeding.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Proceed with Import'),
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
      showSnackBar(context, message: 'Import failed: $e');
    }
  }

  static const _maxShownErrors = 50;

  // TODO: prima va creata sul sito la pagina con l'elenco dei codici di
  // errore dell'import CSV; poi questo link deve puntare a quella pagina.
  static const _errorCodesUrl = 'https://rip-comm.github.io/sossoldi/';

  Future<void> _showCsvErrors(List<CsvImportIssue> issues) {
    final shown = issues.take(_maxShownErrors).toList();
    return showDialog<void>(
      context: context,
      builder: (context) {
        final theme = Theme.of(context);
        return AlertDialog(
          title: const Text('File not imported'),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Nothing was changed. Fix ${issues.length == 1 ? 'this error' : 'these ${issues.length} errors'} '
                  'in the file and import it again.',
                ),
                TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () => launchUrl(
                    Uri.parse(_errorCodesUrl),
                    mode: LaunchMode.externalApplication,
                  ),
                  child: const Text('What do the error codes mean?'),
                ),
                const SizedBox(height: 4),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => const Divider(height: 16),
                    itemBuilder: (context, i) => SelectableText.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${shown[i].code}\n',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          if (shown[i].location.isNotEmpty)
                            TextSpan(
                              text: '${shown[i].location}\n',
                              style: theme.textTheme.bodySmall,
                            ),
                          TextSpan(text: shown[i].message),
                        ],
                      ),
                    ),
                  ),
                ),
                if (issues.length > shown.length) ...[
                  const SizedBox(height: 12),
                  Text(
                    '...and ${issues.length - shown.length} more. '
                    'Copy the errors to see them all.',
                  ),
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
                        '${issues.join('\n')}\n\nError codes: $_errorCodesUrl',
                  ),
                );
                if (context.mounted) {
                  showSnackBar(context, message: 'Errors copied');
                }
              },
              child: const Text('Copy errors'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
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
    return BackupOptionsScaffold(
      title: 'Import',
      options: [
        BackupOptionCard(
          title: 'From Money Manager',
          description:
              'Excel (.xlsx) or CSV export of Money Manager, in English',
          icon: Icons.savings,
          onTap: () =>
              _import(extensions: ['xlsx', 'csv'], import: _importMoneyManager),
        ),
        BackupOptionCard(
          title: 'From Sossoldi CSV',
          description: 'CSV file exported from Sossoldi',
          icon: Icons.description,
          onTap: () => _import(extensions: ['csv'], import: _importSossoldiCsv),
        ),
        BackupOptionCard(
          title: 'From Sossoldi database',
          description: 'Database backup (.db) exported from Sossoldi',
          icon: Icons.storage,
          onTap: () => _import(import: _importSossoldiDatabase),
        ),
      ],
    );
  }
}
