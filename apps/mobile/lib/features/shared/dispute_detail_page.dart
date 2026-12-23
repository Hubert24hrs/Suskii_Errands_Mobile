import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/media_capture.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import 'dispute_widgets.dart';

/// The largest photo the `dispute-evidence` bucket accepts.
const int disputePhotoMaxBytes = 10 * 1024 * 1024;

/// One dispute, for whichever side of the job is reading it (`/disputes/:id`,
/// which every dispute notification links to). What it shows comes from
/// `get_my_dispute`: which side this person is on, their own evidence and a
/// count of the other side's, the officer's questions to them, whether they
/// may still add anything, and the decision in their own terms.
class DisputeDetailPage extends ConsumerStatefulWidget {
  const DisputeDetailPage({super.key, required this.disputeId});

  final String disputeId;

  @override
  ConsumerState<DisputeDetailPage> createState() => _DisputeDetailPageState();
}

class _DisputeDetailPageState extends ConsumerState<DisputeDetailPage> {
  final TextEditingController _note = TextEditingController();

  /// A photo that was picked but not yet filed, and the name it was given.
  /// Both are kept across retries, so a retry sends the same bytes under the
  /// same name and is filed once; a different photo gets a new name.
  CapturedMedia? _pendingPhoto;
  String? _photoUuid;
  bool _uploading = false;

  String? _noteKey;
  bool _sendingNote = false;

  String? _withdrawKey;
  bool _withdrawing = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  /// Re-reads this dispute and the lists that show it. It runs from `finally`
  /// blocks that may end after the page has closed, so it goes through the
  /// container, which outlives the page, and never through `ref`.
  void _refresh(ProviderContainer container, Dispute dispute) {
    container
      ..invalidate(disputeDetailProvider(dispute.id))
      ..invalidate(myDisputesProvider)
      ..invalidate(disputeForJobProvider(dispute.jobId));
  }

  Future<void> _pickPhoto(Dispute dispute) async {
    final l10n = AppLocalizations.of(context);
    final media = await captureImage(context);
    if (media == null || !mounted) return;
    if (media.bytes.length > disputePhotoMaxBytes) {
      showSToast(context, l10n.disputePhotoTooLarge, isError: true);
      return;
    }
    setState(() {
      _pendingPhoto = media;
      _photoUuid = newIdempotencyKey();
    });
    await _uploadPending(dispute);
  }

  Future<void> _uploadPending(Dispute dispute) async {
    final media = _pendingPhoto;
    final uuid = _photoUuid;
    if (media == null || uuid == null || _uploading) return;
    final l10n = AppLocalizations.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _uploading = true);
    try {
      await ref
          .read(disputeRepositoryProvider)
          .submitEvidencePhoto(
            disputeId: dispute.id,
            clientUuid: uuid,
            bytes: media.bytes,
            contentType: media.contentType,
          );
      if (!mounted) return;
      setState(() {
        _pendingPhoto = null;
        _photoUuid = null;
      });
      showSToast(context, l10n.disputePhotoAdded);
    } on Object catch (error) {
      if (!mounted) return;
      // Retrying cannot help once the window has closed or the side is full;
      // anything else (a dropped connection) is worth another go.
      if (error is AppError &&
          (error.code == ErrorCodes.evidenceWindowClosed ||
              error.code == ErrorCodes.evidenceLimitReached)) {
        setState(() {
          _pendingPhoto = null;
          _photoUuid = null;
        });
      }
      // A refusal the server could not explain, or anything without a code
      // the app knows, reads as a failed upload and never as a permission.
      final named =
          error is AppError &&
          error.code != ErrorCodes.unknown &&
          error.code != ErrorCodes.permissionDenied;
      showSToast(
        context,
        named ? localizedError(l10n, error) : l10n.disputePhotoUploadFailed,
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _uploading = false);
      // The answer says whether the photo can still be filed; see build.
      _refresh(container, dispute);
    }
  }

  Future<void> _sendNote(Dispute dispute) async {
    final text = _note.text.trim();
    if (text.isEmpty || _sendingNote) return;
    final l10n = AppLocalizations.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _sendingNote = true);
    _noteKey ??= newIdempotencyKey();
    try {
      await ref
          .read(disputeRepositoryProvider)
          .submitEvidenceNote(
            disputeId: dispute.id,
            note: text,
            idempotencyKey: _noteKey!,
          );
      if (!mounted) return;
      _noteKey = null;
      _note.clear();
      showSToast(context, l10n.disputeNoteSent);
    } on Object catch (error) {
      if (!mounted) return;
      showSToast(context, localizedError(l10n, error), isError: true);
    } finally {
      if (mounted) setState(() => _sendingNote = false);
      _refresh(container, dispute);
    }
  }

  Future<void> _withdraw(Dispute dispute) async {
    final l10n = AppLocalizations.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    final confirmed = await showSConfirmDialog(
      context: context,
      title: l10n.disputeWithdrawConfirmTitle,
      message: l10n.disputeWithdrawConfirmBody,
      confirmLabel: l10n.disputeWithdrawConfirm,
      cancelLabel: l10n.disputeWithdrawKeep,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _withdrawing = true);
    _withdrawKey ??= newIdempotencyKey();
    try {
      await ref
          .read(disputeRepositoryProvider)
          .withdrawDispute(
            disputeId: dispute.id,
            idempotencyKey: _withdrawKey!,
          );
      if (!mounted) return;
      showSToast(context, l10n.disputeWithdrawnToast);
    } on Object catch (error) {
      if (!mounted) return;
      showSToast(context, localizedError(l10n, error), isError: true);
    } finally {
      if (mounted) setState(() => _withdrawing = false);
      _refresh(container, dispute);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // A photo waiting for a retry is dropped as soon as the server says
    // nothing more can be filed, whatever asked it again: a retry would only
    // be refused.
    ref.listen<AsyncValue<Dispute>>(disputeDetailProvider(widget.disputeId), (
      _,
      next,
    ) {
      // A reload carries the old answer until the new one lands.
      final d = next.value;
      if (next.isLoading || next.hasError || d == null) return;
      if (_pendingPhoto == null || _uploading) return;
      if (d.canSubmitEvidence && d.photoSlotsLeft > 0) return;
      setState(() {
        _pendingPhoto = null;
        _photoUuid = null;
      });
      showSToast(
        context,
        d.canSubmitEvidence
            ? l10n.errEvidenceLimitReached
            : l10n.errEvidenceWindowClosed,
        isError: true,
      );
    });
    final dispute = ref.watch(disputeDetailProvider(widget.disputeId));
    final jobId = dispute.value?.jobId;
    if (jobId != null) {
      // The job's dispute stream sees what changes on the server (a decision,
      // an officer's question); each change it reports re-reads this page.
      ref.listen<AsyncValue<Dispute?>>(disputeForJobProvider(jobId), (
        previous,
        next,
      ) {
        if (previous == null || previous.isLoading || next.isLoading) return;
        if (!next.hasValue) return;
        ref.invalidate(disputeDetailProvider(widget.disputeId));
      });
    }
    return Scaffold(
      appBar: AppBar(title: Text(l10n.disputeDetailTitle)),
      body: dispute.when(
        skipLoadingOnRefresh: true,
        skipLoadingOnReload: true,
        loading: () => ListView(
          padding: const EdgeInsets.all(SSpacing.lg),
          children: const <Widget>[SSkeletonListTile(), SSkeletonListTile()],
        ),
        error: (Object error, _) => ListView(
          padding: const EdgeInsets.all(SSpacing.lg),
          children: <Widget>[
            SErrorState(
              title: l10n.stateErrorGeneric,
              message: localizedError(l10n, error),
              retryLabel: l10n.actionRetry,
              onRetry: () =>
                  ref.invalidate(disputeDetailProvider(widget.disputeId)),
            ),
          ],
        ),
        data: (Dispute d) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(disputeDetailProvider(widget.disputeId));
            await ref.read(disputeDetailProvider(widget.disputeId).future);
          },
          child: ListView(
            padding: const EdgeInsets.all(SSpacing.lg),
            children: <Widget>[
              _header(l10n, d),
              if (d.outcome != null) ...<Widget>[
                const SizedBox(height: SSpacing.md),
                DisputeOutcomeCard(dispute: d),
              ],
              if (d.infoRequests.isNotEmpty) ...<Widget>[
                const SizedBox(height: SSpacing.md),
                _infoRequests(l10n, d),
              ],
              const SizedBox(height: SSpacing.md),
              _evidence(l10n, d),
              if (d.canWithdraw) ...<Widget>[
                const SizedBox(height: SSpacing.lg),
                SButton(
                  key: const Key('dispute-withdraw'),
                  label: l10n.disputeWithdrawCta,
                  variant: SButtonVariant.ghost,
                  icon: Icons.undo_outlined,
                  loading: _withdrawing,
                  onPressed: _withdrawing ? null : () => _withdraw(d),
                ),
              ],
              const SizedBox(height: SSpacing.xl),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(AppLocalizations l10n, Dispute d) {
    final theme = Theme.of(context);
    final dates = MaterialLocalizations.of(context);
    final mode = ref.watch(modeControllerProvider);
    // The job page lives in the mode that matches this side; from the other
    // mode the link would only bounce off the mode guard.
    final jobPath = switch (d.myRole) {
      DisputeRole.customer when mode == UserMode.customer =>
        AppRoutes.customerRequestDetailPath(d.jobId),
      DisputeRole.provider when mode == UserMode.provider =>
        AppRoutes.providerJobExecutionPath(d.jobId),
      _ => null,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    disputeReasonLabel(l10n, d.reasonKey),
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                const SizedBox(width: SSpacing.sm),
                Chip(label: Text(disputeStatusLabel(l10n, d.status))),
              ],
            ),
            Text(
              '${l10n.disputeOpenedOn(dates.formatMediumDate(d.createdAt.toLocal()))}'
              ' · '
              '${disputeOpenedByLabel(l10n, d)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (disputeIsActive(d) && d.slaDeadline != null) ...<Widget>[
              const SizedBox(height: SSpacing.xs),
              Text(
                l10n.disputeSlaLabel(localDateTime(context, d.slaDeadline!)),
                style: theme.textTheme.bodyMedium,
              ),
            ],
            if (d.details != null && d.details!.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: SSpacing.md),
              Text(l10n.disputeDetailsLabel, style: theme.textTheme.labelLarge),
              const SizedBox(height: SSpacing.xs),
              Text(d.details!, style: theme.textTheme.bodyMedium),
            ],
            if (jobPath != null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: () => context.push(jobPath),
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: Text(l10n.disputeOpenJob),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoRequests(AppLocalizations l10n, Dispute d) {
    final theme = Theme.of(context);
    return Card(
      key: const Key('dispute-info-requests'),
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.disputeInfoRequestsTitle,
              style: theme.textTheme.titleSmall,
            ),
            for (final DisputeInfoRequest request
                in d.infoRequests) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(request.message, style: theme.textTheme.bodyMedium),
              if (request.dueAt != null)
                Text(
                  l10n.disputeInfoRequestDue(
                    localDateTime(context, request.dueAt!),
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _evidence(AppLocalizations l10n, Dispute d) {
    final theme = Theme.of(context);
    final dates = MaterialLocalizations.of(context);
    final photos = d.myEvidence
        .where((DisputeEvidence e) => e.storagePath != null)
        .toList(growable: false);
    final notes = d.myEvidence
        .where((DisputeEvidence e) => e.storagePath == null && e.note != null)
        .toList(growable: false);
    final pending = _pendingPhoto;
    return Card(
      key: const Key('dispute-evidence'),
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(l10n.disputeYourEvidence, style: theme.textTheme.titleSmall),
            const SizedBox(height: SSpacing.xs),
            Text(
              l10n.disputeEvidenceHelp,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SSpacing.md),
            if (d.evidencePurgedAt != null)
              Padding(
                padding: const EdgeInsets.only(bottom: SSpacing.sm),
                child: Text(
                  l10n.disputeEvidencePurged(
                    dates.formatMediumDate(d.evidencePurgedAt!.toLocal()),
                  ),
                  key: const Key('dispute-evidence-purged'),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            if (d.myEvidence.isEmpty &&
                pending == null &&
                d.evidencePurgedAt == null)
              Text(
                l10n.disputeNoEvidenceYet,
                style: theme.textTheme.bodyMedium,
              ),
            if (photos.isNotEmpty || pending != null)
              Wrap(
                spacing: SSpacing.sm,
                runSpacing: SSpacing.sm,
                children: <Widget>[
                  for (var i = 0; i < photos.length; i++)
                    _EvidenceThumb(
                      path: photos[i].storagePath!,
                      label: l10n.disputeEvidencePhotoLabel(i + 1),
                    ),
                  if (pending != null)
                    _PendingThumb(
                      bytes: Uint8List.fromList(pending.bytes),
                      uploading: _uploading,
                      label: l10n.disputeEvidencePhotoLabel(photos.length + 1),
                      onRetry: () => _uploadPending(d),
                      onDiscard: () => setState(() {
                        _pendingPhoto = null;
                        _photoUuid = null;
                      }),
                      retryLabel: l10n.actionRetry,
                    ),
                ],
              ),
            for (final DisputeEvidence note in notes) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.disputeEvidenceNoteLabel,
                style: theme.textTheme.labelLarge,
              ),
              Text(note.note!, style: theme.textTheme.bodyMedium),
            ],
            const SizedBox(height: SSpacing.md),
            Text(
              l10n.disputeOtherSideCount(d.otherSideEvidenceCount),
              key: const Key('dispute-other-side'),
              style: theme.textTheme.bodyMedium,
            ),
            if (d.canSubmitEvidence) ...<Widget>[
              if (d.evidenceDueAt != null) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                Text(
                  l10n.disputeEvidenceDue(
                    localDateTime(context, d.evidenceDueAt!),
                  ),
                  style: theme.textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: SSpacing.md),
              if (d.photoSlotsLeft > 0) ...<Widget>[
                SButton(
                  key: const Key('dispute-add-photos'),
                  label: l10n.disputeAddPhotos,
                  icon: Icons.add_a_photo_outlined,
                  variant: SButtonVariant.secondary,
                  loading: _uploading,
                  // A photo that failed is retried or discarded first.
                  onPressed: _uploading || pending != null
                      ? null
                      : () => _pickPhoto(d),
                ),
                const SizedBox(height: SSpacing.xs),
                Text(
                  l10n.disputePhotosLeft(d.photoSlotsLeft),
                  style: theme.textTheme.bodySmall,
                ),
              ] else
                Text(
                  l10n.disputeNoPhotosLeft,
                  style: theme.textTheme.bodySmall,
                ),
              const SizedBox(height: SSpacing.md),
              TextField(
                key: const Key('dispute-note'),
                controller: _note,
                // An edited note is a different note: a retry after a lost
                // answer must not replay the first one under its key.
                onChanged: (_) => _noteKey = null,
                minLines: 2,
                maxLines: 5,
                maxLength: 2000,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  labelText: l10n.disputeNoteHint,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: SSpacing.xs),
              SButton(
                key: const Key('dispute-note-send'),
                label: l10n.disputeNoteSend,
                icon: Icons.send_outlined,
                variant: SButtonVariant.ghost,
                loading: _sendingNote,
                onPressed: _sendingNote ? null : () => _sendNote(d),
              ),
            ] else if (disputeIsActive(d)) ...<Widget>[
              const SizedBox(height: SSpacing.md),
              Container(
                key: const Key('dispute-window-closed'),
                width: double.infinity,
                padding: const EdgeInsets.all(SSpacing.md),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(SRadius.md),
                ),
                child: Text(
                  l10n.disputeWindowClosed,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A photo this person filed. Tapping opens it larger.
class _EvidenceThumb extends ConsumerWidget {
  const _EvidenceThumb({required this.path, required this.label});

  final String path;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final bytes = ref.watch(disputeEvidencePhotoProvider(path)).value;
    final picture = bytes == null
        ? Icon(Icons.image_outlined, color: theme.colorScheme.onSurfaceVariant)
        : Image.memory(bytes, fit: BoxFit.cover, width: 88, height: 88);
    final open = bytes == null
        ? null
        : () => showDialog<void>(
            context: context,
            builder: (dialogContext) => Dialog(
              clipBehavior: Clip.antiAlias,
              child: InteractiveViewer(child: Image.memory(bytes)),
            ),
          );
    return Semantics(
      button: open != null,
      label: label,
      onTap: open,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(SRadius.md),
        onTap: open,
        child: Container(
          width: 88,
          height: 88,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(SRadius.md),
          ),
          alignment: Alignment.center,
          child: picture,
        ),
      ),
    );
  }
}

/// A photo picked but not yet filed: uploading, or waiting for a retry.
class _PendingThumb extends StatelessWidget {
  const _PendingThumb({
    required this.bytes,
    required this.uploading,
    required this.label,
    required this.onRetry,
    required this.onDiscard,
    required this.retryLabel,
  });

  final Uint8List bytes;
  final bool uploading;
  final String label;
  final VoidCallback onRetry;
  final VoidCallback onDiscard;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Wide enough for the two 48-point buttons under the picture.
    return SizedBox(
      width: 96,
      child: Column(
        children: <Widget>[
          Semantics(
            label: label,
            image: true,
            excludeSemantics: true,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(SRadius.md),
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  Image.memory(
                    bytes,
                    width: 88,
                    height: 88,
                    fit: BoxFit.cover,
                    opacity: const AlwaysStoppedAnimation<double>(0.5),
                  ),
                  if (uploading)
                    const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
            ),
          ),
          if (!uploading)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                IconButton(
                  tooltip: retryLabel,
                  icon: Icon(Icons.refresh, color: theme.colorScheme.primary),
                  onPressed: onRetry,
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context)
                      .deleteButtonTooltip,
                  icon: const Icon(Icons.close),
                  onPressed: onDiscard,
                ),
              ],
            ),
        ],
      ),
    );
  }
}
