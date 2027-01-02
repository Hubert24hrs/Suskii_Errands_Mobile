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

/// The pack's own word for the kind of ID [typed], as
/// `private.canonical_id_type` finds it, or null when the country does not
/// take that kind. Only the letters count, and a NIN and a national ID are
/// one kind under two names.
String? simulateIdType(CountryPack pack, String typed) {
  String letters(String kind) =>
      kind.toLowerCase().replaceAll(RegExp('[^a-z]'), '');
  final asked = switch (letters(typed)) {
    'driverslicense' => 'driverslicence',
    'intlpassport' || 'internationalpassport' => 'passport',
    final other => other,
  };
  for (final wanted in <String>[
    asked,
    if (asked == 'nin') 'nationalid',
    if (asked == 'nationalid') 'nin',
  ]) {
    for (final kind in pack.acceptedIdTypes) {
      if (letters(kind) == wanted) return kind;
    }
  }
  return null;
}

/// The ID number as `private.check_id_number` keeps it, or null where it
/// raises ERR_INVALID_ARGUMENT: the letters A to Z and digits, four to forty
/// of them, eleven digits for a NIN or a BVN from Nigeria, and any length up
/// to 200 for a number from Rwanda. [country] is the one that issued it.
String? simulateIdNumber(String country, String idType, String typed) {
  final number = cleanIdNumber(typed).toUpperCase();
  final length = number.length;
  final fits =
      RegExp(r'^[A-Z0-9]+$').hasMatch(number) &&
      switch (country) {
        'RW' => length <= 200,
        'NG' when idType == 'nin' || idType == 'bvn' => RegExp(
          r'^[0-9]{11}$',
        ).hasMatch(number),
        _ => length >= 4 && length <= 40,
      };
  return fits ? number : null;
}

/// The register a number is from (`private.id_register`): Rwanda numbers the
/// cards of its citizens, of foreign residents and of refugees in one.
String simulateIdRegister(String country, String idType) =>
    country == 'RW' && (idType == 'resident_id' || idType == 'refugee_id')
    ? 'national_id'
    : idType;

/// A name as `private.legal_name` keeps it, or null when it is none: one to
/// eighty letters of any language, with spaces, hyphens and apostrophes.
String? simulateLegalName(String? typed) {
  final name = (typed ?? '')
      .replaceAll(RegExp(r'[\u00AD\u200B-\u200F\u2060-\u206F\uFEFF]'), '')
      .replaceAll(RegExp('[\u2018\u2019\u02BC\uFF07]'), "'")
      .replaceAll(RegExp('[\u2010\u2011]'), '-')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');
  return name.length <= 80 &&
          RegExp(r'\p{L}', unicode: true).hasMatch(name) &&
          RegExp(r"^[\p{L}\p{M} '-]+$", unicode: true).hasMatch(name)
      ? name
      : null;
}

/// Whether somebody born on [birth] may be a provider on the day [today]: 18
/// to 100 years old (`private.check_id_details`).
bool simulateIsProviderAge(DateTime birth, DateTime today) {
  final hadBirthday =
      today.month > birth.month ||
      (today.month == birth.month && today.day >= birth.day);
  final age = today.year - birth.year - (hadBirthday ? 0 : 1);
  return age >= 18 && age <= 100;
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
