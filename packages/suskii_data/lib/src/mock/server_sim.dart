import 'package:suskii_domain/suskii_domain.dart';

/// Integer-math money rounding exactly as the server's ledger will do it:
/// round half-even at minor units. The mock layer plays "server" here so the
/// UI never computes prices itself.
int roundHalfEven(int numerator, int denominator) {
  final quotient = numerator ~/ denominator;
  final remainder = numerator % denominator;
  final twice = remainder * 2;
  if (twice > denominator) return quotient + 1;
  if (twice < denominator) return quotient;
  return quotient.isEven ? quotient : quotient + 1;
}

/// `private.mask_phone`: the calling code and the last four digits, which is
/// what somebody needs to recognise their own number
/// (`+2348031234567` becomes `+234••••••4567`).
String simulateMaskPhone(String e164) {
  if (e164.length <= 8) {
    final keep = e164.length < 2 ? e164.length : 2;
    return '•' * (e164.length - keep) + e164.substring(e164.length - keep);
  }
  return e164.substring(0, 4) +
      '•' * (e164.length - 8) +
      e164.substring(e164.length - 4);
}

/// The number `set_contact_phone` stores for [input], or null where it
/// raises ERR_INVALID_ARGUMENT: E.164 as `private.normalise_phone` reads it
/// (spaces, brackets and dashes ignored), or a national number with a
/// single trunk 0, completed with [callingCode], the calling code of the
/// account's country (`234`).
String? simulateContactPhoneInput(String input, {String? callingCode}) {
  final e164 = RegExp(r'^\+[1-9][0-9]{6,14}$');
  final typed = input.replaceAll(RegExp(r'[\s()-]'), '');
  if (e164.hasMatch(typed)) return typed;
  if (callingCode == null || !RegExp(r'^0[1-9][0-9]*$').hasMatch(typed)) {
    return null;
  }
  final completed = '+$callingCode${typed.substring(1)}';
  return e164.hasMatch(completed) ? completed : null;
}

/// The customer's charge as `get_payment_quote` computes it (ADR-0040): the
/// service charge on the agreed price before any promo, goods money on top,
/// and no fee surcharge on the goods while the platform bears the gateway's
/// fees. The provider's commission is not in it.
PaymentQuote simulatePaymentQuote(
  Money price, {
  Money? discount,
  Money? itemFloat,
  int serviceChargeBps = 500,
}) {
  final zero = Money(0, price.currencyCode);
  final off = discount ?? zero;
  final goods = itemFloat ?? zero;
  final service = Money(
    roundHalfEven(price.minorUnits * serviceChargeBps, 10000),
    price.currencyCode,
  );
  return PaymentQuote(
    price: price,
    discount: off,
    serviceChargeBps: serviceChargeBps,
    serviceCharge: service,
    itemFloat: goods,
    floatSurcharge: zero,
    total: price - off + service + goods,
  );
}

/// Server-side quote simulation (commission rate snapshotted per job). The
/// default is the platform rate since 2026-12-05: 10%, with Suskii absorbing
/// the gateway's fee, so the provider is paid exactly the other 90% (plus any
/// tip). Screens read these numbers; they never compute them.
PriceBreakdown simulateQuote(
  Money gross, {
  int commissionRateBps = 1000,
  Money? estimatedGatewayFee,
  Money? tip,
}) {
  final commission = Money(
    roundHalfEven(gross.minorUnits * commissionRateBps, 10000),
    gross.currencyCode,
  );
  final net = gross - commission;
  final tipAmount = tip ?? Money(0, gross.currencyCode);
  return PriceBreakdown(
    gross: gross,
    platformCommission: commission,
    net: net,
    providerPayout: net + tipAmount,
    commissionRateBps: commissionRateBps,
    estimatedGatewayFee: estimatedGatewayFee,
    tip: tip,
  );
}
