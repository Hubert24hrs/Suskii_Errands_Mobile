import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/id_labels.dart';
import '../../app/labels.dart';
import '../../app/provider_kyc.dart';
import '../../app/provider_standing.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import 'provider_id_form.dart';
import 'provider_kyc_step_forms.dart';

/// What a provider sends before they may take errands, each with its
/// server-owned status, live via [ProviderKycRepository.watchKycProfile]. An
/// ID is one thing here, although the server knows it as two steps; every
/// other step of the country's list has a tile and a sheet of its own.
///
/// Reached from provider onboarding with [firstRun] (the sign up path, owner
/// brief 2026-12-01): the documents can wait, so the page says why they
/// matter and offers "Skip for now", which goes home, where a reminder
/// stays until they are sent.
class ProviderKycPage extends ConsumerStatefulWidget {
  const ProviderKycPage({super.key, this.firstRun = false});

  final bool firstRun;

  @override
  ConsumerState<ProviderKycPage> createState() => _ProviderKycPageState();
}

class _ProviderKycPageState extends ConsumerState<ProviderKycPage> {
  /// The answer to what was just sent. The page shows it until the list has
  /// been read again, which takes seconds on a slow connection.
  ProviderKycProfile? _answer;

  /// What was sent last when this page looked whether it was handed over: it
  /// looks once, not with every reading.
  DateTime? _lookedAt;

  /// Whether the person was approved when this page last looked.
  bool? _approved;

  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      providerKycProfileProvider,
      (_, read) => _onRead(read),
      fireImmediately: true,
    );
  }

  void _onRead(AsyncValue<ProviderKycProfile> read) {
    final profile = read.value;
    if (read.isLoading || read.hasError || profile == null) return;
    if (_answer != null) setState(() => _answer = null);
    _compareStanding(profile);
    final sent = profile.lastSentAt;
    // A form on its way does it itself.
    if (sent == null || sent == _lookedAt || ref.read(idTripProvider) != null) {
      return;
    }
    _lookedAt = sent;
    unawaited(ref.read(kycHandOverProvider).onOpening(profile));
  }

  /// Staff approve, and take an approval back, on the server. Profile and the
  /// router go by the app's own copy, so it is read again where it says
  /// something else than this list: once for each answer, not with every
  /// reading.
  void _compareStanding(ProviderKycProfile profile) {
    final approved = profile.overallStatus == KycStepStatus.verified;
    if (approved == _approved) return;
    _approved = approved;
    final held = ref.read(authStateProvider).value?.user?.providerVerification;
    if (approved != (held == VerificationStatus.verified)) {
      unawaited(ref.read(providerStandingProvider).refresh());
    }
  }

  /// Opens the form for [kind], and once it is sent the next one still
  /// missing. People typed the ID number, saw it listed and left, and nobody
  /// can check a number without the photo.
  Future<void> _open(KycStepKind kind, ProviderKycProfile profile) async {
    final pack = ref.read(bootstrapProvider).value?.countryPack;
    var known = profile;
    KycStepKind? next = kind;
    while (next != null) {
      final open = next;
      final id = idSteps.contains(open) ? known.idState(pack) : null;
      final sent = id != null
          ? await ProviderIdForm.open(context, id, known)
          : await showModalBottomSheet<ProviderKycProfile>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (BuildContext context) => KycStepForm(kind: open),
            );
      if (!mounted) return;
      if (sent == null) {
        // A sheet can be closed while it sends. The ID form tells by itself
        // when it was left and has arrived.
        if (id == null) ref.invalidate(providerKycProfileProvider);
        return;
      }
      setState(() => _answer = sent);
      ref.invalidate(providerKycProfileProvider);
      // The ID form does this itself: it may have been left by then.
      if (id == null) {
        unawaited(ref.read(kycHandOverProvider).afterSending(sent));
      }
      // By the answer, not by the list: that comes later, when something
      // else may be open.
      known = sent;
      next = sent.nextToSend(pack);
      // Refused at once, which its tile says.
      if (next == open) return;
    }
  }

  /// Into provider mode and to the list of errands.
  Future<void> _seeErrands() async {
    setState(() => _leaving = true);
    try {
      if (ref.read(modeControllerProvider) != UserMode.provider) {
        // The server decides by the standing it has, not by the app's copy.
        await ref
            .read(modeControllerProvider.notifier)
            .switchMode(UserMode.provider);
        if (!mounted) return;
      }
      // That copy may still be the one from before the approval, and Profile
      // goes by it.
      unawaited(ref.read(providerStandingProvider).refresh());
      context.go(AppRoutes.providerFeed);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _leaving = false);
      showSToast(
        context,
        localizedError(AppLocalizations.of(context), error),
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final read = ref.watch(providerKycProfileProvider);
    final answer = _answer;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.kycTitle)),
      body: SafeArea(
        child: answer != null
            ? _list(l10n, answer, reading: false)
            : read.when(
                // A reading that fails takes nothing off the page: neither
                // while the app tries again by itself nor after that.
                skipLoadingOnReload: read.hasValue && read.retrying,
                skipError: true,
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
                  onRetry: () => ref.invalidate(providerKycProfileProvider),
                ),
                // What was sent a moment ago may still stand as missing.
                data: (ProviderKycProfile profile) =>
                    _list(l10n, profile, reading: read.isLoading),
              ),
      ),
    );
  }

  Widget _list(
    AppLocalizations l10n,
    ProviderKycProfile profile, {
    required bool reading,
  }) {
    final theme = Theme.of(context);
    final pack = ref.watch(bootstrapProvider).value?.countryPack;
    final trip = ref.watch(idTripProvider);
    final id = profile.idState(pack);
    final next = profile.nextToSend(pack);
    // Decided for this person as a whole, and nothing has run out since.
    final verified =
        next == null && profile.overallStatus == KycStepStatus.verified;
    // Where the first half of the ID stands, all of it does.
    final idPlace = profile.steps.indexWhere((s) => idSteps.contains(s.kind));
    final busy = reading || trip != null;
    final nothingSent =
        trip == null &&
        (id == null ? next != null : id.stage == IdStage.notStarted);
    return ListView(
      padding: const EdgeInsets.all(SSpacing.lg),
      children: <Widget>[
        if (!verified) ...<Widget>[
          // It says to send the ID, so it goes once that is done.
          if (widget.firstRun && nothingSent) ...<Widget>[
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
          const SizedBox(height: SSpacing.lg),
        ],
        for (final (int place, KycStep step) in profile.steps.indexed)
          if (id == null || !idSteps.contains(step.kind))
            _StepTile(
              step: step,
              onTap: reading
                  ? null
                  : () => unawaited(_open(step.kind, profile)),
            )
          else if (place == idPlace)
            _IdTile(
              id: id,
              trip: trip,
              onTap: busy || id.sending == IdSending.nothing
                  ? null
                  : () => unawaited(_open(KycStepKind.governmentId, profile)),
            ),
        const SizedBox(height: SSpacing.xl),
        if (next != null)
          SButton(
            key: const ValueKey<String>('kyc.next'),
            label:
                (id != null && idSteps.contains(next)
                    ? idActionLabel(l10n, id.stage)
                    : null) ??
                l10n.kycNextStep(kycStepKindLabel(l10n, next)),
            maxLines: 2,
            loading: busy,
            onPressed: () => unawaited(_open(next, profile)),
          )
        else if (verified)
          SButton(
            key: const ValueKey<String>('kyc.work'),
            label: l10n.idActionWork,
            maxLines: 2,
            loading: _leaving,
            onPressed: () => unawaited(_seeErrands()),
          ),
        if (widget.firstRun && !verified) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          SButton(
            key: const ValueKey<String>('kyc.skip'),
            label: next == null || trip != null
                ? l10n.actionContinue
                : l10n.providerSkipForNow,
            variant: SButtonVariant.ghost,
            onPressed: () => context.go(AppRoutes.customerHome),
          ),
        ],
      ],
    );
  }
}

/// The ID as one thing: how far it is, and in one sentence what is missing,
/// what happens next, or why it was refused.
class _IdTile extends StatelessWidget {
  const _IdTile({required this.id, required this.trip, this.onTap});

  final IdState id;

  /// Set while a form that was left is still sending.
  final IdTrip? trip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (:bg, :fg) = switch (id.stage) {
      IdStage.verified => (
        bg: scheme.primaryContainer,
        fg: scheme.onPrimaryContainer,
      ),
      IdStage.waiting => (
        bg: scheme.secondaryContainer,
        fg: scheme.onSecondaryContainer,
      ),
      IdStage.photoMissing || IdStage.numberMissing => (
        bg: scheme.tertiaryContainer,
        fg: scheme.onTertiaryContainer,
      ),
      IdStage.numberRefused ||
      IdStage.photoRefused ||
      IdStage.bothRefused ||
      IdStage.expired => (
        bg: scheme.errorContainer,
        fg: scheme.onErrorContainer,
      ),
      IdStage.notStarted => (
        bg: scheme.surfaceContainerHighest,
        fg: scheme.onSurfaceVariant,
      ),
    };
    final refused = switch (id.stage) {
      IdStage.numberRefused ||
      IdStage.photoRefused ||
      IdStage.bothRefused => true,
      _ => false,
    };
    return _Tile(
      key: const ValueKey<String>('kyc.id'),
      title: l10n.idTitle,
      chip: _Chip(label: idStageLabel(l10n, id.stage), bg: bg, fg: fg),
      onTap: onTap,
      children: <Widget>[
        if (trip case final trip?)
          _OnItsWay(
            trip == IdTrip.uploading ? l10n.idUploading : l10n.idSending,
          )
        else
          Text(
            idStageBody(l10n, id),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: refused ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

class _OnItsWay extends StatelessWidget {
  const _OnItsWay(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: <Widget>[
        const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: SSpacing.sm),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// One line of the list: a name with its state beside it, or below it where
/// large text leaves no room, and what there is to say.
class _Tile extends StatelessWidget {
  const _Tile({
    required this.title,
    required this.chip,
    required this.children,
    this.onTap,
    super.key,
  });

  final String title;
  final Widget chip;
  final List<Widget> children;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Card(
    child: InkWell(
      onTap: onTap,
      borderRadius: SRadius.borderMd,
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: SSpacing.sm,
              runSpacing: SSpacing.xs,
              children: <Widget>[
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                chip,
              ],
            ),
            const SizedBox(height: SSpacing.xs),
            ...children,
          ],
        ),
      ),
    ),
  );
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
    return _Tile(
      title: kycStepKindLabel(l10n, step.kind),
      chip: _StepStatusChip(status: step.status),
      onTap: locked ? null : onTap,
      children: <Widget>[
        Text(
          step.status == KycStepStatus.inReview
              ? l10n.kycWaitingBody
              : kycStepKindBody(l10n, step.kind),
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
      ],
    );
  }
}

class _StepStatusChip extends StatelessWidget {
  const _StepStatusChip({required this.status});

  final KycStepStatus status;

  @override
  Widget build(BuildContext context) {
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
    return _Chip(
      label: kycStepStatusLabel(AppLocalizations.of(context), status),
      bg: bg,
      fg: fg,
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.bg, required this.fg});

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: SSpacing.sm,
      vertical: SSpacing.xs,
    ),
    decoration: BoxDecoration(color: bg, borderRadius: SRadius.borderSm),
    child: Text(
      label,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg),
    ),
  );
}
