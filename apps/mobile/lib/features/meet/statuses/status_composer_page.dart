import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/error_l10n.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../common/meet_media.dart';

/// A new status: text on one of eight gradients, or a photo for people who
/// are photo-verified. Seen only by matches (and, if chosen, people who like
/// you), for 24 hours; never public.
class MeetStatusComposerPage extends ConsumerStatefulWidget {
  const MeetStatusComposerPage({super.key});

  @override
  ConsumerState<MeetStatusComposerPage> createState() =>
      _MeetStatusComposerPageState();
}

class _MeetStatusComposerPageState
    extends ConsumerState<MeetStatusComposerPage> {
  final TextEditingController _text = TextEditingController();
  int _background = 1;
  StatusAudience _audience = StatusAudience.matches;
  MeetInboxPhoto? _photo;
  String _draftId = newMeetDraftId();
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    final l10n = AppLocalizations.of(context);
    try {
      final photo = await pickMeetPhoto(context, ref);
      if (photo != null && mounted) setState(() => _photo = photo);
    } on Object catch (e) {
      if (mounted) showMeetMessage(context, localizedError(l10n, e));
    }
  }

  Future<void> _post() async {
    final l10n = AppLocalizations.of(context);
    final body = _text.text.trim();
    final photo = _photo;
    if (photo == null && body.isEmpty) return;
    setState(() => _busy = true);
    final draft = photo == null
        ? MeetStatusDraft.text(
            body: body,
            backgroundKey: 'g$_background',
            audience: _audience,
          )
        : MeetStatusDraft.photo(
            inboxPath: photo.path,
            thumbInboxPath: photo.thumbPath,
            body: body.isEmpty ? null : body,
            audience: _audience,
          );
    final result = await runMeetIntent<MeetStatusPostResult>(
      context,
      ref,
      MeetIntents.postStatus(_draftId),
      (key) => ref
          .read(meetStatusRepositoryProvider)
          .post(draft, idempotencyKey: key),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (result == null) return;
    _draftId = newMeetDraftId();
    ref.invalidate(meetStatusRingProvider);
    showMeetMessage(
      context,
      result.state == StatusState.live
          ? l10n.meetStatusPosted
          : l10n.meetStatusInReview,
    );
    context.leave(AppRoutes.meetChats);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final verified =
        ref.watch(meetAccessProvider).value?.profile?.verified ?? false;
    final colors = m.statusBackground('g$_background');
    return Scaffold(
      backgroundColor: m.background,
      appBar: AppBar(title: Text(l10n.meetStatusNew)),
      body: ListView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        children: <Widget>[
          AspectRatio(
            aspectRatio: 3 / 4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: SRadius.borderLg,
                gradient: LinearGradient(
                  colors: colors,
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (_photo != null)
                    Align(
                      alignment: Alignment.topRight,
                      child: Padding(
                        padding: const EdgeInsets.all(SSpacing.md),
                        child: SPhotoChip(
                          label: l10n.meetStatusPhotoAdded,
                          icon: Icons.photo_outlined,
                        ),
                      ),
                    ),
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(SSpacing.xl),
                      child: TextField(
                        key: const ValueKey<String>('meet.status.text'),
                        controller: _text,
                        maxLength: 200,
                        maxLines: null,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          color: m.onPhoto,
                        ),
                        decoration: InputDecoration(
                          hintText: l10n.meetStatusHint,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          counterStyle: theme.textTheme.bodySmall?.copyWith(
                            color: m.onPhoto,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: SSpacing.md),
          if (_photo == null)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: <Widget>[
                  for (var i = 1; i <= m.statusBackgrounds.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: SSpacing.sm),
                      child: Semantics(
                        button: true,
                        selected: i == _background,
                        label: l10n.meetStatusBackground(i),
                        child: GestureDetector(
                          key: ValueKey<String>('meet.status.bg.$i'),
                          onTap: () => setState(() => _background = i),
                          child: Container(
                            width: 44,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: i == _background
                                  ? Border.all(color: m.onPhoto, width: 3)
                                  : null,
                              gradient: LinearGradient(
                                colors: m.statusBackground('g$i'),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (verified)
            TextButton.icon(
              key: const ValueKey<String>('meet.status.photo'),
              onPressed: _pickPhoto,
              icon: const Icon(Icons.photo_outlined),
              label: Text(l10n.meetStatusAddPhoto),
            ),
          const SizedBox(height: SSpacing.md),
          SegmentedButton<StatusAudience>(
            segments: <ButtonSegment<StatusAudience>>[
              ButtonSegment<StatusAudience>(
                value: StatusAudience.matches,
                label: Text(l10n.meetStatusAudienceMatches),
              ),
              ButtonSegment<StatusAudience>(
                value: StatusAudience.matchesAndAdmirers,
                label: Text(l10n.meetStatusAudienceAdmirers),
              ),
            ],
            selected: <StatusAudience>{_audience},
            onSelectionChanged: (s) => setState(() => _audience = s.first),
          ),
          const SizedBox(height: SSpacing.sm),
          Text(
            l10n.meetStatusDisappear,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SSpacing.lg),
          SButton(
            key: const ValueKey<String>('meet.status.post'),
            label: l10n.meetStatusPost,
            loading: _busy,
            onPressed: _post,
          ),
        ],
      ),
    );
  }
}
