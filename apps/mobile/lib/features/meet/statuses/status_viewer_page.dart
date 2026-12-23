import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';

/// One person's statuses: progress bars on top, tap the left or right side
/// to step, hold to pause. Your own show who saw them and can be deleted;
/// somebody else's can be reported.
class MeetStatusViewerPage extends ConsumerWidget {
  const MeetStatusViewerPage({required this.profileId, super.key});

  final String profileId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final ring = ref.watch(meetStatusRingProvider);
    return Scaffold(
      backgroundColor: context.meetColors.background,
      body: MeetAsync<List<StatusRingEntry>>(
        value: ring,
        onRetry: () => ref.invalidate(meetStatusRingProvider),
        data: (entries) {
          final entry = entries
              .where((e) => e.profile.profileId == profileId)
              .firstOrNull;
          if (entry == null || entry.statuses.isEmpty) {
            return SafeArea(
              child: Column(
                children: <Widget>[
                  Align(
                    alignment: Alignment.topLeft,
                    child: BackButton(
                      onPressed: () => context.leave(AppRoutes.meetChats),
                    ),
                  ),
                  Expanded(
                    child: SEmptyState(
                      icon: Icons.amp_stories_outlined,
                      title: l10n.meetStatusGone,
                    ),
                  ),
                ],
              ),
            );
          }
          return _Viewer(entry: entry);
        },
      ),
    );
  }
}

class _Viewer extends ConsumerStatefulWidget {
  const _Viewer({required this.entry});

  final StatusRingEntry entry;

  @override
  ConsumerState<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends ConsumerState<_Viewer>
    with SingleTickerProviderStateMixin {
  static const Duration _each = Duration(seconds: 6);
  late final AnimationController _progress = AnimationController(
    vsync: this,
    duration: _each,
  )..addStatusListener(_onStatus);
  int _index = 0;
  final Set<String> _viewed = <String>{};

  List<MeetStatusItem> get _items => widget.entry.statuses;

  @override
  void initState() {
    super.initState();
    _show(0);
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _step(1);
  }

  void _show(int index) {
    _index = index;
    final item = _items[index];
    if (!widget.entry.isMe && _viewed.add(item.id)) {
      unawaited(
        ref
            .read(meetStatusRepositoryProvider)
            .view(item.id)
            .catchError((Object _) {}),
      );
    }
    // Reduced motion: no auto-advance, tap to step.
    if (WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations) {
      _progress.value = 0;
    } else {
      unawaited(_progress.forward(from: 0));
    }
  }

  void _step(int delta) {
    final next = _index + delta;
    if (next < 0) {
      setState(() => _show(0));
      return;
    }
    if (next >= _items.length) {
      ref.invalidate(meetStatusRingProvider);
      context.leave(AppRoutes.meetChats);
      return;
    }
    setState(() => _show(next));
  }

  /// Whether the time was running when the menu opened; with reduced motion
  /// it never is.
  bool _wasRunning = false;

  /// Nothing moves on under the menu, the report or the question before a
  /// block: the next status would be the one reported, and the end of the
  /// last one closes this page with whatever is open over it.
  void _hold() {
    _wasRunning = _progress.isAnimating;
    _progress.stop();
  }

  void _goOn() {
    if (mounted && _wasRunning) unawaited(_progress.forward());
  }

  Future<void> _viewers(MeetStatusItem item) async {
    _progress.stop();
    final l10n = AppLocalizations.of(context);
    final list = await runMeetIntent<List<MeetStatusViewer>>(
      context,
      ref,
      'meet.status.viewers:${item.id}',
      (_) => ref.read(meetStatusRepositoryProvider).viewers(item.id),
    );
    if (!mounted || list == null) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => MeetFrame(
        child: SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: <Widget>[
              ListTile(title: Text(l10n.meetStatusSeenBy(list.length))),
              for (final v in list)
                ListTile(
                  leading: SizedBox.square(
                    dimension: 40,
                    child: SNetworkPhoto(
                      path: v.profile.photo?.thumbPath,
                      borderRadius: SRadius.borderPill,
                    ),
                  ),
                  title: Text(v.profile.firstName),
                ),
            ],
          ),
        ),
      ),
    );
    if (mounted) unawaited(_progress.forward());
  }

  Future<void> _delete(MeetStatusItem item) async {
    _progress.stop();
    final done = await runMeetIntent<bool>(
      context,
      ref,
      MeetIntents.deleteStatus(item.id),
      (key) async {
        await ref
            .read(meetStatusRepositoryProvider)
            .delete(item.id, idempotencyKey: key);
        return true;
      },
    );
    if (!mounted) return;
    if (done == true) {
      ref.invalidate(meetStatusRingProvider);
      context.leave(AppRoutes.meetChats);
    } else {
      unawaited(_progress.forward());
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final item = _items[_index];
    final profile = widget.entry.profile;
    final isMe = widget.entry.isMe;
    final pending =
        item.state == StatusState.pendingReview ||
        item.state == StatusState.processing;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (item.kind == StatusKind.photo)
          SNetworkPhoto(path: item.mediaPath ?? item.thumbPath)
        else
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: m.statusBackground(item.backgroundKey),
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
          ),
        if ((item.body ?? '').isNotEmpty)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(SSpacing.xl),
              child: Text(
                item.body!,
                key: const ValueKey<String>('meet.status.body'),
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: m.onPhoto,
                ),
              ),
            ),
          ),
        Row(
          children: <Widget>[
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => _step(-1),
                onLongPressStart: (_) => _progress.stop(),
                onLongPressEnd: (_) => unawaited(_progress.forward()),
              ),
            ),
            Expanded(
              flex: 2,
              child: GestureDetector(
                key: const ValueKey<String>('meet.status.next'),
                behavior: HitTestBehavior.translucent,
                onTap: () => _step(1),
                onLongPressStart: (_) => _progress.stop(),
                onLongPressEnd: (_) => unawaited(_progress.forward()),
              ),
            ),
          ],
        ),
        SafeArea(
          child: Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.all(SSpacing.sm),
                child: Row(
                  children: <Widget>[
                    for (var i = 0; i < _items.length; i++)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: AnimatedBuilder(
                            animation: _progress,
                            builder: (_, _) => LinearProgressIndicator(
                              minHeight: 3,
                              value: i < _index
                                  ? 1
                                  : i == _index
                                  ? _progress.value
                                  : 0,
                              color: m.onPhoto,
                              backgroundColor: m.chipOnPhoto,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Row(
                children: <Widget>[
                  BackButton(
                    color: m.onPhoto,
                    onPressed: () => context.leave(AppRoutes.meetChats),
                  ),
                  Expanded(
                    child: Text(
                      isMe ? l10n.meetStatusYours : profile.firstName,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: m.onPhoto,
                      ),
                    ),
                  ),
                  if (isMe)
                    IconButton(
                      key: const ValueKey<String>('meet.status.delete'),
                      tooltip: l10n.meetStatusDelete,
                      color: m.onPhoto,
                      icon: const Icon(Icons.delete_outline_rounded),
                      onPressed: () => _delete(item),
                    )
                  else
                    MeetPersonMenu(
                      profileId: profile.profileId,
                      name: profile.firstName,
                      subjectKind: MeetSubjectKind.status,
                      subjectId: item.id,
                      color: m.onPhoto,
                      onOpened: _hold,
                      onClosed: _goOn,
                      onBlocked: () => context.leave(AppRoutes.meetChats),
                    ),
                ],
              ),
              const Spacer(),
              if (isMe)
                Padding(
                  padding: const EdgeInsets.all(SSpacing.lg),
                  child: pending
                      ? SPhotoChip(label: l10n.meetStatusInReview)
                      : TextButton.icon(
                          key: const ValueKey<String>('meet.status.viewers'),
                          onPressed: () => _viewers(item),
                          icon: Icon(
                            Icons.visibility_outlined,
                            color: m.onPhoto,
                          ),
                          label: Text(
                            l10n.meetStatusSeenBy(item.viewCount ?? 0),
                            style: TextStyle(color: m.onPhoto),
                          ),
                        ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
