/// The account's own phone number (OD-79), as the server shows it back:
/// masked, never whole (`set_contact_phone`, `my_contact_phone`). Suskii's
/// safety and support team uses it to reach the person; providers,
/// customers and Meet members never see it. Nobody signs in with it.
final class ContactPhone {
  const ContactPhone({
    required this.masked,
    required this.verified,
    required this.setAt,
  });

  /// The calling code and the last four digits, e.g. `+234••••••4567`.
  final String masked;

  /// Confirmed with a texted code. A changed number starts unconfirmed.
  final bool verified;

  /// When the current number was saved.
  final DateTime setAt;

  @override
  bool operator ==(Object other) =>
      other is ContactPhone &&
      other.masked == masked &&
      other.verified == verified &&
      other.setAt == setAt;

  @override
  int get hashCode => Object.hash(masked, verified, setAt);
}

final RegExp _ignoredInNumber = RegExp(r'[\s.()-]');
final RegExp _callingCode = RegExp(r'^[1-9][0-9]{0,3}$');

/// What `private.normalise_phone` accepts, less the `+`.
final RegExp _e164Digits = RegExp(r'^[1-9][0-9]{6,14}$');

/// Digits after the calling code where the number has a fixed length.
const Map<String, int> _nationalLengths = <String, int>{
  '234': 10,
  '250': 9,
  '225': 10,
};

/// Côte d'Ivoire: the first 0 is part of the number and stays after +225.
const String _keepsItsZero = '225';

/// The E.164 form (`+2348031234567`) of a mobile number as somebody typed
/// it, or null when it is not one. [dialCode] is the calling code chosen
/// beside the field, with or without its `+` (`234`, `+250`).
///
/// Spaces, dots, dashes and brackets are ignored. A number that starts with
/// `+` is already international, and a leading `00` stands for `+`. Anything
/// else is a national number: it loses one trunk `0`, except in Côte
/// d'Ivoire, and takes [dialCode].
///
/// After the calling code come exactly 10 digits for Nigeria (+234) and Côte
/// d'Ivoire (+225) and 9 for Rwanda (+250), and 6 to 12 for any other code
/// chosen beside the field. A number typed with `+` or `00` is recognised as
/// one of those three by its first digits; with any other code it is held to
/// what the server itself accepts, 7 to 15 digits in all, because where its
/// calling code ends cannot be told without a table of every country's. The
/// server stays authoritative; this only spares a round trip.
String? mobileNumberToE164(String input, {required String dialCode}) {
  final typed = input.replaceAll(_ignoredInNumber, '');
  final String digits;
  String? code;
  if (typed.startsWith('+')) {
    digits = typed.substring(1);
  } else if (typed.startsWith('00')) {
    digits = typed.substring(2);
  } else {
    final chosen = dialCode.trim().replaceFirst('+', '');
    if (!_callingCode.hasMatch(chosen)) return null;
    code = chosen;
    final trunk = typed.startsWith('0') && chosen != _keepsItsZero;
    digits = chosen + (trunk ? typed.substring(1) : typed);
  }
  if (!_e164Digits.hasMatch(digits)) return null;
  code ??= _nationalLengths.keys.where(digits.startsWith).firstOrNull;
  if (code == null) return '+$digits';
  final national = digits.length - code.length;
  final fixed = _nationalLengths[code];
  final valid = fixed == null
      ? national >= 6 && national <= 12
      : national == fixed;
  return valid ? '+$digits' : null;
}
