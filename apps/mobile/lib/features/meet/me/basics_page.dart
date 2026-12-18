import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../common/meet_explore_labels.dart';
import '../common/meet_perks.dart';

/// Today's mood, for 24 hours, or none.
Future<void> showMeetMoodSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      // Above the Meet tab bar, which otherwise covers the last row, and allowed to grow
      // and scroll: thirteen moods no longer fit the default half-height sheet.
      useRootNavigator: true,
      isScrollControlled: true,
      builder: (_) => const _MoodSheet(),
    );

class _MoodSheet extends ConsumerWidget {
  const _MoodSheet();

  Future<void> _set(BuildContext context, WidgetRef ref, String? mood) async {
    final done = await runMeetAction<MeetMoodResult>(
      context,
      ref,
      null,
      (_) => ref.read(meetExploreRepositoryProvider).setMood(mood),
    );
    if (done == null || !context.mounted) return;
    ref.invalidate(meetMyDetailsProvider);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.meetMoodSet,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: SSpacing.md),
            Wrap(
              spacing: SSpacing.sm,
              runSpacing: SSpacing.sm,
              children: <Widget>[
                for (final mood in kMeetMoods)
                  ActionChip(
                    key: ValueKey<String>('meet.mood.$mood'),
                    avatar: Text(MeetExLabels.moodEmoji(mood)),
                    label: Text(MeetExLabels.mood(l10n, mood)),
                    onPressed: () => _set(context, ref, mood),
                  ),
                ActionChip(
                  key: const ValueKey<String>('meet.mood.clear'),
                  label: Text(l10n.meetMoodClear),
                  onPressed: () => _set(context, ref, null),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Basics and languages: height, kids, smoking, drinking, work, education,
/// ethnicity and star sign, each optional. Ethnicity is sensitive: the
/// first time it is set the person is asked to agree to it being shown.
class MeetBasicsPage extends ConsumerStatefulWidget {
  const MeetBasicsPage({super.key});

  @override
  ConsumerState<MeetBasicsPage> createState() => _MeetBasicsPageState();
}

class _MeetBasicsPageState extends ConsumerState<MeetBasicsPage> {
  MeetBasics? _b;
  List<String>? _languages;
  bool _busy = false;

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final saved = ref.read(meetMyDetailsProvider).value?.basics;
    final b = _b ?? saved ?? const MeetBasics();
    var consent = false;
    // Asked once, when ethnicity is first given or changed; one already on
    // the profile was agreed to then.
    if (b.ethnicity != null && b.ethnicity != saved?.ethnicity) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(l10n.meetBasicsEthnicity),
          content: Text(l10n.meetBasicsEthnicityConsent),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(d).pop(false),
              child: Text(l10n.actionCancel),
            ),
            TextButton(
              key: const ValueKey<String>('meet.basics.consent'),
              onPressed: () => Navigator.of(d).pop(true),
              child: Text(l10n.meetBasicsAgree),
            ),
          ],
        ),
      );
      if (yes != true || !mounted) return;
      consent = true;
    }
    setState(() => _busy = true);
    final done = await runMeetAction<MeetBasics>(
      context,
      ref,
      null,
      (_) => ref
          .read(meetExploreRepositoryProvider)
          .setBasics(
            b,
            before: saved,
            languages: _languages,
            sensitiveConsent: consent,
          ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (done != null) {
      ref.invalidate(meetMyDetailsProvider);
      showMeetMessage(context, l10n.meetBasicsSaved);
      context.leave(AppRoutes.meetMe);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final mine = ref.watch(meetMyDetailsProvider);
    final b = _b ?? mine.value?.basics ?? const MeetBasics();
    final langs = _languages ?? mine.value?.languages ?? const <String>[];
    MeetBasics copy({
      Object? height = _keep,
      Object? kids = _keep,
      Object? smoking = _keep,
      Object? drinking = _keep,
      Object? work = _keep,
      Object? education = _keep,
      Object? ethnicity = _keep,
      Object? zodiac = _keep,
    }) => MeetBasics(
      heightCm: height == _keep ? b.heightCm : height as int?,
      kids: kids == _keep ? b.kids : kids as String?,
      smoking: smoking == _keep ? b.smoking : smoking as String?,
      drinking: drinking == _keep ? b.drinking : drinking as String?,
      work: work == _keep ? b.work : work as String?,
      education: education == _keep ? b.education : education as String?,
      ethnicity: ethnicity == _keep ? b.ethnicity : ethnicity as String?,
      zodiac: zodiac == _keep ? b.zodiac : zodiac as String?,
    );
    Widget pick(
      String key,
      String label,
      String? value,
      List<String> values,
      String Function(String) name,
      MeetBasics Function(String?) apply,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: SSpacing.md),
      child: DropdownButtonFormField<String?>(
        key: ValueKey<String>('meet.basics.$key'),
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: <DropdownMenuItem<String?>>[
          DropdownMenuItem<String?>(
            child: Text(l10n.meetBasicsUnset, overflow: TextOverflow.ellipsis),
          ),
          for (final v in values)
            DropdownMenuItem<String?>(
              value: v,
              child: Text(name(v), overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (v) => setState(() => _b = apply(v)),
      ),
    );
    return Scaffold(
      backgroundColor: context.meetColors.background,
      appBar: AppBar(title: Text(l10n.meetBasicsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        children: <Widget>[
          Text(
            b.heightCm == null
                ? l10n.meetBasicsHeight
                : '${l10n.meetBasicsHeight}: '
                      '${MeetExLabels.height(l10n, b.heightCm!)}',
          ),
          Slider(
            key: const ValueKey<String>('meet.basics.height'),
            min: MeetBasics.minHeightCm.toDouble(),
            max: MeetBasics.maxHeightCm.toDouble(),
            value: (b.heightCm ?? 170).toDouble(),
            onChanged: (v) => setState(() => _b = copy(height: v.round())),
          ),
          pick(
            'work',
            l10n.meetBasicsWork,
            b.work,
            MeetBasics.workValues,
            (v) => MeetExLabels.work(l10n, v),
            (v) => copy(work: v),
          ),
          pick(
            'education',
            l10n.meetBasicsEducation,
            b.education,
            MeetBasics.educationValues,
            (v) => MeetExLabels.education(l10n, v),
            (v) => copy(education: v),
          ),
          pick(
            'kids',
            l10n.meetBasicsKids,
            b.kids,
            MeetBasics.kidsValues,
            (v) => MeetExLabels.kids(l10n, v),
            (v) => copy(kids: v),
          ),
          pick(
            'smoking',
            l10n.meetBasicsSmoking,
            b.smoking,
            MeetBasics.smokingValues,
            (v) => MeetExLabels.smoking(l10n, v),
            (v) => copy(smoking: v),
          ),
          pick(
            'drinking',
            l10n.meetBasicsDrinking,
            b.drinking,
            MeetBasics.drinkingValues,
            (v) => MeetExLabels.drinking(l10n, v),
            (v) => copy(drinking: v),
          ),
          pick(
            'zodiac',
            l10n.meetBasicsZodiac,
            b.zodiac,
            MeetBasics.zodiacValues,
            (v) => MeetExLabels.zodiac(l10n, v),
            (v) => copy(zodiac: v),
          ),
          pick(
            'ethnicity',
            l10n.meetBasicsEthnicity,
            b.ethnicity,
            MeetBasics.ethnicityValues,
            (v) => MeetExLabels.ethnicity(l10n, v),
            (v) => copy(ethnicity: v),
          ),
          Text(l10n.meetProfileLanguages),
          const SizedBox(height: SSpacing.sm),
          Wrap(
            spacing: SSpacing.sm,
            runSpacing: SSpacing.sm,
            children: <Widget>[
              for (final code in MeetBasics.languageValues)
                FilterChip(
                  key: ValueKey<String>('meet.basics.lang.$code'),
                  label: Text(MeetExLabels.language(code)),
                  selected: langs.contains(code),
                  onSelected: (on) => setState(() {
                    final next = <String>[...langs];
                    if (on) {
                      if (next.length < MeetBasics.maxLanguages) next.add(code);
                    } else {
                      next.remove(code);
                    }
                    _languages = next;
                  }),
                ),
            ],
          ),
          const SizedBox(height: SSpacing.xl),
          SButton(
            key: const ValueKey<String>('meet.basics.save'),
            label: l10n.actionSave,
            loading: _busy,
            onPressed: _busy ? null : _save,
          ),
          const SizedBox(height: SSpacing.md),
          SButton(
            key: const ValueKey<String>('meet.basics.prefs'),
            label: l10n.meetPrefsTitle,
            variant: SButtonVariant.secondary,
            onPressed: () => context.push(AppRoutes.meetMePrefs),
          ),
        ],
      ),
    );
  }
}

const Object _keep = Object();
