import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/error_l10n.dart';
import '../../../app/idempotency_keys.dart';
import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../me/photos_page.dart';
import '../me/profile_fields.dart';
import '../shell/meet_shell.dart';

/// Building a Meet profile, a step at a time with a progress bar (design
/// §6.3 item 2): first name, photos, what you are here for and interests,
/// gender (optional, hidden by default), your approximate area, privacy,
/// then a review. Each step saves as it goes, so leaving halfway keeps what
/// was done, and coming back opens at the first page still to do.
class MeetOnboardingPage extends ConsumerStatefulWidget {
  const MeetOnboardingPage({super.key});

  @override
  ConsumerState<MeetOnboardingPage> createState() => _MeetOnboardingPageState();
}

enum _Step { name, photos, intent, you, area, privacy, review }

class _MeetOnboardingPageState extends ConsumerState<MeetOnboardingPage> {
  _Step _step = _Step.name;
  final TextEditingController _name = TextEditingController();
  MeetIntent? _intent;
  Set<String> _interests = <String>{};
  MeetGender? _gender;
  bool _showGender = false;
  bool _consent = false;
  bool _hideFromErrands = true;
  bool _busy = false;
  bool _seeded = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _seed(MeetMyProfile p) {
    if (_seeded) return;
    _seeded = true;
    final own = p.profile;
    _name.text = own?.firstName ?? '';
    _intent = own?.intent;
    _interests = <String>{...?own?.interests};
    _gender = own?.gender;
    _showGender = own?.showGender ?? false;
    _hideFromErrands = p.privacy.hideFromErrandContacts;
    // Two pages before the area need no answer, and somebody who left before
    // them has not been asked. Every new profile starts with the intent
    // "open".
    final asked = own?.intent != MeetIntent.open || _interests.isNotEmpty;
    _step = switch (_unfinished(p)) {
      _Step.area when !asked => _Step.intent,
      _Step.area when own?.gender == null => _Step.you,
      final todo => todo ?? _Step.name,
    };
    if (_step == _Step.area) _promptForArea();
  }

  /// The first page without something the profile needs; null when it has
  /// everything.
  static _Step? _unfinished(MeetMyProfile p) {
    final own = p.profile;
    if ((own?.firstName ?? '').trim().isEmpty) return _Step.name;
    if (!p.photos.any(_usable)) return _Step.photos;
    if (own?.area?.label == null) return _Step.area;
    return null;
  }

  static bool _usable(MeetOwnPhoto photo) => switch (photo.status) {
    MeetPhotoStatus.processing ||
    MeetPhotoStatus.pendingReview ||
    MeetPhotoStatus.approved => true,
    MeetPhotoStatus.rejected ||
    MeetPhotoStatus.removed ||
    MeetPhotoStatus.failed => false,
  };

  Future<bool> _saveProfile(MeetProfileDraft draft) async {
    final done = await runMeetIntent<MeetOwnProfile>(
      context,
      ref,
      MeetIntents.saveProfile,
      (key) => ref
          .read(meetProfileRepositoryProvider)
          .saveProfile(draft, idempotencyKey: key),
    );
    if (done != null) ref.invalidate(meetMyProfileProvider);
    return done != null;
  }

  Future<void> _next() async {
    setState(() => _busy = true);
    var ok = true;
    switch (_step) {
      case _Step.name:
        ok = await _saveProfile(MeetProfileDraft(firstName: _name.text.trim()));
      case _Step.intent:
        ok = await _saveProfile(
          MeetProfileDraft(intent: _intent, interests: _interests.toList()),
        );
      case _Step.you:
        if (_gender != null) {
          ok = await _saveProfile(
            MeetProfileDraft(
              gender: _gender,
              showGender: _showGender,
              sensitiveConsent: _consent,
            ),
          );
        }
      case _Step.privacy:
        final next =
            (ref.read(meetMyProfileProvider).value?.privacy ??
                    const MeetPrivacy())
                .copyWith(hideFromErrandContacts: _hideFromErrands);
        ok =
            await runMeetIntent<MeetPrivacy>(
              context,
              ref,
              MeetIntents.setPrivacy(
                hideFromErrandContacts: next.hideFromErrandContacts,
                showGender: next.showGender,
                readReceipts: next.readReceipts,
              ),
              (key) => ref
                  .read(meetProfileRepositoryProvider)
                  .setPrivacy(next, idempotencyKey: key),
            ) !=
            null;
      case _Step.review:
        await _finish();
        return;
      case _Step.photos:
      case _Step.area:
        break;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) _step = _Step.values[_step.index + 1];
    });
    if (ok && _step == _Step.area) _promptForArea();
  }

  /// Arriving at "Your area" without one opens the location flow straight
  /// away, so the phone's own permission prompt follows the disclosure
  /// without a hunt for the button. The disclosure's Continue is still the
  /// consent the server records.
  void _promptForArea() {
    final area = ref.read(meetMyProfileProvider).value?.profile?.area?.label;
    if (area != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _step == _Step.area) {
        unawaited(updateMeetArea(context, ref));
      }
    });
  }

  Future<void> _finish() async {
    // The router goes by the state it has, and the one read before the
    // sign-up leads straight back to this page.
    final MeetState access;
    final MeetMyProfile me;
    try {
      access = await ref.refresh(meetAccessProvider.future);
      me = await ref.refresh(meetMyProfileProvider.future);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showMeetMessage(
        context,
        localizedError(AppLocalizations.of(context), error),
      );
      return;
    }
    if (!mounted) return;
    final todo = _unfinished(me);
    if (todo != null) {
      // The photo was refused in the meantime.
      setState(() {
        _busy = false;
        _step = todo;
      });
      return;
    }
    // Visible straight away when the profile is already complete; a profile
    // still waiting on a photo is shown by the server the first time it
    // becomes active (20261203130000).
    if (access.profile?.status == MeetProfileStatus.active) {
      try {
        await ref
            .read(meetProfileRepositoryProvider)
            .setDiscoverable(
              true,
              idempotencyKey: ref
                  .read(idempotencyKeysProvider)
                  .forIntent(MeetIntents.setDiscoverable(true)),
            );
        ref
            .read(idempotencyKeysProvider)
            .done(MeetIntents.setDiscoverable(true));
      } on Object {
        // Not complete yet: nothing to do, the toggle is there later.
      }
      ref
        ..invalidate(meetAccessProvider)
        ..invalidate(meetMyProfileProvider);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    context.go(AppRoutes.meetDiscover);
  }

  void _back() => setState(() => _step = _Step.values[_step.index - 1]);

  void _leave() => context.go(meetErrandsHome(ref));

  bool _canContinue(MeetMyProfile p) => switch (_step) {
    _Step.name => _name.text.trim().isNotEmpty,
    _Step.photos => p.photos.any(_usable),
    _Step.intent => _intent != null,
    _Step.you => _gender == null || _consent,
    _Step.area => p.profile?.area?.label != null,
    _Step.privacy || _Step.review => true,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final me = ref.watch(meetMyProfileProvider);
    if (me.value case final p?) _seed(p);
    // Riverpod reads a failed provider again only while something listens:
    // without this, Finish on a dropped connection would wait for ever.
    ref.listen<AsyncValue<MeetState>>(meetAccessProvider, (_, _) {});
    final steps = _Step.values.length;
    final first = _step == _Step.name;
    // As on the gate before it, which opens this alone.
    final close = IconButton(
      key: const ValueKey<String>('meet.onboarding.close'),
      tooltip: l10n.meetBackToErrands,
      icon: const Icon(Icons.close_rounded),
      onPressed: _leave,
    );
    return PopScope(
      // The phone's own Back would close the app.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) first ? _leave() : _back();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.meetOnboardingTitle),
          leading: first ? close : BackButton(onPressed: _back),
          actions: <Widget>[
            // A child-safety concern does not wait for a finished profile.
            IconButton(
              key: const ValueKey<String>('meet.onboarding.safety'),
              tooltip: l10n.meetSafetyCentre,
              icon: const Icon(Icons.shield_outlined),
              onPressed: () => context.push(AppRoutes.meetSafety),
            ),
            // Somebody who comes back is not on the first page.
            if (!first) close,
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(4),
            child: LinearProgressIndicator(value: (_step.index + 1) / steps),
          ),
        ),
        body: MeetAsync<MeetMyProfile>(
          value: me,
          onRetry: () => ref.invalidate(meetMyProfileProvider),
          data: (p) => Column(
            children: <Widget>[
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(SSpacing.gutter),
                  children: <Widget>[_body(context, l10n, p)],
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(SSpacing.gutter),
                  child: SButton(
                    key: const ValueKey<String>('meet.onboarding.next'),
                    label: _step == _Step.review
                        ? l10n.meetOnboardingFinish
                        : l10n.actionContinue,
                    loading: _busy,
                    onPressed: _canContinue(p) ? _next : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AppLocalizations l10n, MeetMyProfile p) {
    final theme = Theme.of(context);
    Widget title(String text) => Padding(
      padding: const EdgeInsets.only(bottom: SSpacing.md),
      child: Text(text, style: theme.textTheme.headlineSmall),
    );
    switch (_step) {
      case _Step.name:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            title(l10n.meetOnboardingName),
            TextField(
              key: const ValueKey<String>('meet.onboarding.name'),
              controller: _name,
              maxLength: 30,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(labelText: l10n.meetFirstName),
              onChanged: (_) => setState(() {}),
            ),
            Text(l10n.meetOnboardingNameNote),
          ],
        );
      case _Step.photos:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            title(l10n.meetOnboardingPhotos),
            Text(l10n.meetPhotosNote),
            const SizedBox(height: SSpacing.lg),
            MeetPhotoGrid(photos: p.photos),
          ],
        );
      case _Step.intent:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            title(l10n.meetOnboardingIntent),
            MeetIntentPicker(
              value: _intent,
              onChanged: (i) => setState(() => _intent = i),
            ),
            const SizedBox(height: SSpacing.xl),
            Text(l10n.meetInterestsTitle, style: theme.textTheme.titleMedium),
            const SizedBox(height: SSpacing.sm),
            MeetInterestPicker(
              catalogue: p.catalogue.interests,
              selected: _interests,
              onChanged: (s) => setState(() => _interests = s),
            ),
          ],
        );
      case _Step.you:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            title(l10n.meetYouTitle),
            MeetGenderPicker(
              gender: _gender,
              show: _showGender,
              consent: _consent,
              onGender: (g) => setState(() => _gender = g),
              onShow: (v) => setState(() => _showGender = v),
              onConsent: (v) => setState(() => _consent = v),
            ),
          ],
        );
      case _Step.area:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            title(l10n.meetAreaTitle),
            Text(l10n.meetAreaDisclosure, style: theme.textTheme.bodyLarge),
            const SizedBox(height: SSpacing.lg),
            MeetAreaField(
              area: p.profile?.area?.label,
              keyPrefix: 'meet.onboarding',
            ),
          ],
        );
      case _Step.privacy:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            title(l10n.meetPrivacy),
            SwitchListTile(
              key: const ValueKey<String>('meet.onboarding.hideErrands'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.meetHideFromErrandContacts),
              subtitle: Text(l10n.meetHideFromErrandContactsBody),
              value: _hideFromErrands,
              onChanged: (v) => setState(() => _hideFromErrands = v),
            ),
          ],
        );
      case _Step.review:
        final own = p.profile;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            title(l10n.meetOnboardingReview),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(own?.firstName ?? ''),
              subtitle: Text(
                <String>[
                  if (own?.intent != null)
                    MeetLabels.intent(l10n, own!.intent!),
                  ?own?.area?.label,
                ].join(' · '),
              ),
            ),
            // One checked photo is enough for the profile to show at once.
            if (!p.photos.any((ph) => ph.status == MeetPhotoStatus.approved))
              Text(l10n.meetPhotosReviewNote),
          ],
        );
    }
  }
}
