import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/error_l10n.dart';
import '../../../app/meet_providers.dart';
import '../common/meet_common.dart';
import '../common/meet_media.dart';

const int kMeetMaxPhotos = 6;

/// Your photos and where each one stands: processing, in review, approved,
/// or not approved with the reason. Every photo is reviewed by a person
/// before anybody sees it.
class MeetPhotosPage extends ConsumerWidget {
  const MeetPhotosPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final me = ref.watch(meetMyProfileProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.meetPhotos)),
      body: MeetAsync<MeetMyProfile>(
        value: me,
        onRetry: () => ref.invalidate(meetMyProfileProvider),
        data: (p) => ListView(
          padding: const EdgeInsets.all(SSpacing.gutter),
          children: <Widget>[
            Text(l10n.meetPhotosNote),
            const SizedBox(height: SSpacing.lg),
            MeetPhotoGrid(photos: p.photos),
          ],
        ),
      ),
    );
  }
}

/// Six slots, two by three. An empty slot adds a photo through the system
/// picker; a filled one shows its review state and can be removed.
class MeetPhotoGrid extends ConsumerStatefulWidget {
  const MeetPhotoGrid({required this.photos, super.key});

  final List<MeetOwnPhoto> photos;

  @override
  ConsumerState<MeetPhotoGrid> createState() => _MeetPhotoGridState();
}

class _MeetPhotoGridState extends ConsumerState<MeetPhotoGrid> {
  /// Uploaded but not yet filed, by position: a retry reuses the objects.
  final Map<int, MeetInboxPhoto> _uploaded = <int, MeetInboxPhoto>{};
  int? _busy;

  Future<void> _add(int position) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = position);
    try {
      final photo = _uploaded[position] ?? await pickMeetPhoto(context, ref);
      if (photo == null || !mounted) return;
      _uploaded[position] = photo;
      final done = await runMeetIntent<MeetPhotoSubmission>(
        context,
        ref,
        MeetIntents.submitPhoto(position),
        (key) => ref
            .read(meetProfileRepositoryProvider)
            .submitPhoto(
              inboxPath: photo.path,
              thumbInboxPath: photo.thumbPath,
              position: position,
              idempotencyKey: key,
            ),
      );
      if (done != null) {
        _uploaded.remove(position);
        ref
          ..invalidate(meetMyProfileProvider)
          ..invalidate(meetAccessProvider);
      }
    } on Object catch (e) {
      if (mounted) showMeetMessage(context, localizedError(l10n, e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _remove(MeetOwnPhoto photo) async {
    final done = await runMeetIntent<bool>(
      context,
      ref,
      MeetIntents.removePhoto(photo.id),
      (key) async {
        await ref
            .read(meetProfileRepositoryProvider)
            .removePhoto(photo.id, idempotencyKey: key);
        return true;
      },
    );
    if (done == true) {
      ref
        ..invalidate(meetMyProfileProvider)
        ..invalidate(meetAccessProvider);
    }
  }

  String _state(AppLocalizations l10n, MeetOwnPhoto p) => switch (p.status) {
    MeetPhotoStatus.processing => l10n.meetPhotoProcessing,
    MeetPhotoStatus.pendingReview => l10n.meetPhotoInReview,
    MeetPhotoStatus.approved => l10n.meetPhotoApproved,
    MeetPhotoStatus.rejected ||
    MeetPhotoStatus.failed ||
    MeetPhotoStatus.removed => l10n.meetPhotoRejected,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final byPosition = <int, MeetOwnPhoto>{
      for (final p in widget.photos)
        if (p.status != MeetPhotoStatus.removed) p.position: p,
    };
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: SSpacing.sm,
      crossAxisSpacing: SSpacing.sm,
      childAspectRatio: 0.75,
      children: <Widget>[
        for (var i = 0; i < kMeetMaxPhotos; i++)
          _slot(context, l10n, i, byPosition[i]),
      ],
    );
  }

  Widget _slot(
    BuildContext context,
    AppLocalizations l10n,
    int position,
    MeetOwnPhoto? photo,
  ) {
    final m = context.meetColors;
    final failed =
        photo != null &&
        (photo.status == MeetPhotoStatus.rejected ||
            photo.status == MeetPhotoStatus.failed);
    if (photo == null || failed) {
      return Semantics(
        button: true,
        label: l10n.meetAddPhoto,
        child: InkWell(
          key: ValueKey<String>('meet.photo.add.$position'),
          borderRadius: SRadius.borderMd,
          onTap: _busy == null ? () => _add(position) : null,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: m.surface,
              borderRadius: SRadius.borderMd,
            ),
            child: Center(
              child: _busy == position
                  ? const CircularProgressIndicator()
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(Icons.add_a_photo_outlined),
                        if (failed)
                          Padding(
                            padding: const EdgeInsets.all(SSpacing.xs),
                            child: Text(
                              l10n.meetPhotoRejected,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                      ],
                    ),
            ),
          ),
        ),
      );
    }
    return Stack(
      key: ValueKey<String>('meet.photo.${photo.id}'),
      fit: StackFit.expand,
      children: <Widget>[
        SNetworkPhoto(
          path: photo.thumbPath ?? photo.mediaPath,
          borderRadius: SRadius.borderMd,
        ),
        Positioned(
          left: SSpacing.xs,
          bottom: SSpacing.xs,
          right: SSpacing.xs,
          child: SPhotoChip(label: _state(l10n, photo)),
        ),
        Positioned(
          right: 0,
          top: 0,
          child: SPhotoIconButton(
            icon: Icons.close_rounded,
            tooltip: l10n.meetRemove,
            onPressed: () => _remove(photo),
          ),
        ),
      ],
    );
  }
}
