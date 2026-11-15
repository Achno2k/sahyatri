import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/widgets/fields.dart';
import '../../../core/widgets/ink_header.dart';
import '../../../core/widgets/place_field.dart' show FieldRow;
import 'package:intl/intl.dart';

import '../../../core/api/api_exception.dart';
import '../data/me_repository.dart';

class EditProfileScreen extends ConsumerWidget {
  const EditProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider).valueOrNull;
    return Scaffold(
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const InkHeader(title: 'Edit profile'),
        Expanded(child: me == null ? const Center(child: CircularProgressIndicator()) : _Form(me: me)),
      ]),
    );
  }
}

class _Form extends ConsumerStatefulWidget {
  const _Form({required this.me});
  final Me me;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

class _FormState extends ConsumerState<_Form> {
  late final _name = TextEditingController(text: widget.me.name);
  late final _email = TextEditingController(text: widget.me.email ?? '');
  late final _bio = TextEditingController(text: widget.me.bio ?? '');
  late String? _gender = widget.me.gender;
  late DateTime? _dob = widget.me.dob == null ? null : DateTime.tryParse(widget.me.dob!);
  Map<String, String> _errors = const {};
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _bio.dispose();
    super.dispose();
  }

  String? _orNull(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return setState(() => _errors = {'name': 'Enter your name'});
    setState(() {
      _saving = true;
      _errors = const {};
    });
    try {
      await ref.read(meProvider.notifier).save({
        'name': name,
        'gender': ?_gender,
        'email': _orNull(_email),
        'dob': _dob == null ? null : DateFormat('yyyy-MM-dd').format(_dob!),
        'bio': _orNull(_bio),
      });
      if (mounted) context.pop();
    } on ApiError catch (e) {
      if (!mounted) return; // user left while the request was in flight
      if (e.fields.isNotEmpty) {
        setState(() => _errors = e.fields);
      } else {
        _snack(e.message);
      }
    } on ApiException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _pickDob() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dob ?? DateTime(now.year - 25),
      firstDate: DateTime(1900),
      lastDate: now.subtract(const Duration(days: 1)),
    );
    if (picked != null) setState(() => _dob = picked);
  }

  static const _genders = {'male': 'Male', 'female': 'Female', 'other': 'Other'};

  Future<void> _pickGender() async {
    final g = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          for (final e in _genders.entries)
            ListTile(
              leading: Icon(e.key == _gender ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: e.key == _gender ? AppColors.brand : AppColors.muted),
              title: Text(e.value),
              onTap: () => Navigator.pop(context, e.key),
            ),
        ],
      ),
    );
    if (g != null) setState(() => _gender = g);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const FieldLabel('Name'),
                  TextField(
                    key: const Key('Name'),
                    controller: _name,
                    maxLength: 60,
                    buildCounter: counterNearLimit(10),
                    textCapitalization: TextCapitalization.words,
                    style: t.titleMedium,
                    decoration: underlineInput(error: _errors['name']),
                  ),
                  const SizedBox(height: 8),
                  FieldRow(
                    label: 'Gender',
                    value: _genders[_gender],
                    placeholder: 'Choose one',
                    onTap: _pickGender,
                    trailing: const Icon(Icons.expand_more, color: AppColors.muted),
                  ),
                  FieldError(_errors['gender']),
                  const Divider(height: 16),
                  FieldRow(
                    label: 'Date of birth (optional)',
                    value: _dob == null ? null : DateFormat('d MMM yyyy').format(_dob!),
                    placeholder: 'Not set',
                    onTap: _pickDob,
                    trailing: _dob == null
                        ? const Icon(Icons.calendar_today_outlined, size: 18, color: AppColors.muted)
                        : IconButton(
                            tooltip: 'Clear date of birth',
                            icon: const Icon(Icons.close, size: 20, color: AppColors.muted),
                            onPressed: () => setState(() => _dob = null),
                          ),
                  ),
                  FieldError(_errors['dob']),
                ]),
              ),
            ),
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const FieldLabel('Email (optional)'),
                  TextField(
                    key: const Key('Email (optional)'),
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    style: t.titleMedium,
                    decoration: underlineInput(hint: 'e.g. you@example.com', error: _errors['email']),
                  ),
                  const SizedBox(height: 20),
                  const FieldLabel('About me (optional)'),
                  const SizedBox(height: 8),
                  PanelField(
                    key: const Key('Bio (optional)'),
                    controller: _bio,
                    hint: 'Where you usually travel, what you like on a drive',
                    maxLength: 500,
                    minLines: 3,
                    maxLines: 6,
                  ),
                  FieldError(_errors['bio']),
                ]),
              ),
            ),
          ],
        ),
      ),
      BottomActionBar(child: FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save'))),
    ]);
  }
}
