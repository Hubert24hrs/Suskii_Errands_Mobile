import 'package:flutter/material.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_labels.dart';

/// The profile fields shared by onboarding and Edit profile.

const int kMeetMaxInterests = 8;

class MeetIntentPicker extends StatelessWidget {
  const MeetIntentPicker({
    required this.value,
    required this.onChanged,
    super.key,
  });

  final MeetIntent? value;
  final ValueChanged<MeetIntent> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Wrap(
      spacing: SSpacing.sm,
      runSpacing: SSpacing.sm,
      children: <Widget>[
        for (final i in MeetIntent.values)
          ChoiceChip(
            key: ValueKey<String>('meet.intent.${i.wire}'),
            label: Text(MeetLabels.intent(l10n, i)),
            selected: value == i,
            onSelected: (_) => onChanged(i),
          ),
      ],
    );
  }
}

class MeetInterestPicker extends StatelessWidget {
  const MeetInterestPicker({
    required this.catalogue,
    required this.selected,
    required this.onChanged,
    super.key,
  });

  final List<String> catalogue;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(l10n.meetInterestsCount(selected.length, kMeetMaxInterests)),
        const SizedBox(height: SSpacing.sm),
        Wrap(
          spacing: SSpacing.sm,
          runSpacing: SSpacing.sm,
          children: <Widget>[
            for (final k in catalogue)
              FilterChip(
                key: ValueKey<String>('meet.interest.$k'),
                label: Text(MeetLabels.interest(l10n, k)),
                selected: selected.contains(k),
                onSelected: (on) {
                  final next = <String>{...selected};
                  if (on) {
                    if (next.length >= kMeetMaxInterests) return;
                    next.add(k);
                  } else {
                    next.remove(k);
                  }
                  onChanged(next);
                },
              ),
          ],
        ),
      ],
    );
  }
}

/// Gender: optional and hidden by default, with the sensitive-data note.
class MeetGenderPicker extends StatelessWidget {
  const MeetGenderPicker({
    required this.gender,
    required this.show,
    required this.consent,
    required this.onGender,
    required this.onShow,
    required this.onConsent,
    super.key,
  });

  final MeetGender? gender;
  final bool show;
  final bool consent;
  final ValueChanged<MeetGender?> onGender;
  final ValueChanged<bool> onShow;
  final ValueChanged<bool> onConsent;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: SSpacing.sm,
          children: <Widget>[
            for (final g in MeetGender.values)
              ChoiceChip(
                key: ValueKey<String>('meet.gender.${g.name}'),
                label: Text(
                  g == MeetGender.woman
                      ? l10n.meetGenderWoman
                      : l10n.meetGenderMan,
                ),
                selected: gender == g,
                onSelected: (on) => onGender(on ? g : null),
              ),
          ],
        ),
        const SizedBox(height: SSpacing.sm),
        Text(
          l10n.meetGenderNote,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (gender != null) ...<Widget>[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.meetShowGender),
            value: show,
            onChanged: onShow,
          ),
          CheckboxListTile(
            key: const ValueKey<String>('meet.gender.consent'),
            contentPadding: EdgeInsets.zero,
            value: consent,
            onChanged: (v) => onConsent(v ?? false),
            title: Text(l10n.meetSensitiveConsent),
          ),
        ],
      ],
    );
  }
}
