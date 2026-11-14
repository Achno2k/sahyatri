import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/theme.dart';
import '../application/auth_service.dart';

/// Two steps: an Indian mobile number, then the 6-digit SMS code with a resend cooldown.
/// [send] returns the seconds until a resend is allowed. Errors from either call are shown inline.
class PhoneOtpForm extends StatefulWidget {
  const PhoneOtpForm({super.key, required this.send, required this.verify});

  final Future<int> Function(String phone) send;
  final Future<void> Function(String phone, String code) verify;

  @override
  State<PhoneOtpForm> createState() => _PhoneOtpFormState();
}

class _PhoneOtpFormState extends State<PhoneOtpForm> {
  final _number = TextEditingController();
  final _code = TextEditingController();
  String? _phone; // E.164 once a code was sent
  String? _error;
  bool _busy = false;
  int _wait = 0;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _number.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = authErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startCooldown(int seconds) {
    _timer?.cancel();
    setState(() => _wait = seconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() => _wait--);
      if (_wait <= 0) t.cancel();
    });
  }

  Future<void> _sendTo(String phone) => _run(() async {
        final wait = await widget.send(phone);
        if (!mounted) return;
        _code.clear();
        setState(() => _phone = phone);
        _startCooldown(wait);
      });

  void _submitNumber() {
    final digits = _number.text;
    if (!RegExp(r'^[6-9]\d{9}$').hasMatch(digits)) {
      setState(() => _error = 'Enter a valid 10-digit mobile number');
      return;
    }
    _sendTo('+91$digits');
  }

  void _submitCode() {
    if (_code.text.length != 6) {
      setState(() => _error = 'Enter the 6-digit code');
      return;
    }
    _run(() async {
      try {
        await widget.verify(_phone!, _code.text);
      } on ApiException {
        if (mounted) _code.clear();
        rethrow;
      }
    });
  }

  @override
  Widget build(BuildContext context) => _phone == null ? _numberStep(context) : _codeStep(context);

  Widget _numberStep(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('phone-field'),
          controller: _number,
          keyboardType: TextInputType.phone,
          autofillHints: const [AutofillHints.telephoneNumberNational],
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
          decoration: const InputDecoration(labelText: 'Mobile number', prefixText: '+91  '),
          onSubmitted: (_) => _submitNumber(),
        ),
        _ErrorLine(_error),
        const SizedBox(height: 16),
        FilledButton(onPressed: _busy ? null : _submitNumber, child: _ButtonLabel('Send code', busy: _busy)),
      ],
    );
  }

  Widget _codeStep(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('Code sent to ${_pretty(_phone!)}', style: text.bodyMedium)),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _timer?.cancel();
                        _phone = null;
                        _error = null;
                      }),
              child: const Text('Change'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('code-field'),
          controller: _code,
          autofocus: true,
          keyboardType: TextInputType.number,
          autofillHints: const [AutofillHints.oneTimeCode],
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
          textAlign: TextAlign.center,
          style: text.headlineSmall?.copyWith(fontFamily: AppFonts.sans, letterSpacing: 8),
          decoration: const InputDecoration(labelText: '6-digit code'),
          onChanged: (v) {
            if (v.length == 6) _submitCode();
          },
        ),
        _ErrorLine(_error),
        const SizedBox(height: 16),
        FilledButton(onPressed: _busy ? null : _submitCode, child: _ButtonLabel('Verify', busy: _busy)),
        const SizedBox(height: 8),
        Center(
          child: _wait > 0
              ? Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text('Resend code in ${_wait}s', style: text.bodySmall),
                )
              : TextButton(onPressed: _busy ? null : () => _sendTo(_phone!), child: const Text('Resend code')),
        ),
      ],
    );
  }

  static String _pretty(String e164) =>
      e164.startsWith('+91') && e164.length == 13 ? '+91 ${e164.substring(3, 8)} ${e164.substring(8)}' : e164;
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine(this.error);
  final String? error;

  @override
  Widget build(BuildContext context) => error == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 8, left: 4),
          child: Text(error!, style: const TextStyle(color: AppColors.danger, fontSize: 13)),
        );
}

class _ButtonLabel extends StatelessWidget {
  const _ButtonLabel(this.label, {required this.busy});
  final String label;
  final bool busy;

  @override
  Widget build(BuildContext context) => busy
      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
      : Text(label);
}
