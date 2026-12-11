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

/// Filters (design §6.3 item 15): age range, how far, intents, and "Show
/// me", which is never shown to anyone and never visible to staff. Intents
/// live here, not on the card (the owner's direction of 2026-11-30).
class MeetFiltersPage extends ConsumerWidget {
  const MeetFiltersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final me = ref.watch(meetMyProfileProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.meetFilters)),
      body: MeetAsync<MeetMyProfile>(
        value: me,
        onRetry: () => ref.invalidate(meetMyProfileProvider),
        data: (p) => _Form(initial: p.prefs),
      ),
    );
  }
}

class _Form extends ConsumerStatefulWidget {
  const _Form({required this.initial});

  final MeetDiscoveryPrefs initial;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

class _FormState extends ConsumerState<_Form> {
  late RangeValues _ages = RangeValues(
    widget.initial.ageMin.toDouble(),
    widget.initial.ageMax.toDouble(),
  );
  late int _band = widget.initial.maxBandKm;
  late final Set<MeetIntent> _intents = widget.initial.intents.toSet();
  late Seeking _seeking = widget.initial.seeking;
  bool _consent = false;
  bool _busy = false;

  bool get _needsConsent => _seeking != Seeking.everyone;

  Future<void> _save() async {
    setState(() => _busy = true);
    final prefs = MeetDiscoveryPrefs(
      seeking: _seeking,
      ageMin: _ages.start.round(),
      ageMax: _ages.end.round(),
      maxBandKm: _band,
      intents: _intents.toList(),
    );
    final done = await runMeetIntent<bool>(context, ref, MeetIntents.setPrefs, (
      key,
    ) async {
      await ref
          .read(meetProfileRepositoryProvider)
          .setDiscoveryPrefs(
            prefs,
            sensitiveConsent: _needsConsent && _consent,
            idempotencyKey: key,
          );
      return true;
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (done == true) {
      ref.invalidate(meetMyProfileProvider);
      context.leave(AppRoutes.meetDiscover);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return ListView(
      padding: const EdgeInsets.all(SSpacing.gutter),
      children: <Widget>[
        Text(l10n.meetAgeRange, style: theme.textTheme.titleMedium),
        Text('${_ages.start.round()} to ${_ages.end.round()}'),
        RangeSlider(
          values: _ages,
          min: 18,
          max: 99,
          divisions: 81,
          labels: RangeLabels('${_ages.start.round()}', '${_ages.end.round()}'),
          // Without this a screen reader announces each handle as a percentage
          // of the track ("0%", "52%") instead of the age it stands for.
          semanticFormatterCallback: (v) => '${v.round()}',
          onChanged: (v) => setState(() => _ages = v),
        ),
        const SizedBox(height: SSpacing.lg),
        Text(l10n.meetMaxDistance, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        Wrap(
          spacing: SSpacing.sm,
          runSpacing: SSpacing.sm,
          children: <Widget>[
            for (final km in kMeetMaxBandKm)
              ChoiceChip(
                key: ValueKey<String>('meet.filters.band.$km'),
                label: Text(l10n.meetWithinKm(km)),
                selected: _band == km,
                onSelected: (_) => setState(() => _band = km),
              ),
          ],
        ),
        const SizedBox(height: SSpacing.xl),
        Text(l10n.meetIntentsTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        Wrap(
          spacing: SSpacing.sm,
          runSpacing: SSpacing.sm,
          children: <Widget>[
            for (final i in MeetIntent.values)
              FilterChip(
                key: ValueKey<String>('meet.filters.intent.${i.wire}'),
                label: Text(MeetLabels.intent(l10n, i)),
                selected: _intents.contains(i),
                onSelected: (on) =>
                    setState(() => on ? _intents.add(i) : _intents.remove(i)),
              ),
          ],
        ),
        Text(l10n.meetIntentsNote, style: muted),
        const SizedBox(height: SSpacing.xl),
        Text(l10n.meetShowMe, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        SegmentedButton<Seeking>(
          segments: <ButtonSegment<Seeking>>[
            ButtonSegment<Seeking>(
              value: Seeking.everyone,
              label: Text(l10n.meetSeekingEveryone),
            ),
            ButtonSegment<Seeking>(
              value: Seeking.women,
              label: Text(l10n.meetSeekingWomen),
            ),
            ButtonSegment<Seeking>(
              value: Seeking.men,
              label: Text(l10n.meetSeekingMen),
            ),
          ],
          selected: <Seeking>{_seeking},
          onSelectionChanged: (s) => setState(() => _seeking = s.first),
        ),
        const SizedBox(height: SSpacing.sm),
        Text(l10n.meetShowMeNote, style: muted),
        if (_needsConsent)
          CheckboxListTile(
            key: const ValueKey<String>('meet.filters.consent'),
            contentPadding: EdgeInsets.zero,
            value: _consent,
            onChanged: (v) => setState(() => _consent = v ?? false),
            title: Text(l10n.meetSensitiveConsent),
          ),
        const SizedBox(height: SSpacing.xl),
        SButton(
          key: const ValueKey<String>('meet.filters.save'),
          label: l10n.actionSave,
          loading: _busy,
          onPressed: _needsConsent && !_consent ? null : _save,
        ),
      ],
    );
  }
}
