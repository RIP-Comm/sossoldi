import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../providers/settings_provider.dart';

class DefaultPeriodSelectorDialog {
  static void selectDefaultPeriodDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) {
        final l10n = AppLocalizations.of(context)!;
        final options = {
          DefaultPeriod.month: l10n.currentMonth,
          DefaultPeriod.year: l10n.currentYear,
        };
        return AlertDialog(
          title: Text(
            l10n.defaultPeriod,
            style: Theme.of(context).textTheme.titleLarge!.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          content: Consumer(
            builder: (context, ref, _) {
              final selected = ref.watch(defaultPeriodSettingProvider);
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final option in options.entries)
                    ListTile(
                      title: Text(option.value),
                      trailing: option.key == selected
                          ? Icon(
                              Icons.check,
                              color: Theme.of(context).colorScheme.secondary,
                            )
                          : null,
                      onTap: () {
                        ref
                            .read(defaultPeriodSettingProvider.notifier)
                            .setPeriod(option.key);
                        Navigator.pop(context);
                      },
                    ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
