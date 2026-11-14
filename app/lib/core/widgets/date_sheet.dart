import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// iOS: one wheel picker in a sheet instead of the Material calendar and clock dialogs (IOS-07).
/// Callers keep the Material dialogs on other platforms.
bool useWheelPicker(BuildContext context) => Theme.of(context).platform == TargetPlatform.iOS;

/// Returns the picked value, or null on Cancel or dismiss. [initial] is clamped into [first]..[last].
Future<DateTime?> showDateSheet(
  BuildContext context, {
  required String title,
  required DateTime initial,
  required DateTime first,
  required DateTime last,
  CupertinoDatePickerMode mode = CupertinoDatePickerMode.date,
}) {
  final start = initial.isBefore(first) ? first : (initial.isAfter(last) ? last : initial);
  var picked = start;
  return showModalBottomSheet<DateTime>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
            child: Row(children: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              Expanded(child: Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium)),
              TextButton(onPressed: () => Navigator.pop(context, picked), child: const Text('Done')),
            ]),
          ),
          SizedBox(
            height: 216,
            child: CupertinoDatePicker(
              mode: mode,
              initialDateTime: start,
              minimumDate: first,
              maximumDate: last,
              onDateTimeChanged: (d) => picked = d,
            ),
          ),
        ],
      ),
    ),
  );
}
