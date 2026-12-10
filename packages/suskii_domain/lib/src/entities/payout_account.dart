/// Payout accounts: where a provider's earnings (and anybody's referral
/// earnings) are paid. The account number is sealed server-side and never
/// read back; the client sees the masked tail only.
library;

/// How money reaches the account (`payout_rail`).
enum PayoutRail { bank, mobileMoney }

/// What the gateway's name enquiry said (`payout_accounts.name_check`).
/// [notAvailable] is the honest answer where the gateway has no enquiry for
/// the rail (Rwanda): the account is usable, but nobody confirmed the name.
enum PayoutNameCheck { matched, notAvailable, failed }

/// The state a screen shows for an account, derived from the server's
/// `verified_at` and `name_check` (never decided by the client).
enum PayoutAccountStatus {
  /// Registered; the name enquiry has not answered yet.
  checking,

  /// The gateway confirmed the account and the name on it.
  verified,

  /// Usable, but the gateway cannot check names on this rail.
  verifiedNameUnchecked,

  /// The gateway could not verify the account.
  failed,
}

class PayoutAccount {
  const PayoutAccount({
    required this.id,
    required this.countryCode,
    required this.rail,
    required this.institutionCode,
    required this.holderName,
    required this.isDefault,
    required this.createdAt,
    this.institutionName,
    this.accountMasked,
    this.verifiedAt,
    this.nameCheck,
    this.archivedAt,
  });

  final String id;
  final String countryCode;
  final PayoutRail rail;
  final String institutionCode;
  final String? institutionName;
  final String holderName;

  /// The account number's last four digits behind a mask, e.g. `******6789`.
  final String? accountMasked;
  final bool isDefault;
  final DateTime? verifiedAt;
  final PayoutNameCheck? nameCheck;
  final DateTime? archivedAt;
  final DateTime createdAt;

  PayoutAccountStatus get status {
    if (verifiedAt == null) {
      return nameCheck == null
          ? PayoutAccountStatus.checking
          : PayoutAccountStatus.failed;
    }
    return nameCheck == PayoutNameCheck.notAvailable
        ? PayoutAccountStatus.verifiedNameUnchecked
        : PayoutAccountStatus.verified;
  }

  /// A payout can be sent to it (the server makes the same check).
  bool get isUsable => verifiedAt != null && archivedAt == null;

  PayoutAccount copyWith({
    bool? isDefault,
    DateTime? verifiedAt,
    PayoutNameCheck? nameCheck,
    DateTime? archivedAt,
  }) => PayoutAccount(
    id: id,
    countryCode: countryCode,
    rail: rail,
    institutionCode: institutionCode,
    institutionName: institutionName,
    holderName: holderName,
    accountMasked: accountMasked,
    isDefault: isDefault ?? this.isDefault,
    verifiedAt: verifiedAt ?? this.verifiedAt,
    nameCheck: nameCheck ?? this.nameCheck,
    archivedAt: archivedAt ?? this.archivedAt,
    createdAt: createdAt,
  );
}

/// A bank or mobile money operator a country pays out to (`payments-client`
/// action `institutions`).
class PayoutInstitution {
  const PayoutInstitution({
    required this.code,
    required this.name,
    required this.rail,
  });

  final String code;
  final String name;
  final PayoutRail rail;
}

/// What the add-account form sends. [accountNumber] is as typed; the server
/// normalizes it (and so does [canonicalPayoutAccountNumber] for the form).
class NewPayoutAccount {
  const NewPayoutAccount({
    required this.rail,
    required this.institutionCode,
    required this.institutionName,
    required this.accountNumber,
    required this.holderName,
    this.makeDefault = true,
  });

  final PayoutRail rail;
  final String institutionCode;
  final String institutionName;
  final String accountNumber;
  final String holderName;
  final bool makeDefault;
}

/// The account number in the form the server stores, or null when the server
/// would refuse it. Mirrors `add_payout_account`: spaces, `+` and `-` are
/// dropped; a Nigerian bank account is a ten-digit NUBAN; a Rwandan mobile
/// money number is `2507xxxxxxxx`, and its local form `07xxxxxxxx` is
/// accepted; a Kenyan M-Pesa number is `2547…` or `2541…`, and its local
/// forms `07…` and `01…` are accepted. The server stays authoritative; this
/// only spares a round trip.
String? canonicalPayoutAccountNumber({
  required String countryCode,
  required PayoutRail rail,
  required String input,
}) {
  var number = input.replaceAll(RegExp(r'[\s+\-]'), '');
  final country = countryCode.toUpperCase();
  final mobile = rail == PayoutRail.mobileMoney;
  if (mobile && country == 'RW' && RegExp(r'^0?7\d{8}$').hasMatch(number)) {
    number = '250${number.substring(number.length - 9)}';
  }
  if (mobile && country == 'KE' && RegExp(r'^0?[17]\d{8}$').hasMatch(number)) {
    number = '254${number.substring(number.length - 9)}';
  }
  if (!RegExp(r'^\d{6,20}$').hasMatch(number)) return null;
  if (!mobile && country == 'NG' && !RegExp(r'^\d{10}$').hasMatch(number)) {
    return null;
  }
  if (mobile && country == 'RW' && !RegExp(r'^2507\d{8}$').hasMatch(number)) {
    return null;
  }
  if (mobile &&
      country == 'KE' &&
      !RegExp(r'^254[17]\d{8}$').hasMatch(number)) {
    return null;
  }
  if (mobile && !RegExp(r'^[1-9]\d{8,14}$').hasMatch(number)) return null;
  return number;
}

/// The holder name the server accepts: 2 to 120 characters once trimmed.
bool isValidPayoutHolderName(String input) {
  final length = input.trim().length;
  return length >= 2 && length <= 120;
}

/// An institution code the server accepts.
bool isValidPayoutInstitutionCode(String code) =>
    RegExp(r'^[A-Za-z0-9]{2,20}$').hasMatch(code);
