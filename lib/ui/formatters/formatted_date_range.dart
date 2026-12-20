import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Whether [start]–[end] covers exactly one calendar year.
bool isWholeYear(DateTime start, DateTime end) =>
    DateUtils.isSameDay(start, DateTime(start.year, 1, 1)) &&
    DateUtils.isSameDay(end, DateTime(start.year, 12, 31));

/// Whether [start]–[end] covers exactly one calendar month.
bool isWholeMonth(DateTime start, DateTime end) =>
    start.day == 1 &&
    DateUtils.isSameDay(end, DateTime(start.year, start.month + 1, 0));

String getFormattedDateRange(DateTime a, DateTime b) {
  if (isWholeYear(a, b)) return DateFormat('yyyy').format(a);
  if (isWholeMonth(a, b)) return DateFormat('MMMM yyyy').format(a);

  final s = DateFormat('dd/MM/yy').format(a);
  final e = DateFormat('dd/MM/yy').format(b);
  return "$s - $e";
}
