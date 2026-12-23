import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    final theme = !doodle
        ? SAppTheme.dark()
        : ambient.brightness == Brightness.dark
        ? SAppTheme.dark(doodle: true)
        : SAppTheme.light(doodle: true);
    final framed = AnnotatedRegion<SystemUiOverlayStyle>(
      // For its pages without a top bar: a status is dark in a light app.
      value: SAppTheme.statusBar(theme.brightness),
      child: Theme(
        data: theme,
        child: MeetPhotoScope(
          loader: ref.watch(meetPhotoLoaderProvider),
          session: ref.watch(sessionUserIdProvider) ?? '',
          dataSaver: ref.watch(meetDataSaverProvider),
          child: child,
        ),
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

/// The end of a list that goes on. Drawn, it asks for the next page; it
/// shows that one is coming, or why none did and a way to try again. Give it
/// another key with every page, or it asks no second time.
class MeetLoadMore extends StatefulWidget {
  const MeetLoadMore({required this.onLoad, this.error, super.key});

  final VoidCallback onLoad;

  /// Why the last try failed. Nothing more is asked for until a tap.
  final Object? error;

  @override
  State<MeetLoadMore> createState() => _MeetLoadMoreState();
}

class _MeetLoadMoreState extends State<MeetLoadMore> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.error == null) widget.onLoad();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final error = widget.error;
    return Padding(
      padding: const EdgeInsets.all(SSpacing.lg),
      child: Center(
        child: error == null
            ? const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    localizedError(l10n, error),
                    textAlign: TextAlign.center,
                  ),
                  TextButton(
                    onPressed: widget.onLoad,
                    child: Text(l10n.actionRetry),
                  ),
                ],
              ),
      ),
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
/// shown, in the words of [say] or else localised, and returns null.
Future<T?> runMeetIntent<T>(
  BuildContext context,
  WidgetRef ref,
  String intent,
  Future<T> Function(String key) action, {
  bool goldForDailyLimit = false,
  Map<String, String> say = const <String, String>{},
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
      showMeetMessage(context, meetErrorText(l10n, error, say));
    }
    return null;
  }
}

/// The server uses one code for several limits ("too fast", "once every six
/// hours"). [say] has the words for the limit that one action knows it met.
String meetErrorText(
  AppLocalizations l10n,
  Object error,
  Map<String, String> say,
) =>
    (error is AppError ? say[error.code] : null) ?? localizedError(l10n, error);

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
    this.reportDetails,
    this.extra = const <PopupMenuEntry<String>>[],
    this.onExtra,
    this.onBlocked,
    this.onOpened,
    this.onClosed,
    this.photo,
    this.color,
    super.key,
  });

  final String profileId;
  final String name;

  /// The photo on screen, which can then be reported by itself. Asked for as
  /// the menu opens and again when it is chosen.
  final MeetPhotoRef? Function()? photo;

  /// What a report is about: the profile, or one message, status or answer.
  final MeetSubjectKind subjectKind;
  final String? subjectId;

  /// What the details of a report start with: their words on this page, where
  /// the server would not send a copy of them to the team by itself.
  final String? reportDetails;
  final List<PopupMenuEntry<String>> extra;
  final ValueChanged<String>? onExtra;

  /// After a block (or a report that also blocked) succeeded.
  final VoidCallback? onBlocked;

  /// The menu opened, and [onClosed] once it and the sheet or the question
  /// that came after it are gone again without a block. For a page that moves
  /// on by itself, which has to stand still in between.
  final VoidCallback? onOpened;
  final VoidCallback? onClosed;
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return PopupMenuButton<String>(
      key: ValueKey<String>('meet.menu.$profileId'),
      tooltip: l10n.meetMore,
      icon: Icon(Icons.more_vert_rounded, color: color),
      onOpened: onOpened,
      onCanceled: onClosed,
      onSelected: (String value) async {
        var blocked = false;
        switch (value) {
          case 'photo' || 'report':
            final shown = value == 'photo' ? photo?.call() : null;
            blocked = await showMeetReportSheet(
              context,
              subjectKind: shown == null ? subjectKind : MeetSubjectKind.photo,
              subjectId: shown?.photoId ?? subjectId ?? profileId,
              profileId: profileId,
              name: name,
              details: reportDetails,
            );
          case 'block':
            blocked = await blockMeetProfile(context, profileId, name);
          default:
            onExtra?.call(value);
        }
        (blocked ? onBlocked : onClosed)?.call();
      },
      itemBuilder: (_) => <PopupMenuEntry<String>>[
        ...extra,
        if (photo?.call() != null)
          PopupMenuItem<String>(
            key: const ValueKey<String>('meet.menu.reportPhoto'),
            value: 'photo',
            child: Text(l10n.meetReportPhoto),
          ),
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

/// Report a meet-up or block its host, for anybody but the host: one button
/// with both, as [MeetPersonMenu] is for a person. A meet-up carries no id for
/// its host, so a block goes with a report and the server finds who it is.
class MeetupMenu extends StatelessWidget {
  const MeetupMenu({
    required this.meetup,
    this.onBlocked,
    this.color,
    super.key,
  });

  final Meetup meetup;

  /// After the host was blocked: the meet-up has left the lists.
  final VoidCallback? onBlocked;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopupMenuButton<bool>(
      key: ValueKey<String>('meet.menu.${meetup.id}'),
      tooltip: l10n.meetMore,
      icon: Icon(Icons.more_vert_rounded, color: color),
      onSelected: (bool toBlock) async {
        final blocked = await showMeetupReportSheet(
          context,
          meetup,
          toBlock: toBlock,
        );
        if (blocked) onBlocked?.call();
      },
      itemBuilder: (_) => <PopupMenuEntry<bool>>[
        PopupMenuItem<bool>(
          key: const ValueKey<String>('meet.menu.report'),
          value: false,
          child: Text(l10n.meetupReport),
        ),
        PopupMenuItem<bool>(
          key: const ValueKey<String>('meet.menu.block'),
          value: true,
          child: Text(l10n.meetupBlockHost),
        ),
      ],
    );
  }
}

/// Blocks after a confirmation. True when the block went through. Blocking
/// is immediate, symmetric and never shown to the other person.
Future<bool> blockMeetProfile(
  BuildContext context,
  String profileId,
  String name,
) async {
  final l10n = AppLocalizations.of(context);
  // Held from before the question: the sheet it was asked from is gone by the
  // time of the answer, and a block that was confirmed must happen.
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  void say(String message) => messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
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
  if (yes != true) return false;
  final keys = container.read(idempotencyKeysProvider);
  final intent = MeetIntents.block(profileId);
  try {
    await container
        .read(meetSafetyRepositoryProvider)
        .block(profileId, idempotencyKey: keys.forIntent(intent));
    keys.done(intent);
  } on Object catch (error) {
    if (meetAccessChanged(error)) container.invalidate(meetAccessProvider);
    say(localizedError(l10n, error));
    return false;
  }
  _afterBlock(container);
  say(l10n.meetBlockedDone(name));
  return true;
}

/// Somebody blocked leaves every list, those of meet-ups too.
void _afterBlock(ProviderContainer container) {
  container
    ..invalidate(meetDailySetProvider)
    ..invalidate(meetMatchesProvider)
    ..invalidate(meetConversationsProvider)
    ..invalidate(meetLikesProvider)
    ..invalidate(meetLikesReceivedProvider)
    ..invalidate(meetVisitorsProvider)
    ..invalidate(meetReachInboxProvider)
    ..invalidate(meetReachSentProvider)
    ..invalidate(meetNearbyProvider)
    ..invalidate(meetFeaturedProvider)
    ..invalidate(meetStackProvider)
    ..invalidate(meetStatusRingProvider)
    // Explore keeps lists of its own, and leaves out whoever is in here.
    ..invalidate(meetBlockedProvider)
    ..invalidate(meetAccessProvider)
    ..invalidate(myMeetupsProvider)
    ..invalidate(nearbyMeetupsProvider);
}

/// The report sheet. Reasons start with the four that matter most; "Also
/// block" is on by default. True when the person ended up blocked.
Future<bool> showMeetReportSheet(
  BuildContext context, {
  required MeetSubjectKind subjectKind,
  required String? subjectId,
  String? profileId,
  String? name,
  String? details,
}) async {
  final l10n = AppLocalizations.of(context);
  final aboutNobody = subjectKind == MeetSubjectKind.none;
  final aboutPhoto = subjectKind == MeetSubjectKind.photo;
  final blocked = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => MeetFrame(
      child: _ReportSheet(
        title: aboutNobody
            ? l10n.meetChildSafetyConcern
            : aboutPhoto
            ? l10n.meetReportPhoto
            : name == null
            ? l10n.meetReport
            : l10n.meetReportTitle(name),
        about: aboutPhoto ? name : null,
        note: l10n.meetReportConfirm,
        details: details,
        // A concern about nobody in particular is a child-safety one: the
        // server takes no other reason for it.
        onlyReason: aboutNobody ? MeetReportReason.childSafety : null,
        blockLabel: profileId == null || aboutNobody
            ? null
            : l10n.meetReportAlsoBlock,
        intent: (reason, details, block) => MeetIntents.report(
          subjectKind.wire,
          subjectId,
          reason: reason.wire,
          details: details,
          block: block,
        ),
        send: (ref, reason, details, block, key) => ref
            .read(meetSafetyRepositoryProvider)
            .report(
              subjectKind: subjectKind,
              subjectId: aboutNobody ? null : subjectId,
              reason: reason,
              details: details,
              block: block,
              idempotencyKey: key,
            ),
      ),
    ),
  );
  return blocked ?? false;
}

/// The same sheet for a meet-up. True when its host ended up blocked.
/// [toBlock] is for somebody who asked to block the host: the block is not a
/// choice there, and the reason goes to the team with it.
///
/// Not in a [MeetFrame]: people without the full Meet open it too, and the
/// sheet takes the theme of the page it opens from.
Future<bool> showMeetupReportSheet(
  BuildContext context,
  Meetup meetup, {
  bool toBlock = false,
}) async {
  final l10n = AppLocalizations.of(context);
  final blocked = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ReportSheet(
      title: toBlock ? l10n.meetupBlockHost : l10n.meetupReport,
      about: meetup.title,
      why: toBlock ? l10n.meetupBlockWhy : null,
      note: l10n.meetupReportNote,
      reasonLabel: (reason) => reason == MeetReportReason.fakeOrImpersonation
          ? l10n.meetupReportFake
          : MeetLabels.reportReason(l10n, reason),
      blockLabel: toBlock ? null : l10n.meetupReportAlsoBlock,
      blockNote: l10n.meetupBlockNote,
      alwaysBlock: toBlock,
      sendLabel: toBlock ? l10n.meetupBlockSend : null,
      sentAndBlocked: l10n.meetupReportSentBlocked,
      intent: (reason, details, block) => MeetIntents.report(
        'meetup',
        meetup.id,
        reason: reason.wire,
        details: details,
        block: block,
      ),
      send: (ref, reason, details, block, key) => ref
          .read(meetupRepositoryProvider)
          .reportMeetup(
            meetup.id,
            reason: reason,
            details: details,
            block: block,
            idempotencyKey: key,
          ),
    ),
  );
  return blocked ?? false;
}

class _ReportSheet extends ConsumerStatefulWidget {
  const _ReportSheet({
    required this.title,
    required this.note,
    required this.intent,
    required this.send,
    this.about,
    this.why,
    this.details,
    this.onlyReason,
    this.reasonLabel,
    this.blockLabel,
    this.blockNote,
    this.alwaysBlock = false,
    this.sendLabel,
    this.sentAndBlocked,
  });

  final String title;

  /// Under the title: what is being reported, and why the sheet asks.
  final String? about;
  final String? why;

  /// What the box for details starts with.
  final String? details;

  /// What happens with a report, beside the button that sends it.
  final String note;

  /// The one reason there can be: the choice is not shown.
  final MeetReportReason? onlyReason;
  final String Function(MeetReportReason reason)? reasonLabel;

  /// The "Also block" switch, on to begin with, and what to know about the
  /// block. Null: no switch.
  final String? blockLabel;
  final String? blockNote;
  final bool alwaysBlock;
  final String? sendLabel;

  /// Said instead of [AppLocalizations.meetReportSent] once somebody was
  /// blocked with it.
  final String? sentAndBlocked;

  final String Function(MeetReportReason reason, String? details, bool block)
  intent;
  final Future<MeetReportReceipt> Function(
    WidgetRef ref,
    MeetReportReason reason,
    String? details,
    bool block,
    String key,
  )
  send;

  @override
  ConsumerState<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends ConsumerState<_ReportSheet> {
  late MeetReportReason? _reason = widget.onlyReason;
  bool _block = true;
  bool _busy = false;
  String? _error;
  late final TextEditingController _details = TextEditingController(
    text: widget.details,
  );

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final reason = _reason;
    if (reason == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final l10n = AppLocalizations.of(context);
    final text = _details.text.trim();
    final details = text.isEmpty ? null : text;
    final block = widget.alwaysBlock || (widget.blockLabel != null && _block);
    final intent = widget.intent(reason, details, block);
    final keys = ref.read(idempotencyKeysProvider);
    // Held from before the wait. The sheet can be swiped away while a report
    // is on its way, and what became of it must still be said and shown.
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    void say(String message) => messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
    try {
      final receipt = await widget.send(
        ref,
        reason,
        details,
        block,
        keys.forIntent(intent),
      );
      keys.done(intent);
      if (receipt.blocked) _afterBlock(container);
      say(
        (receipt.blocked ? widget.sentAndBlocked : null) ?? l10n.meetReportSent,
      );
      if (mounted) {
        Navigator.of(context).pop(receipt.blocked);
      } else if (receipt.blocked) {
        // Nobody told the page under the sheet to close: it finds out itself.
        container.invalidate(meetupProvider);
      }
    } on Object catch (error) {
      if (meetAccessChanged(error)) container.invalidate(meetAccessProvider);
      final message = _errorText(l10n, error);
      // Inside the sheet while it is open: a snack bar is drawn behind it.
      if (mounted) {
        setState(() => _error = message);
      } else {
        say(message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Both limits on reports are for the day, so "in a moment" would be wrong.
  static String _errorText(AppLocalizations l10n, Object error) =>
      error is AppError &&
          (error.code == ErrorCodes.rateLimited ||
              error.code == ErrorCodes.meetRateLimited)
      ? l10n.meetReportLimit
      : localizedError(l10n, error);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final (about, why, error) = (widget.about, widget.why, _error);
    final (blockLabel, blockNote) = (widget.blockLabel, widget.blockNote);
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
            Text(widget.title, style: theme.textTheme.titleLarge),
            if (about != null) ...<Widget>[
              const SizedBox(height: SSpacing.xs),
              Text(about, style: theme.textTheme.titleSmall),
            ],
            if (why != null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(why, style: theme.textTheme.bodyMedium),
            ],
            if (widget.onlyReason == null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Wrap(
                spacing: SSpacing.sm,
                runSpacing: SSpacing.sm,
                children: <Widget>[
                  for (final r in MeetReportReason.values)
                    ChoiceChip(
                      key: ValueKey<String>('meet.report.${r.wire}'),
                      label: Text(
                        widget.reasonLabel?.call(r) ??
                            MeetLabels.reportReason(l10n, r),
                      ),
                      selected: _reason == r,
                      onSelected: (_) => setState(() => _reason = r),
                    ),
                ],
              ),
            ],
            const SizedBox(height: SSpacing.md),
            TextField(
              controller: _details,
              maxLength: 2000,
              maxLines: 3,
              minLines: 1,
              decoration: InputDecoration(hintText: l10n.meetReportDetailsHint),
            ),
            if (blockLabel != null)
              SwitchListTile(
                key: const ValueKey<String>('meet.report.block'),
                contentPadding: EdgeInsets.zero,
                title: Text(blockLabel),
                subtitle: blockNote == null ? null : Text(blockNote),
                value: _block,
                onChanged: (bool v) => setState(() => _block = v),
              ),
            Text(
              widget.note,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (error != null) ...<Widget>[
              const SizedBox(height: SSpacing.md),
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  key: const ValueKey<String>('meet.report.error'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ],
            const SizedBox(height: SSpacing.md),
            SButton(
              key: const ValueKey<String>('meet.report.send'),
              label: widget.sendLabel ?? l10n.meetReportSend,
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
    child: Builder(
      builder: (context) {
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
                  unawaited(blockMeetProfile(context, profileId, name));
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

/// Sets the approximate area from the device, after saying plainly what is
/// kept (about 5 km, never the exact spot). True when it was saved.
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
    say: <String, String>{ErrorCodes.meetRateLimited: l10n.meetAreaOften},
  );
  if (result == null) return false;
  ref
    ..invalidate(meetMyProfileProvider)
    ..invalidate(meetAccessProvider);
  return true;
}
