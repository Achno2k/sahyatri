import 'package:flutter/material.dart';

import '../theme.dart';

/// The in-card form language (Search, Publish, Edit profile): uppercase labels over bare values.

/// Uppercase muted label above a bare field.
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Text(
        text.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted),
      );
}

/// Red line under a field.
class FieldError extends StatelessWidget {
  const FieldError(this.text, {super.key});
  final String? text;

  @override
  Widget build(BuildContext context) => text == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(text!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.danger)),
        );
}

/// Bare input with a hairline underline that turns ink when focused.
InputDecoration underlineInput({String? hint, String? prefix, TextStyle? prefixStyle, String? error}) => InputDecoration(
      hintText: hint,
      // Merged onto the field's own text style: same size, muted.
      hintStyle: const TextStyle(color: AppColors.muted, fontWeight: FontWeight.w400),
      prefixText: prefix,
      prefixStyle: prefixStyle,
      errorText: error,
      filled: false,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(vertical: 10),
      border: const UnderlineInputBorder(borderSide: BorderSide(color: AppColors.line)),
      enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: AppColors.line)),
      focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: AppColors.ink, width: 1.5)),
    );

/// Length counter that only shows once the text is within [near] characters of the limit.
InputCounterWidgetBuilder counterNearLimit(int near) =>
    (_, {required currentLength, required isFocused, maxLength}) =>
        maxLength == null || currentLength < maxLength - near ? null : Text('$currentLength/$maxLength');

/// Multi-line bare input on a paper panel (notes, bios).
class PanelField extends StatelessWidget {
  const PanelField({super.key, required this.controller, required this.hint, required this.maxLength, this.minLines = 2, this.maxLines = 5});

  final TextEditingController controller;
  final String hint;
  final int maxLength;
  final int minLines;
  final int maxLines;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(color: AppColors.paper, borderRadius: BorderRadius.circular(12)),
        child: TextField(
          controller: controller,
          maxLength: maxLength,
          minLines: minLines,
          maxLines: maxLines,
          textCapitalization: TextCapitalization.sentences,
          buildCounter: counterNearLimit(100),
          decoration: InputDecoration(
            hintText: hint,
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
          ),
        ),
      );
}

/// White bar with a top hairline pinned under a form, holding its primary action.
class BottomActionBar extends StatelessWidget {
  const BottomActionBar({super.key, required this.child, this.safeBottom = false});
  final Widget child;

  /// Pad for the system nav bar on screens outside the tab shell.
  final bool safeBottom;

  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + (safeBottom ? MediaQuery.paddingOf(context).bottom : 0)),
        decoration: const BoxDecoration(color: AppColors.card, border: Border(top: BorderSide(color: AppColors.line))),
        child: child,
      );
}
