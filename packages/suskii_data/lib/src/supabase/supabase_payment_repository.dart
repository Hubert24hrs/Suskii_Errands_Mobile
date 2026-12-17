import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// PaymentRepository over Supabase: `start_payment` creates the attempt
/// server-side (status flips arrive via webhook + server-side verify — the
/// client only watches); `get_payment_checkout` supplies the gateway page for
/// card/mobile-money completion.
class SupabasePaymentRepository implements PaymentRepository {
  SupabasePaymentRepository(this._gateway);

  final SupabaseGateway _gateway;

  /// Column grants on payments deliberately exclude `checkout_url` — the
  /// checkout page only ever comes from `get_payment_checkout`.
  static const String _columns =
      'id, request_id, payer_id, gateway, gateway_reference, method, '
      'amount_minor, currency, status, expires_at, confirmed_at, '
      'failed_reason_key, created_at, job_amount_minor, discount_minor, '
      'float_minor, float_surcharge_minor, service_charge_bps, '
      'service_charge_minor, kind';

  @override
  Future<Payment?> getPaymentForJob(String jobId) async {
    // A job can have several attempts (failed retries); the latest is the
    // one that matters. A tip is not the job's charge (see [_charges]).
    final rows = await _gateway.selectList(
      'payments',
      _columns,
      column: 'request_id',
      value: jobId,
      inColumn: 'kind',
      inValues: _chargeKinds,
      orderBy: 'created_at',
      ascending: false,
      limit: 1,
    );
    return rows.isEmpty ? null : paymentFromRow(rows.first);
  }

  @override
  Stream<Payment?> watchPaymentForJob(String jobId) => _gateway
      .streamRows(
        'payments',
        columns: _columns,
        filterColumn: 'request_id',
        filterValue: jobId,
        topics: <String>['request:$jobId:customer', 'job:$jobId'],
        every: const Duration(seconds: 10),
      )
      .map((rows) {
        final charges = _charges(rows);
        if (charges.isEmpty) return null;
        charges.sort(
          (a, b) =>
              (a['created_at'] as String).compareTo(b['created_at'] as String),
        );
        return paymentFromRow(charges.last);
      });

  /// The kinds the payment page pays: the job and a goods top-up. A tip
  /// (`add_tip`) is its own payment; were it the newest, the page would show
  /// it as the job's charge and hide an unpaid top-up behind it.
  static const List<Object> _chargeKinds = <Object>['job', 'float_top_up'];

  static List<Map<String, dynamic>> _charges(List<Map<String, dynamic>> rows) =>
      <Map<String, dynamic>>[
        for (final row in rows)
          if (_chargeKinds.contains(row['kind'] ?? 'job')) row,
      ];

  @override
  Future<Money> previewPromo({
    required String jobId,
    required String code,
  }) async {
    final rows = List<Map<String, dynamic>>.from(
      await _gateway.rpc('preview_promo', <String, Object?>{
        'p_code': code.trim(),
        'p_request_id': jobId,
      }) as List<dynamic>,
    );
    if (rows.isEmpty) throw const AppError(ErrorCodes.promoInvalid);
    return Money(
      SupabaseGateway.asMinorUnits(rows.first['discount_minor']),
      rows.first['currency'] as String,
    );
  }

  @override
  Future<PaymentQuote> getPaymentQuote({
    required String jobId,
    String? promoCode,
  }) async {
    final code = promoCode?.trim();
    final rows = List<Map<String, dynamic>>.from(
      await _gateway.rpc('get_payment_quote', <String, Object?>{
        'p_request_id': jobId,
        'p_promo_code': code == null || code.isEmpty ? null : code,
      }) as List<dynamic>,
    );
    if (rows.isEmpty) throw const AppError(ErrorCodes.invalidState);
    return paymentQuoteFromRow(rows.first);
  }

  @override
  Future<PaymentSession> initializePayment({
    required String jobId,
    required PaymentMethod method,
    required String idempotencyKey,
    String? promoCode,
  }) async {
    final code = promoCode?.trim();
    final rows = await _gateway.rpc('start_payment', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
      'p_method': paymentMethodToWire(method),
      'p_promo_code': code == null || code.isEmpty ? null : code,
    });
    final list = List<Map<String, dynamic>>.from(rows as List<dynamic>);
    final paymentId = SupabaseGateway.asId(list.first['payment_id']);
    final payment = await _gateway.selectSingle(
      'payments',
      _columns,
      column: 'id',
      value: paymentId,
    );
    // Every method completes on the gateway's own page: Flutterwave's hosted
    // checkout takes card, bank transfer, USSD and mobile money, so there are
    // no in-app instructions to wait for (CR-20260923-02).
    String? checkoutUrl;
    try {
      checkoutUrl = await getCheckoutUrl(paymentId: paymentId, jobId: jobId);
    } on AppError {
      // The payment exists either way; the screen offers to open the page
      // again, and the payment stream keeps watching.
    }
    return PaymentSession(
      payment: paymentFromRow(payment!),
      checkoutUrl: checkoutUrl,
    );
  }

  /// `payments-client` `checkout` creates the gateway session now and returns
  /// its page, where the worker would write it only on its next run. If the
  /// function cannot answer, `get_payment_checkout` may still have a page the
  /// worker wrote; if neither has one the screen keeps waiting on the stream.
  @override
  Future<String?> getCheckoutUrl({
    required String paymentId,
    required String jobId,
  }) async {
    try {
      final body = await _gateway.invokeFunction(
        'payments-client',
        <String, Object?>{'action': 'checkout', 'payment_id': paymentId},
      );
      final url = body['checkout_url'];
      if (url is String && url.isNotEmpty) return url;
    } on AppError catch (error) {
      // Not pending any more, or expired: there is no page to open, and the
      // fallback would only say the same thing.
      if (error.code == ErrorCodes.invalidState ||
          error.code == ErrorCodes.paymentTtlExpired ||
          error.code == ErrorCodes.paymentNotFound) {
        rethrow;
      }
    }
    final checkout = await _gateway.rpc(
      'get_payment_checkout',
      <String, Object?>{'p_request_id': jobId},
    );
    final checkoutRows = List<Map<String, dynamic>>.from(
      checkout as List<dynamic>,
    );
    if (checkoutRows.isEmpty) return null;
    // The payer's latest payment of any kind, a tip or a top-up included:
    // only this payment's page may be opened for it.
    final latest = checkoutRows.first;
    if (latest['payment_id']?.toString() != paymentId) return null;
    return latest['checkout_url'] as String?;
  }

  @override
  Future<PaymentVerification> verifyPayment(String paymentId) async {
    final body = await _gateway.invokeFunction(
      'payments-client',
      <String, Object?>{'action': 'verify', 'payment_id': paymentId},
    );
    return paymentVerificationFromJson(body);
  }
}
