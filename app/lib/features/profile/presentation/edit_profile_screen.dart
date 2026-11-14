import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/widgets/ink_header.dart';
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

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(height: 14);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _name,
          maxLength: 60,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: 'Name', errorText: _errors['name']),
        ),
        gap,
        DropdownButtonFormField<String>(
          initialValue: _gender,
          decoration: InputDecoration(labelText: 'Gender', errorText: _errors['gender']),
          items: const [
            DropdownMenuItem(value: 'male', child: Text('Male')),
            DropdownMenuItem(value: 'female', child: Text('Female')),
            DropdownMenuItem(value: 'other', child: Text('Other')),
          ],
          onChanged: (v) => setState(() => _gender = v),
        ),
        gap,
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          decoration: InputDecoration(labelText: 'Email (optional)', errorText: _errors['email']),
        ),
        gap,
        InputDecorator(
          decoration: InputDecoration(
            labelText: 'Date of birth (optional)',
            errorText: _errors['dob'],
            suffixIcon: _dob == null
                ? null
                : IconButton(
                    tooltip: 'Clear date of birth',
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => _dob = null),
                  ),
          ),
          child: InkWell(
            onTap: _pickDob,
            child: Text(_dob == null ? 'Not set' : DateFormat('d MMM yyyy').format(_dob!)),
          ),
        ),
        gap,
        TextField(
          controller: _bio,
          maxLength: 500,
          minLines: 3,
          maxLines: 6,
          decoration: InputDecoration(labelText: 'Bio (optional)', errorText: _errors['bio'], alignLabelWithHint: true),
        ),
        const SizedBox(height: 20),
        FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save')),
      ],
    );
  }
}
