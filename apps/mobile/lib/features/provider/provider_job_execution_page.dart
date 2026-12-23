import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/device_location.dart';
import '../../app/dialler.dart';
import '../../app/error_l10n.dart';
import '../../app/external_links.dart';
import '../../app/labels.dart';
import '../../app/media_capture.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../../app/secure_screen.dart';
import '../customer/rating_sheet.dart';
import '../customer/sos_sheet.dart';
import '../customer/trip_share_box.dart';
import '../shared/dispute_widgets.dart';
import '../shared/goods_money.dart';
import '../shared/job_help_button.dart';
import '../shared/map_link.dart';
import '../shared/report_or_block.dart';
import '../shared/request_photos.dart';
import 'goods_receipt_card.dart';

/// Provider-side job execution (M8.6): status timeline, display-only money
/// summary, and the per-status action the server state machine expects next —
/// start journey, mark arrived, verify handover PINs, submit proofs and mark
/// complete. All transitions go through `JobProgressRepository`; the client
/// never decides what is allowed, it only offers the action and surfaces the
/// server's error. One idempotency key per intent, kept across retries.
class ProviderJobExecutionPage extends ConsumerStatefulWidget {
  const ProviderJobExecutionPage({required this.jobId, super.key});

  final String jobId;

  @override
  ConsumerState<ProviderJobExecutionPage> createState() =>
      _ProviderJobExecutionPageState();
}

class _ProviderJobExecutionPageState
    extends ConsumerState<ProviderJobExecutionPage> {
  static const List<JobStatus> _milestones = <JobStatus>[
    JobStatus.paidHeld,
    JobStatus.enRoute,
    JobStatus.arrived,
    JobStatus.inProgress,
    JobStatus.completedByProvider,
    JobStatus.confirmed,
  ];

  /// States in which the customer's map follows the provider (ADR-0009).
  static const Set<JobStatus> _liveStates = <JobStatus>{
    JobStatus.enRoute,
    JobStatus.arrived,
    JobStatus.inProgress,
  };

  // The server takes a rating in all four (`submit_rating`).
  /// Where a dispute can be: frozen on one, or decided and moving on.
  static const Set<JobStatus> _disputeStates = <JobStatus>{
    JobStatus.disputed,
    JobStatus.refunded,
    JobStatus.settlementPending,
    JobStatus.settled,
    JobStatus.closed,
  };

  static const Set<JobStatus> _rateableStates = <JobStatus>{
    JobStatus.confirmed,
    JobStatus.settlementPending,
    JobStatus.settled,
    JobStatus.closed,
  };

  /// Where an errand is no job of a provider who offered on it: it still takes
  /// offers, or it went on without them (`my_offer_requests` says closed).
  static const Set<JobStatus> _notTheirs = <JobStatus>{
    JobStatus.published,
    JobStatus.offersReceived,
    JobStatus.negotiating,
    JobStatus.expired,
    JobStatus.closed,
  };

  /// What My offers had read before this page opened. It can be older than the
  /// customer's yes, so it is read again, and only a newer answer may say that
  /// an errand is not theirs.
  Map<String, OfferRequest>? _offersBefore;

  bool _busy = false;

  /// One key per job step: a step whose answer was lost must not leave its
  /// key to the next one.
  final IntentKey _stepKey = IntentKey();

  /// One random key per PIN entry, held so a retry of the same entry
  /// replays. The PIN names the intent here, in memory, and never goes into
  /// the key the server stores.
  final IdempotencyKeys _pinKeys = IdempotencyKeys();

  /// A proof uploaded but not yet filed (see [_addProof]).
  ({ProofKind kind, String path, String key, DateTime capturedAt})?
  _pendingProof;

  /// The mock keeps verified PINs repo-internal, so a successful delivery-PIN
  /// verification is remembered here for the rest of this page session.
  bool _deliveryPinVerified = false;

  /// Set when the server rejected "mark complete" with ERR_PROOF_REQUIRED, so
  /// the proofs card can show the requirement note.
  bool _proofNudge = false;

  /// Set when completion is refused for want of the goods receipt (here or
  /// by the server, detail `float_receipt`), so the goods card says what is
  /// missing.
  bool _goodsNudge = false;

  @override
  void initState() {
    super.initState();
    if (!ref.exists(myOfferRequestsProvider)) return;
    _offersBefore = ref.read(myOfferRequestsProvider).value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.invalidate(myOfferRequestsProvider);
    });
  }

  int _milestoneReached(JobStatus status) {
    if (status == JobStatus.assigned) return 0;
    if (status == JobStatus.settlementPending ||
        status == JobStatus.settled ||
        status == JobStatus.closed) {
      return _milestones.length - 1;
    }
    return _milestones.indexOf(status);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (error) {
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        if (error is AppError &&
            error.code == ErrorCodes.proofRequired &&
            '${error.details}'.contains('float_receipt')) {
          // `requests_require_float_receipt`, the server's own copy of the
          // check in [_markComplete].
          setState(() => _goodsNudge = true);
          showSToast(context, l10n.goodsReceiptRequiredNote, isError: true);
        } else if (error is AppError &&
            error.code == ErrorCodes.proofRequired) {
          setState(() => _proofNudge = true);
          ref.invalidate(jobProofsProvider(widget.jobId));
          showSToast(context, l10n.jobProofsRequiredNote, isError: true);
        } else {
          showSToast(context, localizedError(l10n, error), isError: true);
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Asks for location at the moment it is needed (just-in-time
  /// permissions), after saying why: the journey is what the customer's live
  /// map follows. Declining does not stop the journey; it only means no map.
  Future<void> _startJourney() async {
    final location = ref.read(deviceLocationProvider);
    if (await location.canAsk() && mounted) {
      final l10n = AppLocalizations.of(context);
      final share = await showSConfirmDialog(
        context: context,
        title: l10n.locationRationaleTitle,
        message: l10n.locationRationaleBody,
        confirmLabel: l10n.actionContinue,
        cancelLabel: l10n.actionNotNow,
      );
      if (share) await location.current();
    }
    if (mounted) await _transition(JobStatus.enRoute);
  }

  /// The goods receipt, or a top-up asked against it, comes before
  /// completion: the server takes none after the customer confirms, and
  /// until one is approved the provider is never paid
  /// (`ERR_ITEM_FLOAT_PENDING`). Checked here before the tap costs a round
  /// trip; the server refuses it too once `requests_require_float_receipt`
  /// exists (ERR_PROOF_REQUIRED, detail `float_receipt`).
  Future<void> _markComplete(JobRequest request) async {
    if (request.itemFloat != null) {
      // Waits for the goods money rather than reading a stream that may not
      // have answered yet: an unknown receipt is not a filed one.
      ItemFloat? goods;
      try {
        goods = await ref.read(itemFloatProvider(widget.jobId).future);
      } on Object catch (error) {
        if (mounted) {
          showSToast(
            context,
            localizedError(AppLocalizations.of(context), error),
            isError: true,
          );
        }
        return;
      }
      if (!mounted) return;
      if (goods != null && !goods.receiptFiled && goods.topUp == null) {
        _holdForGoodsReceipt();
        return;
      }
    }
    await _transition(JobStatus.completedByProvider);
  }

  void _holdForGoodsReceipt() {
    setState(() => _goodsNudge = true);
    showSToast(
      context,
      AppLocalizations.of(context).goodsReceiptRequiredNote,
      isError: true,
    );
  }

  Future<void> _transition(JobStatus target) => _run(() async {
    await ref
        .read(jobProgressRepositoryProvider)
        .requestStatusChange(
          widget.jobId,
          target,
          idempotencyKey: _stepKey.of(target),
        );
    _stepKey.done();
  });

  /// Arrival is checked against the pickup geofence on the server. The
  /// device's position goes with the request; when there is none, or the
  /// server finds it outside the fence, the provider may still confirm, and
  /// the reason code travels with the transition for the dispute file.
  Future<void> _markArrived() => _run(() async {
    final reading = await ref.read(deviceLocationProvider).current();
    var reason = reading.missingReason;
    if (reason != null && !await _confirmManualArrival()) return;
    final repo = ref.read(jobProgressRepositoryProvider);
    try {
      await repo.requestStatusChange(
        widget.jobId,
        JobStatus.arrived,
        idempotencyKey: _stepKey.of(JobStatus.arrived),
        location: reading.point,
        reasonCode: reason,
      );
    } on AppError catch (error) {
      if (error.code != ErrorCodes.notAtPickup || reason != null) rethrow;
      if (!await _confirmManualArrival()) return;
      reason = 'outside_geofence';
      // The refusal rolled back the server's idempotency claim, so the same
      // key is still unspent and still means this one arrival.
      await repo.requestStatusChange(
        widget.jobId,
        JobStatus.arrived,
        idempotencyKey: _stepKey.of(JobStatus.arrived),
        location: reading.point,
        reasonCode: reason,
      );
    }
    _stepKey.done();
  });

  Future<bool> _confirmManualArrival() async {
    if (!mounted) return false;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showSConfirmDialog(
      context: context,
      title: l10n.jobArrivalManualTitle,
      message: l10n.jobArrivalManualBody,
      confirmLabel: l10n.jobArrivalManualConfirm,
      cancelLabel: l10n.actionCancel,
    );
    return confirmed && mounted;
  }

  /// PIN entry for pickup (arrived) and delivery (in_progress). A verified
  /// pickup PIN moves the job to IN_PROGRESS inside the verify call — that
  /// transition is not settable directly; a verified delivery PIN only
  /// satisfies the completion gate. The key is held per kind + PIN value so
  /// a retry of the same entry replays without spending another attempt.
  Future<void> _openPinSheet({required HandoverPinKind kind}) async {
    final pin = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _PinEntrySheet(),
    );
    if (pin == null || !mounted) return;
    final intent = '${kind.name}:$pin';
    final key = _pinKeys.forIntent(intent);
    await _run(() async {
      final result = await ref
          .read(jobProgressRepositoryProvider)
          .verifyHandoverPin(
            widget.jobId,
            pin,
            kind: kind,
            idempotencyKey: key,
          );
      if (result.verified) _pinKeys.done(intent);
      if (!mounted) return;
      if (!result.verified) {
        final l10n = AppLocalizations.of(context);
        showSToast(
          context,
          // The last wrong try is where they are stuck, so it says the way
          // on, not "0 left" (V15).
          result.attemptsRemaining > 0
              ? l10n.pinAttemptsRemaining(result.attemptsRemaining)
              : l10n.errPinAttemptsExceeded,
          isError: true,
        );
        return;
      }
      setState(() {
        if (kind == HandoverPinKind.delivery) _deliveryPinVerified = true;
      });
      // A verified pickup PIN has already moved the job to IN_PROGRESS
      // inside the verify call — no separate transition to make.
    });
  }

  /// Captures a photo, uploads it into `job-proofs/<request id>/…`, then
  /// files it. Upload first, file second: the server refuses a path with
  /// nothing behind it (audit 2026-09-27 Y.5). A filed-but-failed proof is
  /// retried with the same path and key, never uploaded twice.
  Future<void> _addProof(ProofKind kind) async {
    var pending = _pendingProof;
    if (pending == null || pending.kind != kind) {
      final media = await captureImage(context);
      if (media == null || !mounted) return;
      await _run(() async {
        final path = await ref
            .read(mediaUploadRepositoryProvider)
            .upload(
              bucket: UploadBucket.jobProofs,
              requestId: widget.jobId,
              bytes: media.bytes,
              contentType: media.contentType,
            );
        _pendingProof = (
          kind: kind,
          path: path,
          key: newIdempotencyKey(),
          capturedAt: DateTime.now(),
        );
      });
      pending = _pendingProof;
      if (pending == null || !mounted) return;
    }
    final proof = pending;
    await _run(() async {
      await ref
          .read(jobProgressRepositoryProvider)
          .submitProof(
            jobId: widget.jobId,
            kind: proof.kind,
            storagePath: proof.path,
            idempotencyKey: proof.key,
            capturedAt: proof.capturedAt,
          );
      _pendingProof = null;
      _proofNudge = false;
      unawaited(HapticFeedback.lightImpact());
      ref.invalidate(jobProofsProvider(widget.jobId));
    });
  }

  String _proofActionLabel(AppLocalizations l10n, ProofKind kind) =>
      switch (kind) {
        ProofKind.photo => l10n.jobActionAddProofPhoto,
        ProofKind.receipt => l10n.jobActionAddProofReceipt,
        ProofKind.signature => l10n.jobActionAddProofSignature,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final job = ref.watch(requestDetailProvider(widget.jobId));
    // The commission is written when the customer starts paying, so the
    // earnings are asked for again whenever the status moves on.
    ref.listen<JobStatus?>(
      requestDetailProvider(widget.jobId).select((j) => j.value?.status),
      (JobStatus? previous, JobStatus? next) {
        if (previous != null && previous != next) {
          ref.invalidate(jobEarningsProvider(widget.jobId));
        }
      },
    );
    final unreadable = switch (job.error) {
      AppError(code: ErrorCodes.requestNotFound) => true,
      _ => false,
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.myJobsTitle),
        // In the bar, so it is there however far the page is scrolled.
        actions: <Widget>[
          if (job.value case final JobRequest request
              when sosStates.contains(request.status) &&
                  mayRaiseSos(request, ref.watch(sessionUserIdProvider)))
            IconButton(
              icon: Icon(
                Icons.sos_outlined,
                color: Theme.of(context).colorScheme.error,
              ),
              tooltip: l10n.sosButton,
              onPressed: () => showSosSheet(
                context,
                widget.jobId,
                canShareTrip: tripShareStates.contains(request.status),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: job.when(
          loading: () => _buildUnpaid(l10n, unreadable: unreadable),
          error: (Object error, _) => unreadable
              ? _buildUnpaid(l10n, unreadable: unreadable)
              : SErrorState(
                  title: l10n.stateErrorGeneric,
                  message: localizedError(l10n, error),
                  retryLabel: l10n.actionRetry,
                  onRetry: () =>
                      ref.invalidate(requestDetailProvider(widget.jobId)),
                ),
          data: (JobRequest request) => _LivePositionPublisher(
            jobId: widget.jobId,
            // Only whoever is on the way is on the customer's map, not the
            // business owner who looks at a job they handed to a worker.
            active:
                _liveStates.contains(request.status) &&
                request.atTheDoorId == ref.watch(sessionUserIdProvider),
            child: _buildDetail(l10n, request),
          ),
        ),
      ),
    );
  }

  /// Where the job stands, and which service it is. On two lines where large
  /// text leaves no room for one.
  Widget _head(AppLocalizations l10n, JobStatus status, String service) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: SSpacing.sm,
    runSpacing: SSpacing.xs,
    children: <Widget>[
      SStatusChip(status: status, label: jobStatusLabel(l10n, status)),
      Text(service, style: Theme.of(context).textTheme.bodySmall),
    ],
  );

  String _service(AppLocalizations l10n, String categoryId) => serviceNameById(
    l10n,
    ref.watch(categoriesProvider).value ?? const <ServiceCategory>[],
    categoryId,
  );

  /// The request opens to its provider once the customer has paid. Until then
  /// [requestDetailProvider] has nothing to show and goes on looking, and
  /// this says what the provider does know. [unreadable] is the server's
  /// answer that they may not read it, and false until that has come.
  Widget _buildUnpaid(AppLocalizations l10n, {required bool unreadable}) {
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    // Once the payment shows here, the request can be read.
    ref.listen<JobStatus?>(
      myOfferRequestsProvider.select((e) => e.value?[widget.jobId]?.status),
      (before, now) {
        if ((before?.awaitsPayment ?? false) && now?.awaitsPayment == false) {
          ref.invalidate(requestDetailProvider(widget.jobId));
        }
      },
    );
    final offers = ref.watch(myOfferRequestsProvider);
    final errand = offers.value?[widget.jobId];
    final cancelled = errand?.status == JobStatus.cancelled;
    if (errand == null || !(errand.status.awaitsPayment || cancelled)) {
      if (unreadable &&
          offers.hasValue &&
          !identical(offers.value, _offersBefore) &&
          (errand == null || _notTheirs.contains(errand.status))) {
        return Center(
          child: SingleChildScrollView(
            child: SEmptyState(
              icon: Icons.work_outline,
              title: l10n.jobNotAmongYours,
              message: l10n.jobNotAmongYoursWhy,
              actionLabel: l10n.myJobsTitle,
              onAction: () => context.go(AppRoutes.providerJobs),
            ),
          ),
        );
      }
      if (unreadable && offers.hasError && !offers.isLoading) {
        return SErrorState(
          title: l10n.stateErrorGeneric,
          message: localizedError(l10n, offers.error!),
          retryLabel: l10n.actionRetry,
          onRetry: () => ref.invalidate(myOfferRequestsProvider),
        );
      }
      return const Padding(
        padding: EdgeInsets.all(SSpacing.lg),
        child: Column(
          children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
        ),
      );
    }
    final price = ref
        .watch(providerJobsProvider)
        .value
        ?.where((j) => j.id == widget.jobId)
        .firstOrNull
        ?.agreedPrice;
    final goods = errand.itemFloat;
    return ListView(
      padding: const EdgeInsets.all(SSpacing.lg),
      children: <Widget>[
        _head(
          l10n,
          errand.status,
          errand.customCategoryLabel ?? _service(l10n, errand.categoryId),
        ),
        const SizedBox(height: SSpacing.md),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(SSpacing.lg),
            child: Text(
              cancelled
                  ? l10n.jobErrandCancelled
                  : l10n.jobAcceptedCustomerPays,
              style: theme.textTheme.bodyLarge,
            ),
          ),
        ),
        const SizedBox(height: SSpacing.lg),
        if (price != null)
          _row(l10n.detailAgreedPriceLabel, price.format(locale: locale)),
        if (errand.description case final String words)
          _row(l10n.detailDescriptionLabel, words),
        if (errand.scheduledAt case final DateTime at)
          _row(l10n.detailScheduledLabel, localDateTime(context, at))
        else
          _row(l10n.detailUrgencyLabel, urgencyLabel(l10n, errand.urgency)),
        if (goods != null && goods.minorUnits > 0)
          _row(l10n.detailItemFloatLabel, goods.format(locale: locale)),
      ],
    );
  }

  Widget _buildDetail(AppLocalizations l10n, JobRequest request) {
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final reached = _milestoneReached(request.status);
    final terminal = request.status.isTerminal;
    final other = request.otherSideOf(ref.watch(sessionUserIdProvider));

    return ListView(
      padding: const EdgeInsets.all(SSpacing.lg),
      children: <Widget>[
        _head(l10n, request.status, _service(l10n, request.categoryId)),
        const SizedBox(height: SSpacing.md),
        if (!terminal && reached >= 0)
          SStatusTimeline(
            steps: <SStatusStep>[
              for (var i = 0; i < _milestones.length; i++)
                SStatusStep(
                  label: jobStatusLabel(l10n, _milestones[i]),
                  state: i < reached
                      ? STimelineStepState.done
                      : i == reached
                      ? STimelineStepState.current
                      : STimelineStepState.upcoming,
                ),
            ],
          ),
        const SizedBox(height: SSpacing.lg),
        _row(l10n.detailDescriptionLabel, request.description),
        RequestPhotos(paths: request.mediaPaths),
        _row(
          l10n.detailPickupLabel,
          request.pickup.label,
          below: _mapLink(l10n.detailPickupLabel, request.pickup.point),
        ),
        if (request.pickup.landmarkNote != null)
          _row(l10n.createLandmarkLabel, request.pickup.landmarkNote!),
        if (request.destination != null)
          _row(
            l10n.detailDestinationLabel,
            request.destination!.label,
            below: _mapLink(
              l10n.detailDestinationLabel,
              request.destination!.point,
            ),
          ),
        ..._businessRows(l10n),
        _row(l10n.detailUrgencyLabel, urgencyLabel(l10n, request.urgency)),
        if (request.scheduledAt != null)
          _row(
            l10n.detailScheduledLabel,
            localDateTime(context, request.scheduledAt!),
          ),
        if (request.agreedPrice != null)
          _row(
            l10n.detailAgreedPriceLabel,
            request.agreedPrice!.format(locale: locale),
          ),
        if (request.itemFloat != null)
          _row(
            l10n.detailItemFloatLabel,
            request.itemFloat!.format(locale: locale),
          ),
        // The provider's half of the money (ADR-0040): price, commission and
        // what they receive, from the one function that answers only them.
        // The customer's service charge is never part of it. A worker is told
        // whose money it is instead: "You receive" would be untrue (V4).
        if (request.isHandedTo(ref.watch(sessionUserIdProvider)))
          Padding(
            padding: const EdgeInsets.only(bottom: SSpacing.sm),
            child: Text(
              l10n.jobHandedToYouNote,
              style: theme.textTheme.bodySmall,
            ),
          )
        else
          ...switch (ref.watch(jobEarningsProvider(request.id)).value) {
            final PriceBreakdown earnings => <Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(l10n.jobEarningsTitle, style: theme.textTheme.titleSmall),
              _row(
                l10n.jobEarningsPrice,
                earnings.gross.format(locale: locale),
              ),
              // After a split decision the commission and what they receive
              // are on the kept part: price − refund − commission = receive.
              if (earnings.disputeAdjustment != null)
                _row(
                  l10n.jobEarningsDisputeRefund,
                  '-${earnings.disputeAdjustment!.format(locale: locale)}',
                ),
              _row(
                l10n.jobEarningsCommission(
                  formatBpsPercent(earnings.commissionRateBps),
                ),
                '-${earnings.platformCommission.format(locale: locale)}',
              ),
              _row(l10n.jobEarningsNet, earnings.net.format(locale: locale)),
            ],
            _ => const <Widget>[],
          },
        // Either side can be in a dispute; the provider answers it here.
        if (_disputeStates.contains(request.status))
          ...switch (ref.watch(disputeForJobProvider(request.id)).value) {
            final Dispute dispute => <Widget>[
              const SizedBox(height: SSpacing.md),
              DisputeSummaryCard(
                key: const Key('provider-dispute-card'),
                dispute: dispute,
                title: dispute.outcome != null
                    ? l10n.disputeJobCardDecided
                    : disputeIsActive(dispute)
                    ? l10n.disputeJobCardTitle
                    : null,
                onOpen: () =>
                    context.push(AppRoutes.disputeDetailPath(dispute.id)),
              ),
              if (disputeIsActive(dispute))
                Padding(
                  padding: const EdgeInsets.only(top: SSpacing.xs),
                  child: Text(
                    l10n.disputeJobCardBody,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
            _ => const <Widget>[],
          },
        if (request.itemFloat != null &&
            goodsMoneyStates.contains(request.status)) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          GoodsReceiptCard(
            jobId: widget.jobId,
            status: request.status,
            handedOver: request.isHandedTo(ref.watch(sessionUserIdProvider)),
            highlight: _goodsNudge,
            onFiled: () => setState(() => _goodsNudge = false),
          ),
        ],
        const SizedBox(height: SSpacing.lg),
        // Only from ASSIGNED (transition 12): a job still PAID_HELD is
        // waiting on assignment, and the server would refuse the tap.
        if (request.status == JobStatus.assigned)
          SButton(
            label: l10n.jobActionStartJourney,
            icon: Icons.route_outlined,
            loading: _busy,
            onPressed: _busy ? null : _startJourney,
          ),
        if (request.status == JobStatus.enRoute) ...<Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(SSpacing.md),
              child: Text(
                l10n.jobArrivalGeofenceNote,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
          const SizedBox(height: SSpacing.sm),
          SButton(
            label: l10n.jobActionArrived,
            icon: Icons.place_outlined,
            loading: _busy,
            onPressed: _busy ? null : _markArrived,
          ),
        ],
        if (request.status == JobStatus.arrived)
          SButton(
            label: l10n.jobActionVerifyPickupPin,
            icon: Icons.pin_outlined,
            loading: _busy,
            onPressed: _busy
                ? null
                : () => _openPinSheet(kind: HandoverPinKind.pickup),
          ),
        if (request.status == JobStatus.inProgress)
          _executionSection(l10n, theme, request),
        if (request.status == JobStatus.completedByProvider)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(SSpacing.md),
              child: Text(l10n.jobWaitingCustomerConfirmation),
            ),
          ),
        if (_rateableStates.contains(request.status))
          _RatingSection(jobId: widget.jobId),
        if (request.contactIsOpen(
          ref.watch(serverClockProvider).now(),
        )) ...<Widget>[
          const SizedBox(height: SSpacing.md),
          SButton(
            label: l10n.detailChat,
            variant: SButtonVariant.secondary,
            icon: Icons.chat_bubble_outline,
            onPressed: () => unawaited(
              context.push(AppRoutes.providerJobChatPath(widget.jobId)),
            ),
          ),
          if (!hasBlockedOther(ref, other)) ...<Widget>[
            const SizedBox(height: SSpacing.sm),
            SButton(
              label: l10n.detailCall,
              variant: SButtonVariant.secondary,
              icon: Icons.call_outlined,
              onPressed: () => unawaited(
                context.pushInApp(AppRoutes.providerJobCallPath(widget.jobId)),
              ),
            ),
          ],
          if (_liveStates.contains(request.status))
            Padding(
              padding: const EdgeInsets.only(top: SSpacing.xs),
              child: Text(
                l10n.trackingLiveHint,
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
        JobHelpButton(request: request),
        if (other != null) ReportOrBlockSection(job: request, other: other),
      ],
    );
  }

  /// IN_PROGRESS: missing proofs, the delivery PIN gate and mark-complete.
  Widget _executionSection(
    AppLocalizations l10n,
    ThemeData theme,
    JobRequest request,
  ) {
    final proofs =
        ref.watch(jobProofsProvider(widget.jobId)).value ?? const <Proof>[];
    final requirements = _proofRequirements(request.categoryId);
    final missing = <ProofKind>[];
    for (final entry in requirements.entries) {
      final submitted = proofs.where((p) => p.kind.name == entry.key).length;
      if (submitted >= entry.value) continue;
      for (final kind in ProofKind.values) {
        if (kind.name == entry.key) missing.add(kind);
      }
    }
    final needsDeliveryPin =
        request.destination != null && !_deliveryPinVerified;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_proofNudge)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(SSpacing.md),
              child: Text(
                l10n.jobProofsRequiredNote,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
        for (final kind in missing) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          SButton(
            label: _proofActionLabel(l10n, kind),
            variant: SButtonVariant.secondary,
            icon: Icons.photo_camera_outlined,
            loading: _busy,
            onPressed: _busy ? null : () => _addProof(kind),
          ),
        ],
        if (needsDeliveryPin) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          SButton(
            label: l10n.jobActionVerifyDeliveryPin,
            variant: SButtonVariant.secondary,
            icon: Icons.pin_outlined,
            loading: _busy,
            onPressed: _busy
                ? null
                : () => _openPinSheet(kind: HandoverPinKind.delivery),
          ),
        ],
        const SizedBox(height: SSpacing.md),
        SButton(
          label: l10n.jobActionMarkComplete,
          icon: Icons.check_circle_outline,
          loading: _busy,
          onPressed: _busy ? null : () => _markComplete(request),
        ),
      ],
    );
  }

  Map<String, int> _proofRequirements(String categoryId) {
    final cats =
        ref.read(categoriesProvider).value ?? const <ServiceCategory>[];
    for (final c in cats) {
      if (c.id == categoryId) return c.proofRequirements;
    }
    return const <String, int>{};
  }

  /// Who to ask for on site and what a business wants quoted. The server
  /// lets the provider read them once the job is paid for.
  List<Widget> _businessRows(AppLocalizations l10n) {
    final details = ref
        .watch(requestBusinessDetailsProvider(widget.jobId))
        .value;
    if (details == null) return const <Widget>[];
    String? text(String? v) => v == null || v.trim().isEmpty ? null : v.trim();
    final name = text(details.onsiteContactName);
    final phone = text(details.onsiteContactPhone);
    final po = text(details.poReference);
    final costCenter = text(details.costCenter);
    return <Widget>[
      if (name != null || phone != null)
        _row(
          l10n.detailOnsiteContactLabel,
          name == null ? null : l10n.jobAskFor(name),
          below: phone == null
              ? null
              : TextButton.icon(
                  key: const ValueKey<String>('job.contact.call'),
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    alignment: AlignmentDirectional.centerStart,
                  ),
                  icon: const Icon(Icons.call_outlined, size: 18),
                  label: Text(l10n.jobCallNumber(phone)),
                  onPressed: () => dialWithToast(context, ref, phone),
                ),
        ),
      if (po != null) _row(l10n.detailPoLabel, po),
      if (costCenter != null) _row(l10n.detailCostCenterLabel, costCenter),
    ];
  }

  Widget? _mapLink(String place, GeoPoint? at) => at == null
      ? null
      : MapLink(
          label: AppLocalizations.of(context).openInGoogleMaps,
          url: mapDirectionsUrl(at),
          place: place,
        );

  Widget _row(String label, String? value, {Widget? below}) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: SSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 120,
            child: Text(label, style: theme.textTheme.bodySmall),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (value != null)
                  Text(value, style: theme.textTheme.bodyMedium),
                ?below,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The handover PIN the customer reads out: exactly the six digits the
/// server issues (`private.new_pin`), checked here only so a short entry is
/// caught before it costs an attempt. Kept out of screenshots and the
/// recent-apps preview while it is open.
class _PinEntrySheet extends StatefulWidget {
  const _PinEntrySheet();

  @override
  State<_PinEntrySheet> createState() => _PinEntrySheetState();
}

class _PinEntrySheetState extends State<_PinEntrySheet> {
  static const int _length = 6;
  static final RegExp _valid = RegExp(r'^\d{6}$');

  final TextEditingController _pin = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  void _confirm() {
    final value = _pin.text.trim();
    if (_valid.hasMatch(value)) {
      Navigator.of(context).pop(value);
    } else {
      setState(() => _error = AppLocalizations.of(context).pinEntryInvalid);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return SecureScreen(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          SSpacing.lg,
          0,
          SSpacing.lg,
          MediaQuery.of(context).viewInsets.bottom + SSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(l10n.pinEntryTitle, style: theme.textTheme.titleMedium),
            const SizedBox(height: SSpacing.xs),
            Text(l10n.pinEntryHint, style: theme.textTheme.bodySmall),
            const SizedBox(height: SSpacing.md),
            TextField(
              key: const Key('pin-entry-field'),
              controller: _pin,
              autofocus: true,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: _length,
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(_length),
              ],
              style: theme.textTheme.headlineSmall?.copyWith(letterSpacing: 8),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _confirm(),
              decoration: InputDecoration(
                labelText: l10n.pinEntryTitle,
                counterText: '',
                errorText: _error,
              ),
            ),
            const SizedBox(height: SSpacing.lg),
            SButton(
              key: const Key('pin-entry-confirm'),
              label: l10n.actionConfirm,
              onPressed: _confirm,
            ),
          ],
        ),
      ),
    );
  }
}

/// Rating prompt on completed jobs: the provider rates the customer. Same
/// contract as the customer-side section — a rate button until the rating
/// exists, then the recorded stars.
class _RatingSection extends ConsumerWidget {
  const _RatingSection({required this.jobId});

  final String jobId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final rating = ref.watch(myRatingProvider(jobId));
    return rating.when(
      loading: () => const SizedBox.shrink(),
      error: (_, _) => const SizedBox.shrink(),
      data: (Rating? existing) => Padding(
        padding: const EdgeInsets.only(top: SSpacing.md),
        child: existing == null
            ? SButton(
                label: l10n.ratingTitle,
                variant: SButtonVariant.secondary,
                icon: Icons.star_outline_rounded,
                onPressed: () => showRatingSheet(context, jobId),
              )
            : Row(
                children: <Widget>[
                  SRatingInput(value: existing.stars, size: 20),
                  const SizedBox(width: SSpacing.sm),
                  Flexible(
                    child: Text(
                      l10n.ratingDoneLabel(existing.stars),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Publishes the provider's position while the job is live (ADR-0009): only
/// while this screen is open with the app in the foreground, and never
/// between jobs. Tracking in the background needs a foreground service on
/// Android and the location background mode on iOS, each a store declaration
/// of its own (RB-15 §6), so it waits for that decision.
class _LivePositionPublisher extends ConsumerStatefulWidget {
  const _LivePositionPublisher({
    required this.jobId,
    required this.active,
    required this.child,
  });

  final String jobId;
  final bool active;
  final Widget child;

  @override
  ConsumerState<_LivePositionPublisher> createState() =>
      _LivePositionPublisherState();
}

class _LivePositionPublisherState
    extends ConsumerState<_LivePositionPublisher> {
  /// The en-route ping cadence ADR-0009 sets; the server gates the heartbeat
  /// on movement as well.
  static const Duration _minInterval = Duration(seconds: 5);

  late final TrackingRepository _tracking;
  late final DeviceLocation _location;
  late final AppLogger _logger;
  StreamSubscription<LiveFix>? _positions;
  DateTime? _lastSent;

  @override
  void initState() {
    super.initState();
    _tracking = ref.read(trackingRepositoryProvider);
    _location = ref.read(deviceLocationProvider);
    _logger = ref.read(loggerProvider);
    _sync();
  }

  @override
  void didUpdateWidget(_LivePositionPublisher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active || oldWidget.jobId != widget.jobId) {
      _stop();
      _sync();
    }
  }

  void _sync() {
    if (widget.active && _positions == null) {
      _positions = _location.watch().listen(_publish);
    }
  }

  void _stop() {
    unawaited(_positions?.cancel());
    _positions = null;
  }

  void _publish(LiveFix fix) {
    final now = DateTime.now();
    final last = _lastSent;
    if (last != null && now.difference(last) < _minInterval) return;
    _lastSent = now;
    unawaited(
      _tracking
          .publishProviderLocation(widget.jobId, fix)
          .catchError(
            (Object error) => _logger.log(
              LogLevel.warning,
              'live position not published',
              error: error,
            ),
          ),
    );
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
