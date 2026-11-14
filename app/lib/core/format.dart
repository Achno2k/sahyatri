import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:intl/intl.dart';

final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
final _inrPaise = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

/// Integer paise -> "₹1,250" (or "₹12.50" when there are paise).
String rupees(int paise) => paise % 100 == 0 ? _inr.format(paise ~/ 100) : _inrPaise.format(paise / 100);

/// Server timestamps are UTC; rides are shown in India time (device local time on Indian phones).
String rideDateTime(DateTime t) => DateFormat('EEE, d MMM · HH:mm').format(t.toLocal());
String rideDate(DateTime t) => DateFormat('EEE, d MMM').format(t.toLocal());
String rideTime(DateTime t) => DateFormat('HH:mm').format(t.toLocal());

/// "Arjun Shah" -> "AS", "Arjun" -> "A", "" -> "?".
String initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  return (parts.first.characters.first + (parts.length > 1 ? parts.last.characters.first : '')).toUpperCase();
}

/// "+1" when [arrive] is on a later local day than [depart], else null.
String? dayShift(DateTime depart, DateTime arrive) {
  final d = depart.toLocal(), a = arrive.toLocal();
  final n = DateTime.utc(a.year, a.month, a.day).difference(DateTime.utc(d.year, d.month, d.day)).inDays;
  return n > 0 ? '+$n' : null;
}
