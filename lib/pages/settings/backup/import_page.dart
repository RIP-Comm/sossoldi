import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_phoenix/flutter_phoenix.dart';

import '../../../services/backup/backup_file_picker.dart';
import '../../../services/backup/backup_service.dart';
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
    } catch (e) {
      if (!mounted) return;
      BackupFilePicker.hideLoading(context);
      showSnackBar(context, message: l10n.errorOccurred(e.toString()));
    }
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
