import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import 'profile_fields.dart';

/// Edit profile: first name, bio, intent, interests, gender and prompts.
/// Text is screened on the server: a phone number, email, link or handle,
/// or money talk, is refused with nothing saved.
class MeetEditProfilePage extends ConsumerWidget {
  const MeetEditProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final me = ref.watch(meetMyProfileProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.meetEditProfile)),
      body: MeetAsync<MeetMyProfile>(
        value: me,
        onRetry: () => ref.invalidate(meetMyProfileProvider),
        data: (p) => _Form(profile: p),
      ),
    );
  }
}

class _Form extends ConsumerStatefulWidget {
  const _Form({required this.profile});

  final MeetMyProfile profile;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

class _FormState extends ConsumerState<_Form> {
  late final MeetOwnProfile? _p = widget.profile.profile;
  late final TextEditingController _name = TextEditingController(
    text: _p?.firstName ?? '',
  );
  late final TextEditingController _bio = TextEditingController(
    text: _p?.bio ?? '',
  );
  late MeetIntent? _intent = _p?.intent;
  late Set<String> _interests = <String>{...?_p?.interests};
  late MeetGender? _gender = _p?.gender;
  late bool _showGender = _p?.showGender ?? false;
  bool _consent = false;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final clearGender = _gender == null && _p?.gender != null;
    // Gender is sent only when it changed, with the consent that covers it.
    final newGender = _gender != _p?.gender ? _gender : null;
    final done = await runMeetIntent<MeetOwnProfile>(
      context,
      ref,
      MeetIntents.saveProfile,
      (key) => ref
          .read(meetProfileRepositoryProvider)
          .saveProfile(
            MeetProfileDraft(
              firstName: _name.text.trim(),
              bio: _bio.text.trim(),
              intent: _intent,
              gender: newGender,
              clearGender: clearGender,
              showGender: _gender == null ? false : _showGender,
              interests: _interests.toList(),
              sensitiveConsent: newGender == null ? null : _consent,
            ),
            idempotencyKey: key,
          ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (done != null) {
      ref
        ..invalidate(meetMyProfileProvider)
        ..invalidate(meetAccessProvider);
      context.leave(AppRoutes.meetMe);
    }
  }

  Future<void> _addPrompt() async {
    final l10n = AppLocalizations.of(context);
    final catalogue = widget.profile.catalogue.prompts;
    final used = widget.profile.prompts.map((p) => p.promptKey).toSet();
    final key = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (s) => MeetFrame(
        child: SafeArea(
          child: ListView(
            children: <Widget>[
              for (final k in catalogue)
                if (!used.contains(k))
                  ListTile(
                    key: ValueKey<String>('meet.prompt.$k'),
                    title: Text(MeetLabels.prompt(l10n, k)),
                    onTap: () => Navigator.of(s).pop(k),
                  ),
            ],
          ),
        ),
      ),
    );
    if (key == null || !mounted) return;
    final answer = await showDialog<String>(
      context: context,
      builder: (_) => _AnswerDialog(title: MeetLabels.prompt(l10n, key)),
    );
    if (answer == null || !mounted) return;
    final position = widget.profile.prompts.length;
    final id = await runMeetIntent<String>(
      context,
      ref,
      MeetIntents.savePrompt(position),
      (k) => ref
          .read(meetProfileRepositoryProvider)
          .savePrompt(
            promptKey: key,
            answer: answer,
            position: position,
            idempotencyKey: k,
          ),
    );
    if (id != null) ref.invalidate(meetMyProfileProvider);
  }

  Future<void> _removePrompt(MeetOwnPrompt prompt) async {
    final done = await runMeetIntent<bool>(
      context,
      ref,
      MeetIntents.removePrompt(prompt.id),
      (key) async {
        await ref
            .read(meetProfileRepositoryProvider)
            .removePrompt(prompt.id, idempotencyKey: key);
        return true;
      },
    );
    if (done == true) ref.invalidate(meetMyProfileProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final prompts = widget.profile.prompts;
    final area = widget.profile.profile?.area?.label;
    return ListView(
      padding: const EdgeInsets.all(SSpacing.gutter),
      children: <Widget>[
        Text(l10n.meetAreaTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        if (area == null) ...<Widget>[
          Text(l10n.meetAreaNotSet),
          const SizedBox(height: SSpacing.sm),
        ],
        MeetAreaField(area: area, keyPrefix: 'meet.edit'),
        const SizedBox(height: SSpacing.xl),
        TextField(
          key: const ValueKey<String>('meet.edit.name'),
          controller: _name,
          maxLength: 30,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: l10n.meetFirstName),
        ),
        TextField(
          key: const ValueKey<String>('meet.edit.bio'),
          controller: _bio,
          maxLength: 300,
          maxLines: 4,
          minLines: 2,
          decoration: InputDecoration(labelText: l10n.meetBio),
        ),
        const SizedBox(height: SSpacing.md),
        Text(l10n.meetIntentsTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        MeetIntentPicker(
          value: _intent,
          onChanged: (i) => setState(() => _intent = i),
        ),
        const SizedBox(height: SSpacing.xl),
        Text(l10n.meetInterestsTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        MeetInterestPicker(
          catalogue: widget.profile.catalogue.interests,
          selected: _interests,
          onChanged: (s) => setState(() => _interests = s),
        ),
        const SizedBox(height: SSpacing.xl),
        Text(l10n.meetYouTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        MeetGenderPicker(
          gender: _gender,
          show: _showGender,
          consent: _consent,
          onGender: (g) => setState(() => _gender = g),
          onShow: (v) => setState(() => _showGender = v),
          onConsent: (v) => setState(() => _consent = v),
        ),
        const SizedBox(height: SSpacing.xl),
        Text(l10n.meetPromptsTitle, style: theme.textTheme.titleMedium),
        for (final p in prompts)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(MeetLabels.prompt(l10n, p.promptKey)),
            subtitle: Text(p.answer),
            trailing: IconButton(
              tooltip: l10n.meetRemove,
              icon: const Icon(Icons.close_rounded),
              onPressed: () => _removePrompt(p),
            ),
          ),
        if (prompts.length < 3)
          TextButton.icon(
            key: const ValueKey<String>('meet.edit.addPrompt'),
            onPressed: _addPrompt,
            icon: const Icon(Icons.add_rounded),
            label: Text(l10n.meetAddPrompt),
          ),
        const SizedBox(height: SSpacing.xl),
        SButton(
          key: const ValueKey<String>('meet.edit.save'),
          label: l10n.actionSave,
          loading: _busy,
          onPressed: _gender != null && !_consent && _gender != _p?.gender
              ? null
              : _save,
        ),
      ],
    );
  }
}

/// The answer to a prompt. Its text lives as long as the dialog is on
/// screen, which is a little longer than until it is answered.
class _AnswerDialog extends StatefulWidget {
  const _AnswerDialog({required this.title});

  final String title;

  @override
  State<_AnswerDialog> createState() => _AnswerDialogState();
}

class _AnswerDialogState extends State<_AnswerDialog> {
  final TextEditingController _answer = TextEditingController();

  @override
  void dispose() {
    _answer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey<String>('meet.prompt.answer'),
        controller: _answer,
        maxLength: 150,
        autofocus: true,
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          key: const ValueKey<String>('meet.prompt.save'),
          onPressed: () {
            final text = _answer.text.trim();
            Navigator.of(context).pop(text.isEmpty ? null : text);
          },
          child: Text(l10n.actionSave),
        ),
      ],
    );
  }
}
