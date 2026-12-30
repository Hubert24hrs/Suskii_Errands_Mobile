import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/idempotency_keys.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import 'provider_kyc_step_forms.dart';

final _kycProfileProvider = StreamProvider<ProviderKycProfile>(
  (ref) => ref.watch(providerKycRepositoryProvider).watchKycProfile(),
);

/// The first step that still waits for the person; null once staff have
/// everything. A number without its photo reads "in progress": what is
/// missing is the photo, not the number.
KycStep? _nextToSend(ProviderKycProfile profile) => profile.steps
    .where(
      (KycStep s) =>
          s.isRequired &&
          switch (s.status) {
            KycStepStatus.notStarted ||
            KycStepStatus.consentPending ||
            KycStepStatus.rejected ||
            KycStepStatus.expired => true,
            KycStepStatus.inProgress ||
            KycStepStatus.inReview ||
            KycStepStatus.verified => false,
          },
    )
    .firstOrNull;

/// Provider KYC checklist: every step with its server-owned status, per-step
/// forms in modal sheets, and final submission for Verification Officer
/// review. Step states flip live via [ProviderKycRepository.watchKycProfile].
///
/// Reached from provider onboarding with [firstRun] (the sign up path, owner
/// brief 2026-12-01): the documents can wait, so the page says why they
/// matter and offers "Skip for now", which goes home, where a reminder
/// stays until they are sent.
class ProviderKycPage extends ConsumerWidget {
  const ProviderKycPage({super.key, this.firstRun = false});

  final bool firstRun;

  /// Opens [step], and once it is sent the next one still missing. People
  /// typed the ID number, saw it listed and left, and nobody can check a
  /// number without the photo.
  Future<void> _openStep(
    BuildContext context,
    WidgetRef ref,
    KycStep step,
  ) async {
    KycStepKind? kind = step.kind;
    while (kind != null) {
      final open = kind;
      final sent = await showModalBottomSheet<ProviderKycProfile>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (BuildContext context) => KycStepForm(kind: open),
      );
      if (!context.mounted) return;
      // The list would show the old state of a step just sent until its
      // timer.
      ref.invalidate(_kycProfileProvider);
      if (sent == null) return;
      // By the answer to the step, not by the list: on a slow connection that
      // comes seconds later, when something else may be open.
      kind = _nextToSend(sent)?.kind;
      // Refused at once, which its tile says.
      if (kind == open) return;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final profile = ref.watch(_kycProfileProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.kycTitle)),
      body: SafeArea(
        child: profile.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(SSpacing.xl),
            child: Column(
              children: <Widget>[
                SSkeletonListTile(),
                SSkeletonListTile(),
                SSkeletonListTile(),
              ],
            ),
          ),
          error: (Object error, _) => SErrorState(
            title: l10n.stateErrorGeneric,
            message: localizedError(l10n, error),
            retryLabel: l10n.actionRetry,
            onRetry: () => ref.invalidate(_kycProfileProvider),
          ),
          data: (ProviderKycProfile data) {
            final next = _nextToSend(data);
            // What was just sent still stands here as missing.
            final reading = profile.isLoading;
            return ListView(
              padding: const EdgeInsets.all(SSpacing.lg),
              children: <Widget>[
                if (firstRun) ...<Widget>[
                  Text(
                    l10n.providerDocsIntro,
                    key: const ValueKey<String>('kyc.firstRunIntro'),
                    style: theme.textTheme.bodyLarge,
                  ),
                  const SizedBox(height: SSpacing.md),
                ],
                Text(
                  l10n.kycChecklistIntro,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: SSpacing.sm),
                Align(
                  alignment: Alignment.centerLeft,
                  child: _OverallChip(status: data.overallStatus),
                ),
                const SizedBox(height: SSpacing.lg),
                for (final KycStep step in data.steps)
                  _StepTile(
                    step: step,
                    onTap: reading
                        ? null
                        : () => unawaited(_openStep(context, ref, step)),
                  ),
                const SizedBox(height: SSpacing.xl),
                if (next != null)
                  SButton(
                    key: const ValueKey<String>('kyc.next'),
                    label: l10n.kycNextStep(kycStepKindLabel(l10n, next.kind)),
                    loading: reading,
                    onPressed: () => unawaited(_openStep(context, ref, next)),
                  )
                else
                  _SubmitForReview(
                    submitted: data.submittedForReviewAt != null,
                  ),
                if (firstRun) ...<Widget>[
                  const SizedBox(height: SSpacing.sm),
                  SButton(
                    key: const ValueKey<String>('kyc.skip'),
                    label: data.submittedForReviewAt != null
                        ? l10n.actionContinue
                        : l10n.providerSkipForNow,
                    variant: SButtonVariant.ghost,
                    onPressed: () => context.go(AppRoutes.customerHome),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Sends the documents to an officer. Busy from the tap until the checklist
/// says they are with one, so a second tap has nothing to press.
class _SubmitForReview extends ConsumerStatefulWidget {
  const _SubmitForReview({required this.submitted});

  final bool submitted;

  @override
  ConsumerState<_SubmitForReview> createState() => _SubmitForReviewState();
}

class _SubmitForReviewState extends ConsumerState<_SubmitForReview> {
  bool _busy = false;

  @override
  void didUpdateWidget(_SubmitForReview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.submitted) _busy = false;
  }

  Future<void> _submit() async {
    // Kept apart from this page: whoever leaves before the answer comes must
    // not go on being asked for documents that have been sent.
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _busy = true);
    // Kept outside this page (M3.14): coming back to it after a lost answer
    // is still the same submission.
    final keys = ref.read(idempotencyKeysProvider);
    const intent = 'kyc.submitForReview';
    try {
      await ref
          .read(providerKycRepositoryProvider)
          .submitForReview(idempotencyKey: keys.forIntent(intent));
      keys.done(intent);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showSToast(
        context,
        localizedError(AppLocalizations.of(context), error),
        isError: true,
      );
      return;
    }
    // The homes go by the start-up data and the summary, and went on asking
    // for documents that had been sent until the app was started again (P2).
    container
      ..invalidate(_kycProfileProvider)
      ..invalidate(bootstrapProvider)
      ..invalidate(providerHomeProvider);
  }

  @override
  Widget build(BuildContext context) => SButton(
    label: AppLocalizations.of(context).kycSubmitForReview,
    loading: _busy,
    onPressed: widget.submitted ? null : () => unawaited(_submit()),
  );
}

class _OverallChip extends StatelessWidget {
  const _OverallChip({required this.status});

  final KycStepStatus status;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (status) {
      KycStepStatus.verified => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      KycStepStatus.inReview => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      KycStepStatus.rejected ||
      KycStepStatus.expired => (scheme.errorContainer, scheme.onErrorContainer),
      _ => (scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
    };
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SSpacing.md,
        vertical: SSpacing.xs,
      ),
      decoration: BoxDecoration(color: bg, borderRadius: SRadius.borderSm),
      child: Text(
        kycStepStatusLabel(l10n, status),
        style: Theme.of(context).textTheme.labelLarge?.copyWith(color: fg),
      ),
    );
  }
}

class _StepTile extends StatelessWidget {
  const _StepTile({required this.step, this.onTap});

  final KycStep step;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locked =
        step.status == KycStepStatus.inReview ||
        step.status == KycStepStatus.verified;
    return Card(
      child: InkWell(
        onTap: locked ? null : onTap,
        borderRadius: SRadius.borderMd,
        child: Padding(
          padding: const EdgeInsets.all(SSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      kycStepKindLabel(l10n, step.kind),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  _StepStatusChip(status: step.status),
                ],
              ),
              const SizedBox(height: SSpacing.xs),
              Text(
                kycStepKindBody(l10n, step.kind),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (step.status == KycStepStatus.rejected) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                Text(
                  kycRejectionReasonLabel(l10n, step.rejectionReasonKey),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
              if (step.status == KycStepStatus.inReview) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                Row(
                  children: <Widget>[
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: SSpacing.sm),
                    Text(
                      l10n.providerVerificationPending,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
              if (locked)
                const SizedBox.shrink()
              else
                const SizedBox(height: SSpacing.xs),
            ],
          ),
        ),
      ),
    );
  }
}

class _StepStatusChip extends StatelessWidget {
  const _StepStatusChip({required this.status});

  final KycStepStatus status;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (status) {
      KycStepStatus.verified => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      KycStepStatus.inReview || KycStepStatus.inProgress => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      KycStepStatus.rejected ||
      KycStepStatus.expired => (scheme.errorContainer, scheme.onErrorContainer),
      _ => (scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
    };
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SSpacing.sm,
        vertical: SSpacing.xs,
      ),
      decoration: BoxDecoration(color: bg, borderRadius: SRadius.borderSm),
      child: Text(
        kycStepStatusLabel(l10n, status),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg),
      ),
    );
  }
}
