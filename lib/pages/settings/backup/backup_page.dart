import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import 'widgets/backup_option_card.dart';

class BackupPage extends StatelessWidget {
  const BackupPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BackupOptionsScaffold(
      title: l10n.importExport,
      options: [
        BackupOptionCard(
          title: l10n.importData,
          description: l10n.importDataDescription,
          icon: Icons.upload_file,
          onTap: () => Navigator.of(context).pushNamed('/backup-import'),
        ),
        BackupOptionCard(
          title: l10n.exportData,
          description: l10n.exportDataDescription,
          icon: Icons.download,
          onTap: () => Navigator.of(context).pushNamed('/backup-export'),
        ),
      ],
    );
  }
}
