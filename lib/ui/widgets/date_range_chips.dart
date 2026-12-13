import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import '../device.dart';

class DateRangeChips extends StatelessWidget {
  const DateRangeChips({
    required this.from,
    required this.to,
    required this.onFromChanged,
    required this.onToChanged,
    this.minDays = 1,
    this.allowClear = true,
    super.key,
  });

  final DateTime? from;
  final DateTime? to;
  final ValueChanged<DateTime?> onFromChanged;
  final ValueChanged<DateTime?> onToChanged;
  final int minDays;
  final bool allowClear;

  Future<void> _pickDate(BuildContext context, {required bool isFrom}) async {
    final gap = Duration(days: minDays - 1);
    final firstDate = isFrom
        ? DateTime(1970)
        : (from != null ? DateUtils.dateOnly(from!).add(gap) : DateTime(1970));
    final lastDate = isFrom
        ? (to != null ? DateUtils.dateOnly(to!).subtract(gap) : DateTime(2100))
        : DateTime(2100);
    var initialDate = (isFrom ? from : to) ?? DateTime.now();
    if (initialDate.isBefore(firstDate)) initialDate = firstDate;
    if (initialDate.isAfter(lastDate)) initialDate = lastDate;

    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (picked == null) return;
    if (isFrom) {
      onFromChanged(picked);
    } else {
      onToChanged(picked);
    }
  }

  Widget _chip(
    BuildContext context, {
    required String label,
    required DateTime? date,
    required bool isFrom,
  }) {
    final selected = date != null;
    final color = selected
        ? Colors.white
        : Theme.of(context).colorScheme.secondary;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Sizes.sm),
      child: InputChip(
        showCheckmark: false,
        selected: selected,
        label: Text(
          selected ? '$label ${DateFormat('d MMM y').format(date)}' : label,
          style: TextStyle(color: color),
        ),
        onSelected: (_) => _pickDate(context, isFrom: isFrom),
        deleteIconColor: color,
        onDeleted: selected && allowClear
            ? () => isFrom ? onFromChanged(null) : onToChanged(null)
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Row(
      children: [
        _chip(context, label: l10n.dateRangeFrom, date: from, isFrom: true),
        _chip(context, label: l10n.dateRangeTo, date: to, isFrom: false),
      ],
    );
  }
}
