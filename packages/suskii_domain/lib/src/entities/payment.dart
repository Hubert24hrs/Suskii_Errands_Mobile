import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../money.dart';

part 'payment.freezed.dart';
part 'payment.g.dart';

/// A payment for one job. Server-initialized only — the client never marks a
/// payment successful; [status] flips when the gateway webhook + server-side
/// verify confirm it (spec: payment_gateways.rules).
@freezed
abstract class Payment with _$Payment {
  const factory Payment({
    required String id,
    required String jobId,
    required Money amount,
    required PaymentMethod method,
    required PaymentStatus status,
    required DateTime createdAt,
    String? gatewayReference,
    DateTime? paidAt,

    /// Payment TTL (PAYMENT_PENDING window). Server timestamp — render
    /// countdowns against the measured server-clock offset.
    DateTime? expiresAt,

    /// Localizable reason key when [status] is failed.
    String? failureReasonKey,

    /// What the charge was made of, as the server snapshotted it when the
    /// payment started (ADR-0040). Null on a payment read before the server
    /// recorded them. A provider never reads a payment, so none of this is
    /// ever shown to one.
    Money? jobAmount,
    Money? discount,
    Money? itemFloat,
    Money? floatSurcharge,
    Money? serviceCharge,
    int? serviceChargeBps,

    /// What the payment is for. The payment page shows a goods top-up as
    /// one, with its own lines and no way to start a job payment over it.
    @Default(PaymentKind.job) PaymentKind kind,
  }) = _Payment;

  factory Payment.fromJson(Map<String, dynamic> json) =>
      _$PaymentFromJson(json);
}

/// [Payment.failureReasonKey] of a payment nobody finished in time
/// (`private.expire_payments`).
const String paymentTtlExpiredKey = 'payment_ttl_expired';

/// [Payment.failureReasonKey] of a payment whose money arrived when whoever was
/// to do the errand may not work any more (`private.capture_payment`).
const String providerUnavailableKey = 'provider_unavailable';

extension PaymentCharge on Payment {
  /// The window closed before the money arrived. Not a refusal: a transfer
  /// may still be on its way.
  bool get ranOutOfTime =>
      status == PaymentStatus.failed &&
      failureReasonKey == paymentTtlExpiredKey;

  /// The money arrived and the server sends it back whole, because the
  /// provider may not work any more. Nothing was declined.
  bool get goesBack =>
      status == PaymentStatus.failed &&
      failureReasonKey == providerUnavailableKey;

  /// The lines this payment was charged as, for showing beside a pending or
  /// failed attempt. Null when the snapshot is missing.
  PaymentQuote? get charge {
    final job = jobAmount;
    final service = serviceCharge;
    if (job == null || service == null) return null;
    final zero = Money(0, amount.currencyCode);
    final off = discount ?? zero;
    return PaymentQuote(
      price: job + off,
      discount: off,
      serviceChargeBps: serviceChargeBps ?? 0,
      serviceCharge: service,
      itemFloat: itemFloat ?? zero,
      floatSurcharge: floatSurcharge ?? zero,
      total: amount,
    );
  }
}

/// What the customer will be charged, line by line, before paying
/// (`get_payment_quote`, ADR-0040): the agreed price, a promo's discount, the
/// service charge on the price, goods money and its fee, and the total. The
/// server computes every figure; the screen shows them and adds nothing up.
/// A customer's view only: the provider's commission is not in it.
@freezed
abstract class PaymentQuote with _$PaymentQuote {
  const factory PaymentQuote({
    required Money price,
    required Money discount,
    required int serviceChargeBps,
    required Money serviceCharge,
    required Money itemFloat,
    required Money floatSurcharge,
    required Money total,
  }) = _PaymentQuote;
}

/// Result of server-side payment initialization: the created [Payment] plus
/// whatever the customer needs to complete it off-app (gateway checkout page,
/// USSD code to dial, transfer reference to quote). Card/mobile-money
/// completion happens in the gateway's own UI; the app only watches the
/// status.
class PaymentSession {
  const PaymentSession({
    required this.payment,
    this.checkoutUrl,
    this.ussdCode,
    this.reference,
  });

  final Payment payment;

  /// Gateway checkout page to open (card/mobile-money). From
  /// `get_payment_checkout` — the payments table's column grants deliberately
  /// exclude it, so it never rides on the entity.
  final String? checkoutUrl;

  /// USSD code to dial (method = ussd).
  final String? ussdCode;

  /// Reference to quote on a bank transfer (method = bankTransfer).
  final String? reference;
}

/// What `payments-client` `verify` answered when the customer came back from
/// the gateway's page. The server asks the gateway and moves the money; this
/// only tells the screen what to show while the payment stream catches up.
class PaymentVerification {
  const PaymentVerification({required this.status, this.underReview = false});

  final PaymentStatus status;

  /// The gateway took the money but it did not match what was asked (short,
  /// wrong currency): finance reviews it. The customer has nothing to redo.
  final bool underReview;
}
