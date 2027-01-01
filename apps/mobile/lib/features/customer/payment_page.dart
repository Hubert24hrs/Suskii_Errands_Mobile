import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/external_links.dart';
import '../../app/feature_switches.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import 'checkout_webview_page.dart';

/// Payment checkout for an AGREED job (M4). Server-initialized only: the
/// page picks a method and asks; the payment status arrives over
/// [paymentForJobProvider] (webhook + server-side verify in the real backend).
/// The client NEVER marks a payment successful.
///
/// A goods top-up the customer approved on the request is paid here too: the
/// server has already created it, so the page only takes it to the gateway.
class PaymentPage extends ConsumerStatefulWidget {
  const PaymentPage({required this.jobId, super.key});

  final String jobId;

  @override
  ConsumerState<PaymentPage> createState() => _PaymentPageState();
}

class _PaymentPageState extends ConsumerState<PaymentPage> {
  /// The customer's pick, if any; otherwise the country's first method.
  PaymentMethod? _method;
  bool _busy = false;
  bool _leaving = false;

  /// One key per pay intent (M3.14): a retried tap replays the same
  /// initialization instead of creating a second payment.
  final IntentKey _payKey = IntentKey();

  /// Off-app completion instructions from the last initialization.
  PaymentSession? _session;

  final TextEditingController _promoController = TextEditingController();

  /// Coming back from the gateway's page is the moment to ask the server to
  /// check (`payments-client` verify), rather than waiting for the webhook.
  late final AppLifecycleListener _lifecycle;
  bool _verifying = false;

  /// The server took the money but finance is reviewing it (a short or
  /// wrong-currency capture). Nothing for the customer to redo.
  bool _underReview = false;

  /// The code the server accepted and what it takes off; both null until a
  /// code is applied. The discount is the server's number, never computed here.
  String? _promoCode;
  Money? _discount;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(_verify()));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _promoController.dispose();
    super.dispose();
  }

  /// Asks the server to check a pending payment with the gateway. Throttled
  /// server-side; the payment stream still carries the authoritative status,
  /// so a failure here is silent and the stream keeps watching.
  Future<void> _verify() async {
    final payment = ref.read(paymentForJobProvider(widget.jobId)).value;
    if (_verifying ||
        payment == null ||
        payment.status != PaymentStatus.pending) {
      return;
    }
    _verifying = true;
    try {
      final result = await ref
          .read(paymentRepositoryProvider)
          .verifyPayment(payment.id);
      // Only ever raised here: a throttled answer says nothing about review,
      // and the server never takes it back while the payment is pending. A
      // failed attempt clears it (the payment listener below).
      if (mounted && result.underReview && !_underReview) {
        setState(() => _underReview = true);
      }
      if (result.status != payment.status) {
        ref.invalidate(paymentForJobProvider(widget.jobId));
      }
    } on Object {
      // The stream is the source of truth; nothing to tell the customer.
    } finally {
      _verifying = false;
    }
  }

  /// The hosted page again: from this attempt if it had one, else asked for
  /// (after a restart, or when the first answer came back without one).
  Future<void> _resumeCheckout(Payment payment) => _run(() async {
    final url =
        _session?.checkoutUrl ??
        await ref
            .read(paymentRepositoryProvider)
            .getCheckoutUrl(paymentId: payment.id, jobId: widget.jobId);
    if (url != null) {
      await _openCheckout(url);
    } else if (mounted) {
      showSToast(
        context,
        AppLocalizations.of(context).payCheckoutOpenFailed,
        isError: true,
      );
    }
  });

  /// The ways to pay in the customer's country, in the pack's order: bank
  /// transfer, card and USSD in Nigeria, mobile money and card in Rwanda.
  List<PaymentMethod> get _offeredMethods =>
      ref.read(bootstrapProvider).value?.countryPack.offeredPaymentMethods ??
      const <PaymentMethod>[PaymentMethod.card];

  PaymentMethod get _chosenMethod {
    final offered = _offeredMethods;
    final picked = _method;
    return picked != null && offered.contains(picked) ? picked : offered.first;
  }

  /// Whether the gateway's page offers another way to pay beside the chosen
  /// one (`checkoutOptions`, supabase/functions/_shared/payments/routing.ts).
  /// After a card nothing is promised: its page never leads to a bank
  /// transfer, and in Rwanda it offers no other way at all.
  bool _otherWaysOnCheckout(Payment payment) =>
      _offeredMethods.length > 1 && payment.method != PaymentMethod.card;

  ({String jobId, String? promoCode}) get _quoteKey =>
      (jobId: widget.jobId, promoCode: _promoCode);

  Future<void> _applyPromo() => _run(() async {
    final code = _promoController.text.trim();
    if (code.isEmpty) return;
    // The quote checks the code exactly as paying will, and says what it
    // takes off.
    final quote = await ref
        .read(paymentRepositoryProvider)
        .getPaymentQuote(jobId: widget.jobId, promoCode: code);
    final discount = quote.discount;
    if (!mounted) return;
    setState(() {
      _promoCode = code;
      _discount = discount;
    });
  });

  void _removePromo() => setState(() {
    _promoCode = null;
    _discount = null;
    _promoController.clear();
  });

  Future<void> _pay() => _run(() async {
    final method = _chosenMethod;
    final session = await ref
        .read(paymentRepositoryProvider)
        .initializePayment(
          jobId: widget.jobId,
          method: method,
          // A different way to pay or another promo is a different charge.
          idempotencyKey: _payKey.of((method, _promoCode)),
          promoCode: _promoCode,
        );
    if (mounted) setState(() => _session = session);
    // Card and mobile money complete on the gateway's hosted page; open it
    // straight away rather than making the customer find it (audit Y.7).
    final url = session.checkoutUrl;
    if (url != null) await _openCheckout(url);
  });

  /// The hosted page in the app's own view, which fits it to the screen on
  /// any phone; the browser on the web build, which has no such view. The
  /// same rule either way: https and a host, or nothing opens.
  Future<void> _openCheckout(String url) async {
    if (!mounted) return;
    final uri = Uri.tryParse(url);
    if (!kIsWeb &&
        uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty) {
      await Navigator.of(context, rootNavigator: true).push<void>(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => CheckoutWebViewPage(url: uri, jobId: widget.jobId),
        ),
      );
      // The app never left the foreground, so the resume check will not run.
      if (mounted) unawaited(_verify());
      return;
    }
    final opened = await openExternalUrl(url);
    if (!opened && mounted) {
      showSToast(
        context,
        AppLocalizations.of(context).payCheckoutOpenFailed,
        isError: true,
      );
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (error) {
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        showSToast(context, _payError(l10n, error), isError: true);
        if (error is AppError &&
            error.code == ErrorCodes.verificationRequired) {
          unawaited(context.push(AppRoutes.verifyCustomer));
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final job = ref.watch(requestDetailProvider(widget.jobId));
    final payment = ref.watch(paymentForJobProvider(widget.jobId));

    // Once HELD is confirmed, give the user a beat to read the success state
    // and return to the request.
    ref.listen(paymentForJobProvider(widget.jobId), (
      AsyncValue<Payment?>? previous,
      AsyncValue<Payment?> next,
    ) {
      final p = next.value;
      // A failed attempt is over: trying again is a new payment, so a new
      // key (the old one would replay the failed attempt).
      if (p != null &&
          p.status == PaymentStatus.failed &&
          previous?.value?.status != PaymentStatus.failed) {
        _payKey.done();
        _session = null;
        _underReview = false;
      }
      // Once: the payment stream re-emits HELD, and a second timer would pop
      // the request screen underneath as well.
      if (p != null && p.status == PaymentStatus.held && !_leaving) {
        _leaving = true;
        Timer(const Duration(seconds: 2), () {
          if (mounted) {
            context.leave(AppRoutes.customerRequestDetailPath(widget.jobId));
          }
        });
      }
    });

    // The next attempt is paid at the server's quote; a pending one shows
    // what it was charged as, so it needs none. A top-up is never started
    // here, and paying for the job again over one would charge twice.
    final topUp = payment.value?.kind == PaymentKind.floatTopUp;
    final showPayBar =
        job.value?.agreedPrice != null &&
        payment.hasValue &&
        !topUp &&
        payment.value?.status != PaymentStatus.pending &&
        payment.value?.status != PaymentStatus.held;
    final quote = showPayBar
        ? ref.watch(paymentQuoteProvider(_quoteKey))
        : null;
    final total = quote?.value?.total;

    return Scaffold(
      appBar: AppBar(title: Text(topUp ? l10n.payTopUpTitle : l10n.payTitle)),
      body: SafeArea(
        child: job.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(SSpacing.lg),
            child: Column(
              children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
            ),
          ),
          error: (Object error, _) => SErrorState(
            title: l10n.stateErrorGeneric,
            message: localizedError(l10n, error),
            retryLabel: l10n.actionRetry,
            onRetry: () => ref.invalidate(requestDetailProvider(widget.jobId)),
          ),
          data: (JobRequest request) => payment.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (Object error, _) => SErrorState(
              title: l10n.stateErrorGeneric,
              message: localizedError(l10n, error),
              retryLabel: l10n.actionRetry,
              onRetry: () =>
                  ref.invalidate(paymentForJobProvider(widget.jobId)),
            ),
            data: (Payment? current) => _buildBody(l10n, request, current),
          ),
        ),
      ),
      bottomNavigationBar: showPayBar
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(SSpacing.lg),
                child: SButton(
                  label: total == null
                      ? l10n.payTitle
                      : l10n.payNow(total.format()),
                  onPressed: _busy || total == null ? null : _pay,
                  loading: _busy || (quote?.isLoading ?? false),
                ),
              ),
            )
          : null,
    );
  }

  Widget _promoSection(AppLocalizations l10n, ThemeData theme) {
    final discount = _discount;
    if (discount != null && _promoCode != null) {
      return Row(
        children: <Widget>[
          Icon(Icons.local_offer_outlined, color: theme.colorScheme.primary),
          const SizedBox(width: SSpacing.sm),
          Expanded(
            child: Text(
              l10n.payPromoApplied(_promoCode!, discount.format()),
              style: theme.textTheme.bodyMedium,
            ),
          ),
          TextButton(
            onPressed: _busy ? null : _removePromo,
            child: Text(l10n.payPromoRemove),
          ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: <Widget>[
        Expanded(
          child: STextField(
            label: l10n.payPromoTitle,
            hint: l10n.promoCodeHint,
            controller: _promoController,
          ),
        ),
        const SizedBox(width: SSpacing.sm),
        SButton(
          label: l10n.payPromoApply,
          variant: SButtonVariant.secondary,
          expand: false,
          onPressed: _busy ? null : _applyPromo,
        ),
      ],
    );
  }

  Widget _buildBody(
    AppLocalizations l10n,
    JobRequest request,
    Payment? payment,
  ) {
    final theme = Theme.of(context);
    final clock = ref.watch(serverClockProvider);
    if (request.agreedPrice == null) {
      return SErrorState(
        title: l10n.stateErrorGeneric,
        message: l10n.errInvalidState,
        retryLabel: l10n.actionRetry,
        onRetry: () => ref.invalidate(requestDetailProvider(widget.jobId)),
      );
    }

    if (payment != null && payment.kind == PaymentKind.floatTopUp) {
      return _topUpBody(l10n, theme, payment, clock);
    }
    if (payment != null && payment.status == PaymentStatus.held) {
      return _CenteredMessage(
        icon: Icons.verified_outlined,
        title: l10n.paySuccess,
      );
    }
    final failed = payment != null && payment.status == PaymentStatus.failed;
    // Every figure is the server's (ADR-0040): a pending attempt shows what
    // it was charged as, and the next attempt the quote it will be charged
    // at. Nothing is added up here.
    final pending = payment != null && payment.status == PaymentStatus.pending;
    final quote = pending ? null : ref.watch(paymentQuoteProvider(_quoteKey));
    final PaymentQuote? lines = pending ? payment.charge : quote?.value;
    final Money? amount = pending ? payment.amount : lines?.total;
    final offered = _offeredMethods;
    final networks =
        ref.watch(bootstrapProvider).value?.countryPack.mobileMoneyNetworks ??
        const <String>[];
    // The promo code box follows the server's switch (feature_switches.dart).
    final promosOn = ref.watch(bootstrapProvider).value?.promosOn ?? false;

    return ListView(
      padding: const EdgeInsets.all(SSpacing.lg),
      children: <Widget>[
        if (failed) ...<Widget>[
          _FailedCard(
            payment: payment,
            body: payment.goesBack
                ? l10n.payGoesBackBody
                : payment.ranOutOfTime
                ? l10n.errPaymentTtlExpired
                : l10n.payDeclinedReason,
          ),
          const SizedBox(height: SSpacing.lg),
        ],
        Text(l10n.payAmountDue, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.xs),
        if (amount != null)
          Text(amount.format(), style: theme.textTheme.displaySmall)
        else if (quote != null && quote.hasError)
          SErrorState(
            title: _providerGone(quote.error!)
                ? l10n.errOfferNotActive
                : l10n.stateErrorGeneric,
            message: _payError(l10n, quote.error!),
            retryLabel: l10n.actionRetry,
            onRetry: () => ref.invalidate(paymentQuoteProvider(_quoteKey)),
          )
        else
          const SSkeletonListTile(),
        if (lines != null) ...<Widget>[
          const SizedBox(height: SSpacing.md),
          _ChargeLines(lines: lines),
        ],
        if (payment != null &&
            payment.status == PaymentStatus.pending &&
            payment.expiresAt != null) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          Row(
            children: <Widget>[
              Text('${l10n.payWindowLabel} ', style: theme.textTheme.bodySmall),
              SCountdownTimer(
                deadline: payment.expiresAt!,
                clockOffset: clock.offset,
              ),
            ],
          ),
        ],
        // Under review means the money came in: nothing to wait out.
        if (pending && !_underReview) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          Text(l10n.payOpenNoCancel, style: theme.textTheme.bodySmall),
        ],
        const SizedBox(height: SSpacing.lg),
        if (payment != null &&
            payment.status == PaymentStatus.pending) ...<Widget>[
          _pendingCard(l10n, theme, payment),
        ] else ...<Widget>[
          if (promosOn) ...<Widget>[
            _promoSection(l10n, theme),
            const SizedBox(height: SSpacing.lg),
          ],
          Text(l10n.payMethodTitle, style: theme.textTheme.titleMedium),
          const SizedBox(height: SSpacing.sm),
          RadioGroup<PaymentMethod>(
            groupValue: _chosenMethod,
            onChanged: (PaymentMethod? m) {
              if (!_busy && m != null) {
                setState(() => _method = m);
              }
            },
            child: Column(
              children: <Widget>[
                // Only the country's own methods: Nigeria is never offered
                // mobile money, and the server refuses one it does not list.
                for (final method in offered)
                  RadioListTile<PaymentMethod>(
                    value: method,
                    title: Text(paymentMethodLabel(l10n, method)),
                    subtitle:
                        method == PaymentMethod.mobileMoney &&
                            networks.isNotEmpty
                        ? Text(networks.join(', '))
                        : null,
                    secondary: Icon(switch (method) {
                      PaymentMethod.card => Icons.credit_card,
                      PaymentMethod.bankTransfer =>
                        Icons.account_balance_outlined,
                      PaymentMethod.mobileMoney => Icons.phone_android_outlined,
                      PaymentMethod.ussd => Icons.dialpad_outlined,
                    }),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// Waiting on the gateway, with the way back to its page.
  Widget _pendingCard(AppLocalizations l10n, ThemeData theme, Payment payment) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                if (_underReview)
                  Icon(
                    Icons.hourglass_top_outlined,
                    color: theme.colorScheme.primary,
                  )
                else
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                const SizedBox(width: SSpacing.md),
                Expanded(
                  child: Text(
                    _underReview ? l10n.payUnderReviewTitle : l10n.payWaiting,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: SSpacing.sm),
            Text(
              _underReview ? l10n.payUnderReviewBody : l10n.payWaitingHint,
              style: theme.textTheme.bodySmall,
            ),
            if (_session?.ussdCode != null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.payUssdInstruction(_session!.ussdCode!),
                style: theme.textTheme.bodyMedium,
              ),
            ],
            if (_session?.reference != null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.payTransferInstruction(_session!.reference!),
                style: theme.textTheme.bodyMedium,
              ),
            ],
            // Every method finishes on the gateway's page, bank transfer
            // and USSD included (CR-20260923-02).
            if (!_underReview) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.payCheckoutInstruction,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: SSpacing.sm),
              SButton(
                label: l10n.payOpenCheckout,
                icon: Icons.lock_outline,
                variant: SButtonVariant.secondary,
                loading: _busy,
                onPressed: _busy
                    ? null
                    : () => unawaited(_resumeCheckout(payment)),
              ),
              if (_otherWaysOnCheckout(payment)) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                Text(
                  l10n.payChangeMethodHint,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  /// A goods top-up (OD-04): what it is for, its own lines and the way to
  /// the gateway. Nothing to choose and nothing to start: the server made the
  /// payment when the customer said yes, and a failed one is not tried again.
  Widget _topUpBody(
    AppLocalizations l10n,
    ThemeData theme,
    Payment payment,
    ServerClock clock,
  ) {
    if (payment.status == PaymentStatus.held) {
      return _CenteredMessage(
        icon: Icons.verified_outlined,
        title: l10n.payTopUpSuccess,
      );
    }
    final pending = payment.status == PaymentStatus.pending;
    return ListView(
      padding: const EdgeInsets.all(SSpacing.lg),
      children: <Widget>[
        if (payment.status == PaymentStatus.failed) ...<Widget>[
          _FailedCard(
            key: const Key('pay-top-up-failed'),
            payment: payment,
            body: l10n.payTopUpFailedBody,
          ),
          const SizedBox(height: SSpacing.lg),
        ],
        Text(l10n.payTopUpBody, style: theme.textTheme.bodyMedium),
        const SizedBox(height: SSpacing.lg),
        Text(l10n.payAmountDue, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.xs),
        Text(payment.amount.format(), style: theme.textTheme.displaySmall),
        const SizedBox(height: SSpacing.md),
        _TopUpLines(payment: payment),
        if (pending && payment.expiresAt != null) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          Row(
            children: <Widget>[
              Text('${l10n.payWindowLabel} ', style: theme.textTheme.bodySmall),
              SCountdownTimer(
                deadline: payment.expiresAt!,
                clockOffset: clock.offset,
              ),
            ],
          ),
        ],
        if (pending) ...<Widget>[
          const SizedBox(height: SSpacing.lg),
          _pendingCard(l10n, theme, payment),
        ],
      ],
    );
  }
}

/// The price and the payment of an agreed errand are refused with this code for
/// one reason only: the provider may not work any more.
bool _providerGone(Object error) =>
    error is AppError && error.code == ErrorCodes.offerNotActive;

String _payError(AppLocalizations l10n, Object error) =>
    _providerGone(error) ? l10n.payProviderGone : localizedError(l10n, error);

/// An attempt that did not go through. Money may be on its way all the same: a
/// transfer can arrive after its time ran out (C12), and a card can be declined
/// while a transfer from the same page is under way (ADR-0068). So it never
/// invites the person to pay again without saying when not to. Money that came
/// in and goes back is the third case, and the only one that says so.
class _FailedCard extends StatelessWidget {
  const _FailedCard({required this.payment, required this.body, super.key});

  final Payment payment;
  final String body;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final late = payment.ranOutOfTime;
    final goesBack = payment.goesBack;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Row(
          children: <Widget>[
            if (goesBack)
              Icon(Icons.undo_outlined, color: theme.colorScheme.primary)
            else
              Icon(Icons.error_outline, color: theme.colorScheme.error),
            const SizedBox(width: SSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    goesBack
                        ? l10n.payGoesBackTitle
                        : late
                        ? l10n.payExpiredTitle
                        : l10n.payFailedTitle,
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(body, style: theme.textTheme.bodySmall),
                  const SizedBox(height: SSpacing.sm),
                  Text(
                    goesBack ? l10n.refundTimes : l10n.payExpiredCheckBank,
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: SSpacing.sm),
                  SButton(
                    label: l10n.supportTitle,
                    variant: SButtonVariant.secondary,
                    icon: Icons.support_agent_outlined,
                    expand: false,
                    onPressed: () => context.push(AppRoutes.customerSupport),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A top-up's lines as the server recorded them: the goods top-up, the
/// gateway's fee on it when the customer bears one, and the total.
class _TopUpLines extends StatelessWidget {
  const _TopUpLines({required this.payment});

  final Payment payment;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final fee = payment.floatSurcharge;
    Widget row(String label, String value, {bool total = false}) {
      final style = total
          ? theme.textTheme.titleSmall
          : theme.textTheme.bodyMedium;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: SSpacing.xs),
        child: Row(
          children: <Widget>[
            Expanded(child: Text(label, style: style)),
            Text(value, style: style),
          ],
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          children: <Widget>[
            row(
              l10n.payTopUpLine,
              (payment.itemFloat ?? payment.amount).format(),
            ),
            if (fee != null && !fee.isZero)
              row(l10n.payGoodsMoneyFee, fee.format()),
            const Divider(),
            row(l10n.payTotal, payment.amount.format(), total: true),
          ],
        ),
      ),
    );
  }
}

/// The charge line by line, exactly as the server gave it: the price, a
/// promo, goods money, the service charge and the total. The provider's
/// commission is not the customer's business and is never in it.
class _ChargeLines extends StatelessWidget {
  const _ChargeLines({required this.lines});

  final PaymentQuote lines;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    Widget row(String label, String value, {bool total = false}) {
      final style = total
          ? theme.textTheme.titleSmall
          : theme.textTheme.bodyMedium;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: SSpacing.xs),
        child: Row(
          children: <Widget>[
            Expanded(child: Text(label, style: style)),
            Text(value, style: style),
          ],
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          children: <Widget>[
            row(l10n.payServicePrice, lines.price.format()),
            if (!lines.discount.isZero)
              row(l10n.payPromoDiscount, '-${lines.discount.format()}'),
            if (!lines.itemFloat.isZero)
              row(l10n.payGoodsMoney, lines.itemFloat.format()),
            if (!lines.floatSurcharge.isZero)
              row(l10n.payGoodsMoneyFee, lines.floatSurcharge.format()),
            row(
              l10n.payServiceCharge(formatBpsPercent(lines.serviceChargeBps)),
              lines.serviceCharge.format(),
            ),
            const Divider(),
            row(l10n.payTotal, lines.total.format(), total: true),
          ],
        ),
      ),
    );
  }
}

class _CenteredMessage extends StatelessWidget {
  const _CenteredMessage({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 56, color: theme.colorScheme.primary),
            const SizedBox(height: SSpacing.lg),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
          ],
        ),
      ),
    );
  }
}
