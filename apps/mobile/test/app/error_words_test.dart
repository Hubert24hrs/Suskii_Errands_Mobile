import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/error_l10n.dart';

/// Answers to the staff page alone, and the app's own word for "no idea".
const Set<String> _notForTheApp = <String>{
  'ERR_ACCOUNT_EXISTS',
  'ERR_BANK_REFERENCE_USED',
  'ERR_PAYOUT_BLOCKED',
  'ERR_PAYOUT_TAKEN',
  ErrorCodes.unknown,
};

/// "Something went wrong" tells nobody what to do. A code that is new in the
/// contract fails here until the app has words for it.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final contract = jsonDecode(
    File('../../contracts/v1/error-codes/codes.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final codes = <String>[
    for (final code
        in (contract['codes'] as List<dynamic>).cast<Map<String, dynamic>>())
      if (code['surface'] == 'client' && code['status'] != 'retired')
        code['code'] as String,
  ];
  bool hasNoWords(String code) =>
      localizedError(l10n, AppError(code)) == l10n.errUnknown;

  test('every code the server can answer the app with has words', () {
    expect(codes, isNotEmpty);
    expect(
      codes.where((code) => hasNoWords(code) && !_notForTheApp.contains(code)),
      isEmpty,
    );
  });

  test('a code named as an exception is still one', () {
    for (final code in _notForTheApp) {
      expect(codes, contains(code));
      expect(hasNoWords(code), isTrue, reason: code);
    }
  });
}
