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
  }) = _Payment;

  factory Payment.fromJson(Map<String, dynamic> json) =>
      _$PaymentFromJson(json);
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
