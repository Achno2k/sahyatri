import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/auth/session.dart';
import '../../../core/format.dart';
import '../../../core/theme.dart';
import '../../auth/application/auth_service.dart';
import '../../auth/presentation/auth_header.dart';
import '../../auth/presentation/phone_otp_form.dart';

final _meProvider = FutureProvider.autoDispose<Map<String, dynamic>>(
  (ref) async => (await ref.read(apiClientProvider).get('/me')) as Map<String, dynamic>,
);

/// Name, gender and (for Google/Apple sign-ups) a verified phone. Saving sets onboarded_at
/// server side; updateFromMe then lets the router move on.
class OnboardingScreen extends ConsumerWidget {
  const OnboardingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AuthHeader(
            eyebrow: 'ONE LAST STEP',
            title: 'Finish your profile',
            subtitle: 'Co-travellers see your name and gender before they ride with you.',
            trailing: TextButton(
              onPressed: () => ref.read(sessionProvider.notifier).signOut(),
              style: TextButton.styleFrom(foregroundColor: AppColors.accentSoft),
              child: const Text('Sign out'),
            ),
          ),
          Expanded(
            child: ref.watch(_meProvider).when(
                  data: (me) => _OnboardingForm(me: me),
                  loading: () => const Center(child: CircularProgressIndicator()),
                  error: (e, _) => Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(e is ApiException ? e.message : 'Something went wrong'),
                        TextButton(onPressed: () => ref.invalidate(_meProvider), child: const Text('Try again')),
                      ],
                    ),
                  ),
                ),
          ),
        ],
      ),
    );
  }
}

class _OnboardingForm extends ConsumerStatefulWidget {
  const _OnboardingForm({required this.me});
  final Map<String, dynamic> me;

  @override
  ConsumerState<_OnboardingForm> createState() => _OnboardingFormState();
}

class _OnboardingFormState extends ConsumerState<_OnboardingForm> {
  late final _name = TextEditingController(text: widget.me['name'] as String? ?? '');
  late String? _gender = widget.me['gender'] as String?;
  late String? _verifiedPhone = widget.me['phone_verified_at'] == null ? null : widget.me['phone'] as String?;
  Map<String, String> _fieldErrors = const {};
  String? _error;
  bool _saving = false;

  ApiClient get _api => ref.read(apiClientProvider);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<int> _sendPhoneCode(String phone) async => resendAfter(await _api.post('/me/phone/send', data: {'phone': phone}));

  Future<void> _verifyPhone(String phone, String code) async {
    final me = (await _api.post('/me/phone/verify', data: {'phone': phone, 'code': code})) as Map<String, dynamic>;
    if (!mounted) return;
    setState(() => _verifiedPhone = me['phone'] as String?);
    ref.read(sessionProvider.notifier).updateFromMe(me);
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final errors = {
      if (name.isEmpty) 'name': 'Enter your name',
      if (_gender == null) 'gender': 'Choose one',
    };
    setState(() {
      _fieldErrors = errors;
      _error = null;
    });
    if (errors.isNotEmpty) return;
    setState(() => _saving = true);
    try {
      final me = (await _api.patch('/me', data: {'name': name, 'gender': _gender})) as Map<String, dynamic>;
      if (!mounted) return; // signed out while saving
      ref.read(sessionProvider.notifier).updateFromMe(me);
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => e.fields.isEmpty ? _error = authErrorText(e) : _fieldErrors = e.fields);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final genderError = _fieldErrors['gender'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('name-field'),
                  controller: _name,
                  maxLength: 60,
                  textCapitalization: TextCapitalization.words,
                  autofillHints: const [AutofillHints.name],
                  decoration: InputDecoration(labelText: 'Full name', counterText: '', errorText: _fieldErrors['name']),
                ),
                const SizedBox(height: 20),
                Text('Gender', style: text.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (value, label) in const [('male', 'Male'), ('female', 'Female'), ('other', 'Other')])
                      ChoiceChip(
                        label: Text(label),
                        selected: _gender == value,
                        onSelected: (_) => setState(() => _gender = value),
                      ),
                  ],
                ),
                if (genderError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 4),
                    child: Text(genderError, style: const TextStyle(color: AppColors.danger, fontSize: 12)),
                  ),
                const SizedBox(height: 28),
                Text('Mobile number', style: text.titleSmall),
                const SizedBox(height: 8),
                if (_verifiedPhone != null)
                  Row(
                    children: [
                      const Icon(Icons.check_circle, color: AppColors.success, size: 20),
                      const SizedBox(width: 8),
                      Text('${phoneText(_verifiedPhone!)} verified', style: text.bodyMedium),
                    ],
                  )
                else ...[
                  Text('Co-travellers and owners need a number that works.', style: text.bodySmall),
                  const SizedBox(height: 12),
                  PhoneOtpForm(send: _sendPhoneCode, verify: _verifyPhone),
                ],
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Container(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.line))),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(_error!, style: const TextStyle(color: AppColors.danger, fontSize: 13)),
                ),
              FilledButton(
                onPressed: _saving || _verifiedPhone == null ? null : _save,
                child: Text(_verifiedPhone == null ? 'Verify your number to continue' : 'Save and continue'),
              ),
            ],
          ),
        ),
        ),
      ],
    );
  }
}
