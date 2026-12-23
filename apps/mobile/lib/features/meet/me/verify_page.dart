import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/error_l10n.dart';
import '../../../app/media_capture.dart';
import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/providers.dart';
import '../common/meet_common.dart';

/// Photo verification (design §6.3 item 13): biometric consent, a pose to
/// copy, a selfie through the system camera, and a person compares it with
/// your photos. The selfie is deleted 30 days after the review.
class MeetVerifyPage extends ConsumerStatefulWidget {
  const MeetVerifyPage({super.key});

  @override
  ConsumerState<MeetVerifyPage> createState() => _MeetVerifyPageState();
}

class _MeetVerifyPageState extends ConsumerState<MeetVerifyPage> {
  bool _consent = false;
  bool _busy = false;
  VerificationPose? _pose;
  bool _submitted = false;

  /// Uploaded for this attempt; a retry of the submit reuses it.
  String? _selfiePath;

  Future<void> _start() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    final consented = await runMeetIntent<bool>(
      context,
      ref,
      'meet.verify.consent',
      (key) async {
        await ref
            .read(verificationRepositoryProvider)
            .giveBiometricConsent(idempotencyKey: key);
        return true;
      },
    );
    if (!mounted || consented != true) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    final pose = await runMeetIntent<VerificationPose>(
      context,
      ref,
      MeetIntents.verificationPose,
      (key) => ref
          .read(meetSafetyRepositoryProvider)
          .verificationPose(idempotencyKey: key),
      say: <String, String>{ErrorCodes.meetRateLimited: l10n.meetVerifyOften},
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _pose = pose;
      _submitted = pose?.status == VerificationPoseStatus.submitted;
    });
  }

  Future<void> _selfie() async {
    final pose = _pose;
    if (pose == null) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      var path = _selfiePath;
      if (path == null) {
        final picked = await captureImage(
          context,
          maxDimension: 1080,
          cameraOnly: true,
        );
        if (picked == null || !mounted) return;
        path = await ref
            .read(mediaUploadRepositoryProvider)
            .upload(
              bucket: UploadBucket.meetVerify,
              bytes: picked.bytes,
              contentType: 'image/jpeg',
              objectName: pose.verificationId,
            );
        _selfiePath = path;
      }
      if (!mounted) return;
      final selfie = path;
      final status = await runMeetIntent<VerificationPoseStatus>(
        context,
        ref,
        MeetIntents.submitVerification(pose.verificationId),
        (key) => ref
            .read(meetSafetyRepositoryProvider)
            .submitVerification(
              verificationId: pose.verificationId,
              selfiePath: selfie,
              idempotencyKey: key,
            ),
      );
      if (status != null && mounted) {
        setState(() => _submitted = true);
        // The last answer was about the selfie before this one.
        final refused = ref.read(meetVerificationRefusedProvider);
        if (refused != null) {
          await ref.read(meetNoticesPutAwayProvider.notifier).add(refused.id);
        }
      }
    } on Object catch (e) {
      if (mounted) showMeetMessage(context, localizedError(l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final pose = _pose;
    final refused = ref.watch(meetVerificationRefusedProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.meetVerifyTitle)),
      body: ListView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        children: <Widget>[
          Icon(
            Icons.verified_rounded,
            size: 72,
            color: context.meetColors.verified,
          ),
          const SizedBox(height: SSpacing.lg),
          if (_submitted)
            SEmptyState(
              key: const ValueKey<String>('meet.verify.inReview'),
              icon: Icons.hourglass_top_rounded,
              title: l10n.meetVerifyInReview,
              message: l10n.meetVerifyDeleted,
            )
          else if (pose == null) ...<Widget>[
            if (refused != null) ...<Widget>[
              Text(
                l10n.notifMeetVerificationRejected,
                key: const ValueKey<String>('meet.verify.refused'),
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: SSpacing.xs),
              Text(l10n.meetVerifyAgainTips, style: theme.textTheme.bodyLarge),
              const SizedBox(height: SSpacing.lg),
            ],
            Text(l10n.meetVerifyIntro, style: theme.textTheme.bodyLarge),
            const SizedBox(height: SSpacing.md),
            Text(l10n.meetVerifyDeleted, style: theme.textTheme.bodySmall),
            CheckboxListTile(
              key: const ValueKey<String>('meet.verify.consent'),
              contentPadding: EdgeInsets.zero,
              value: _consent,
              onChanged: (v) => setState(() => _consent = v ?? false),
              title: Text(l10n.meetVerifyConsent),
            ),
            SButton(
              key: const ValueKey<String>('meet.verify.start'),
              label: l10n.actionContinue,
              loading: _busy,
              onPressed: _consent ? _start : null,
            ),
          ] else ...<Widget>[
            Text(
              l10n.meetVerifyPose(MeetLabels.pose(l10n, pose.poseKey)),
              key: const ValueKey<String>('meet.verify.pose'),
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: SSpacing.xl),
            SButton(
              key: const ValueKey<String>('meet.verify.selfie'),
              label: l10n.meetVerifyTakeSelfie,
              icon: Icons.photo_camera_outlined,
              loading: _busy,
              onPressed: _selfie,
            ),
            const SizedBox(height: SSpacing.md),
            Text(l10n.meetVerifyDeleted, style: theme.textTheme.bodySmall),
          ],
        ],
      ),
    );
  }
}
