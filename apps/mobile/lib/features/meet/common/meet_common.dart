import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/country_follow.dart';
import '../../../app/device_location.dart';
import '../../../app/error_l10n.dart';
import '../../../app/idempotency_keys.dart';
import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../../../app/secure_screen.dart';
import 'meet_perks.dart';

/// Every Meet screen sits in this frame: Meet's theme, the photo loader for
/// `SNetworkPhoto`, and FLAG_SECURE where a screen shows other people's
/// photos or messages (§8.5).
///
/// Over the doodle wallpaper (owner, 2026-12-08) Meet is light or dark with
/// the rest of the app, on the same wallpaper. Without it, Meet is always
/// dark (design §6.2).
class MeetFrame extends ConsumerWidget {
  const MeetFrame({
    required this.child,
    this.secure = false,
    this.immersive = false,
    super.key,
  });

  final Widget child;
  final bool secure;

  /// A full-screen photo or colour (a status being viewed or written): dark
  /// whatever the app is, with no wallpaper behind it.
  final bool immersive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(meetPollProvider);
    final ambient = Theme.of(context);
    final doodle =
        !immersive && ambient.extension<SuskiiColors>()?.doodleInk != null;
    final framed = Theme(
      data: !doodle
          ? SAppTheme.dark()
          : ambient.brightness == Brightness.dark
          ? SAppTheme.dark(doodle: true)
          : SAppTheme.light(doodle: true),
      child: MeetPhotoScope(
        loader: ref.watch(meetPhotoLoaderProvider),
        session: ref.watch(sessionUserIdProvider) ?? '',
        dataSaver: ref.watch(meetDataSaverProvider),
        child: child,
      ),
    );
    return secure ? SecureScreen(child: framed) : framed;
  }
}

/// Loading, error and data for one async value, the way every Meet screen
/// shows them: a skeleton shaped like the list, the localised error with a
/// retry, then the content.
class MeetAsync<T> extends ConsumerStatefulWidget {
  const MeetAsync({
    required this.value,
    required this.data,
    required this.onRetry,
    this.loading,
    super.key,
  });

  final AsyncValue<T> value;
  final Widget Function(T data) data;
  final VoidCallback onRetry;
  final Widget? loading;

  @override
  ConsumerState<MeetAsync<T>> createState() => _MeetAsyncState<T>();
}

class _MeetAsyncState<T> extends ConsumerState<MeetAsync<T>> {
  /// The error already acted on, so a rebuild does not re-read the state.
  Object? _handled;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final value = widget.value;
    if (value.hasValue) return widget.data(value.requireValue);
    if (value.hasError) {
      final error = value.error!;
      if (meetAccessChanged(error) && !identical(error, _handled)) {
        _handled = error;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) ref.invalidate(meetAccessProvider);
        });
      }
      return SErrorState(
        title: l10n.stateErrorGeneric,
        message: localizedError(l10n, error),
        retryLabel: l10n.actionRetry,
        onRetry: widget.onRetry,
      );
    }
    return widget.loading ??
        ListView(
          padding: const EdgeInsets.all(SSpacing.gutter),
          children: const <Widget>[
            SSkeletonListTile(),
            SSkeletonListTile(),
            SSkeletonListTile(),
          ],
        );
  }
}

void showMeetMessage(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Runs one keyed action: the key is held for [intent] until it succeeds, so
/// a retry after a failure is the same operation to the server. A failure is
/// shown, localised, and returns null.
Future<T?> runMeetIntent<T>(
  BuildContext context,
  WidgetRef ref,
  String intent,
  Future<T> Function(String key) action, {
  bool goldForDailyLimit = false,
}) async {
  final keys = ref.read(idempotencyKeysProvider);
  final l10n = AppLocalizations.of(context);
  try {
    final result = await action(keys.forIntent(intent));
    keys.done(intent);
    return result;
  } on Object catch (error) {
    if (meetAccessChanged(error)) ref.invalidate(meetAccessProvider);
    if (!context.mounted) return null;
    final tier = goldForDailyLimit ? meetGoldForLimit(ref, error) : null;
    if (tier != null) {
      ref.invalidate(meetEntitlementsProvider);
      unawaited(openMeetPaywall(context, tier: tier));
    } else {
      showMeetMessage(context, localizedError(l10n, error));
    }
    return null;
  }
}

/// Meet was switched off for the account, or the account was suspended,
/// since `meet_get_state` was last read. Reading it again lets the router
/// move at once: to today's meet-ups page, or to the safety centre.
bool meetAccessChanged(Object error) =>
    error is AppError &&
    (error.code == ErrorCodes.featureUnavailable ||
        error.code == ErrorCodes.meetSuspended);

/// The local profile id the server knows the caller by in Meet.
String? meetMyProfileId(WidgetRef ref) =>
    ref.read(meetAccessProvider).value?.profile?.id;

/// Report and block, reachable in two taps wherever another person appears
/// (design §8.4): an overflow button with both.
class MeetPersonMenu extends ConsumerWidget {
  const MeetPersonMenu({
    required this.profileId,
    required this.name,
    this.subjectKind = MeetSubjectKind.profile,
    this.subjectId,
    this.extra = const <PopupMenuEntry<String>>[],
    this.onExtra,
    this.onBlocked,
    this.color,
    super.key,
  });

  final String profileId;
  final String name;

  /// What a report is about: the profile, or one message, status or answer.
  final MeetSubjectKind subjectKind;
  final String? subjectId;
  final List<PopupMenuEntry<String>> extra;
  final ValueChanged<String>? onExtra;

  /// After a block (or a report that also blocked) succeeded.
  final VoidCallback? onBlocked;
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return PopupMenuButton<String>(
      key: ValueKey<String>('meet.menu.$profileId'),
      tooltip: l10n.meetMore,
      icon: Icon(Icons.more_vert_rounded, color: color),
      onSelected: (String value) async {
        switch (value) {
          case 'report':
            final blocked = await showMeetReportSheet(
              context,
              subjectKind: subjectKind,
              subjectId: subjectId ?? profileId,
              profileId: profileId,
              name: name,
            );
            if (blocked) onBlocked?.call();
          case 'block':
            final done = await blockMeetProfile(context, ref, profileId, name);
            if (done) onBlocked?.call();
          default:
            onExtra?.call(value);
        }
      },
      itemBuilder: (_) => <PopupMenuEntry<String>>[
        ...extra,
        PopupMenuItem<String>(
          key: const ValueKey<String>('meet.menu.report'),
          value: 'report',
          child: Text(l10n.meetReport),
        ),
        PopupMenuItem<String>(
          key: const ValueKey<String>('meet.menu.block'),
          value: 'block',
          child: Text(l10n.meetBlock),
        ),
      ],
    );
  }
}

/// Blocks after a confirmation. True when the block went through. Blocking
/// is immediate, symmetric and never shown to the other person.
Future<bool> blockMeetProfile(
  BuildContext context,
  WidgetRef ref,
  String profileId,
  String name,
) async {
  final l10n = AppLocalizations.of(context);
  final yes = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.meetBlockTitle(name)),
      content: Text(l10n.meetBlockBody),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          key: const ValueKey<String>('meet.block.confirm'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.meetBlock),
        ),
      ],
    ),
  );
  if (yes != true || !context.mounted) return false;
  final done = await runMeetIntent<bool>(
    context,
    ref,
    MeetIntents.block(profileId),
    (key) async {
      await ref
          .read(meetSafetyRepositoryProvider)
          .block(profileId, idempotencyKey: key);
      return true;
    },
  );
  if (done != true) return false;
  _afterBlock(ref);
  if (context.mounted) showMeetMessage(context, l10n.meetBlockedDone(name));
  return true;
}

void _afterBlock(WidgetRef ref) {
  ref
    ..invalidate(meetDailySetProvider)
    ..invalidate(meetMatchesProvider)
    ..invalidate(meetConversationsProvider)
    ..invalidate(meetLikesProvider)
    ..invalidate(meetStatusRingProvider)
    ..invalidate(meetBlockedProvider)
    ..invalidate(meetAccessProvider);
}

/// The report sheet. Reasons start with the four that matter most; "Also
/// block" is on by default. True when the person ended up blocked.
Future<bool> showMeetReportSheet(
  BuildContext context, {
  required MeetSubjectKind subjectKind,
  required String? subjectId,
  String? profileId,
  String? name,
}) async {
  final blocked = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => MeetFrame(
      child: _ReportSheet(
        subjectKind: subjectKind,
        subjectId: subjectId,
        profileId: profileId,
        name: name,
      ),
    ),
  );
  return blocked ?? false;
}

class _ReportSheet extends ConsumerStatefulWidget {
  const _ReportSheet({
    required this.subjectKind,
    required this.subjectId,
    required this.profileId,
    required this.name,
  });

  final MeetSubjectKind subjectKind;
  final String? subjectId;
  final String? profileId;
  final String? name;

  @override
  ConsumerState<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends ConsumerState<_ReportSheet> {
  MeetReportReason? _reason;
  bool _block = true;
  bool _busy = false;
  final TextEditingController _details = TextEditingController();

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  bool get _canBlock =>
      widget.profileId != null && widget.subjectKind != MeetSubjectKind.none;

  Future<void> _send() async {
    final reason = _reason;
    if (reason == null) return;
    setState(() => _busy = true);
    final l10n = AppLocalizations.of(context);
    final block = _block && _canBlock;
    final receipt = await runMeetIntent<MeetReportReceipt>(
      context,
      ref,
      MeetIntents.report(widget.subjectKind.wire, widget.subjectId),
      (key) => ref
          .read(meetSafetyRepositoryProvider)
          .report(
            subjectKind: widget.subjectKind,
            subjectId: widget.subjectKind == MeetSubjectKind.none
                ? null
                : widget.subjectId,
            reason: reason,
            details: _details.text.trim().isEmpty ? null : _details.text.trim(),
            block: block,
            idempotencyKey: key,
          ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (receipt == null) return;
    if (block) _afterBlock(ref);
    showMeetMessage(context, l10n.meetReportConfirm);
    Navigator.of(context).pop(block);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final name = widget.name;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(
            SSpacing.gutter,
            0,
            SSpacing.gutter,
            SSpacing.lg,
          ),
          children: <Widget>[
            Text(
              name == null
                  ? l10n.meetChildSafetyConcern
                  : l10n.meetReportTitle(name),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: SSpacing.sm),
            Wrap(
              spacing: SSpacing.sm,
              runSpacing: SSpacing.sm,
              children: <Widget>[
                for (final r in MeetReportReason.values)
                  ChoiceChip(
                    key: ValueKey<String>('meet.report.${r.wire}'),
                    label: Text(MeetLabels.reportReason(l10n, r)),
                    selected: _reason == r,
                    onSelected: (_) => setState(() => _reason = r),
                  ),
              ],
            ),
            const SizedBox(height: SSpacing.md),
            TextField(
              controller: _details,
              maxLength: 2000,
              maxLines: 3,
              minLines: 1,
              decoration: InputDecoration(hintText: l10n.meetReportDetailsHint),
            ),
            if (_canBlock)
              SwitchListTile(
                key: const ValueKey<String>('meet.report.block'),
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.meetReportAlsoBlock),
                value: _block,
                onChanged: (bool v) => setState(() => _block = v),
              ),
            Text(
              l10n.meetReportConfirm,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SSpacing.md),
            SButton(
              key: const ValueKey<String>('meet.report.send'),
              label: l10n.meetReportSend,
              loading: _busy,
              onPressed: _reason == null ? null : _send,
            ),
          ],
        ),
      ),
    );
  }
}

/// "Under 5 km", or the area name when a band is hidden. Never a number of
/// metres, never "online now" (copy rules).
String? meetCardLine(AppLocalizations l10n, DiscoveryCard card) {
  final parts = <String>[
    if (card.distanceBand != null) MeetLabels.band(l10n, card.distanceBand!),
    if (card.intent != null) MeetLabels.intent(l10n, card.intent!),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

String meetTitle(AppLocalizations l10n, String name, int? age) =>
    age == null ? name : l10n.meetNameAge(name, age);

/// The card overflow: view the profile, report, block. Two taps from any
/// card to a report (design §8.4).
Future<void> showMeetPersonActions(
  BuildContext context, {
  required String profileId,
  required String name,
  bool viewProfile = true,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (sheetContext) => MeetFrame(
    child: Consumer(
      builder: (context, ref, _) {
        final l10n = AppLocalizations.of(context);
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (viewProfile)
                ListTile(
                  leading: const Icon(Icons.person_outline_rounded),
                  title: Text(l10n.meetViewProfile),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      GoRouter.of(context).push(
                        AppRoutes.meetProfilePath(profileId),
                        extra: const InAppLaunch(),
                      ),
                    );
                  },
                ),
              ListTile(
                key: const ValueKey<String>('meet.actions.report'),
                leading: const Icon(Icons.flag_outlined),
                title: Text(l10n.meetReport),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(
                    showMeetReportSheet(
                      context,
                      subjectKind: MeetSubjectKind.profile,
                      subjectId: profileId,
                      profileId: profileId,
                      name: name,
                    ),
                  );
                },
              ),
              ListTile(
                key: const ValueKey<String>('meet.actions.block'),
                leading: const Icon(Icons.block_rounded),
                title: Text(l10n.meetBlock),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(blockMeetProfile(context, ref, profileId, name));
                },
              ),
            ],
          ),
        );
      },
    ),
  ),
);

final Random _draftRandom = Random();

/// A fresh id for one draft (a message, a status): the intent's key is held
/// for this id until the send succeeds, so two identical messages in a row
/// are two intents and a retry of one is the same.
String newMeetDraftId() =>
    '${_draftRandom.nextInt(1 << 30).toRadixString(36)}'
    '${_draftRandom.nextInt(1 << 30).toRadixString(36)}';

/// Sets the approximate area from the device, after saying plainly what is
/// kept (about 5 km, never the exact spot). True when it was saved.
/// Says why location is still missing and what fixes it. True: try again.
Future<bool?> _askForLocationAgain(
  BuildContext context,
  LocationAccess access,
  DeviceLocation location,
) {
  final l10n = AppLocalizations.of(context);
  final (message, settingsLabel, openSettings) = switch (access) {
    LocationAccess.blocked => (
      l10n.meetLocationBlocked,
      l10n.meetLocationOpenSettings,
      location.openSettings,
    ),
    LocationAccess.serviceOff => (
      l10n.meetLocationOff,
      l10n.meetLocationTurnOn,
      location.openLocationSettings,
    ),
    _ => (l10n.meetLocationDenied, null, null),
  };
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (d) => AlertDialog(
      key: const ValueKey<String>('meet.area.locationNeeded'),
      title: Text(l10n.meetLocationNeededTitle),
      content: Text(message),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(d).pop(false),
          child: Text(l10n.actionCancel),
        ),
        if (settingsLabel != null && openSettings != null)
          // Stays open: the person comes back from settings to Try again.
          TextButton(
            key: const ValueKey<String>('meet.area.openSettings'),
            onPressed: () => unawaited(openSettings()),
            child: Text(settingsLabel),
          ),
        TextButton(
          key: const ValueKey<String>('meet.area.tryAgain'),
          onPressed: () => Navigator.of(d).pop(true),
          child: Text(l10n.meetLocationTryAgain),
        ),
      ],
    ),
  );
}

Future<bool> updateMeetArea(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context);
  final go = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(l10n.meetAreaTitle),
      content: Text(l10n.meetAreaDisclosure),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(d).pop(false),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          key: const ValueKey<String>('meet.area.continue'),
          onPressed: () => Navigator.of(d).pop(true),
          child: Text(l10n.actionContinue),
        ),
      ],
    ),
  );
  if (go != true || !context.mounted) return false;
  // Continue on the disclosure is the consent `meet_set_area` checks for;
  // without the record the server refuses the area (ERR_CONSENT_REQUIRED).
  final consented = await runMeetIntent<bool>(
    context,
    ref,
    MeetIntents.locationConsent,
    (key) async {
      await ref
          .read(meetProfileRepositoryProvider)
          .giveLocationConsent(idempotencyKey: key);
      return true;
    },
  );
  if (consented == null || !context.mounted) return false;
  final location = ref.read(deviceLocationProvider);
  // Keep asking until location is allowed and switched on, or the person
  // backs out: the area is what Meet's whole pool is built from.
  while (true) {
    final access = await location.ensureAccess();
    if (!context.mounted) return false;
    if (access == LocationAccess.granted) break;
    final again = await _askForLocationAgain(context, access, location);
    if (again != true || !context.mounted) return false;
  }
  final reading = await location.current();
  final point = reading.point;
  if (!context.mounted) return false;
  if (point == null) {
    showMeetMessage(context, l10n.meetAreaUnavailable);
    return false;
  }
  // The server keeps the area only inside the profile's country
  // (ERR_LOCATION_UNAVAILABLE otherwise), so somebody who has travelled is
  // offered the switch first instead of a dead end.
  final profileCountry = ref.read(bootstrapProvider).value?.user?.countryCode;
  String? here;
  try {
    here = await ref
        .read(userRepositoryProvider)
        .countryAtPoint(point.latitude, point.longitude);
  } on Object {
    here = null;
  }
  if (!context.mounted) return false;
  if (here != null &&
      profileCountry != null &&
      here != profileCountry.toUpperCase()) {
    final outcome = await offerCountrySwitch(context, ref, here);
    if (!context.mounted) return false;
    // A refusal has already said why; this would hide it at once.
    if (outcome == CountrySwitch.declined) {
      showMeetMessage(context, l10n.meetAreaOtherCountry);
    }
    if (outcome != CountrySwitch.switched) return false;
  }
  final result = await runMeetIntent<MeetAreaResult>(
    context,
    ref,
    MeetIntents.setArea,
    (key) => ref
        .read(meetProfileRepositoryProvider)
        .setArea(
          lat: point.latitude,
          lng: point.longitude,
          idempotencyKey: key,
        ),
  );
  if (result == null) return false;
  ref
    ..invalidate(meetMyProfileProvider)
    ..invalidate(meetAccessProvider);
  return true;
}
