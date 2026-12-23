import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/features/customer/concierge_pages.dart';

void main() {
  test('the app opens exactly the pages the database accepts', () {
    final sql = File(
      '../../supabase/migrations/20261208120800_ask_suskii_open_page.sql',
    ).readAsStringSync();
    final keys = RegExp(r"'open_page:([a-z_]+)'")
        .allMatches(sql)
        .map((m) => m.group(1)!)
        .toSet();
    expect(keys, conciergePages.keys.toSet());
  });

  test(
    'the card for the page with a code calls it what the page does',
    () async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(conciergePages['referrals']!.title, l10n.referralTitle);
    },
  );

  test('open_page:<key> parses to the page action with its key', () {
    expect(
      conciergeActionFromWire('open_page:meet_vip'),
      ConciergeProposedAction.openPage,
    );
    expect(conciergePageFromWire('open_page:meet_vip'), 'meet_vip');
    expect(conciergePageFromWire('open_page:'), isNull);
    expect(conciergePageFromWire('open_page:../admin'), isNull);
    expect(conciergeActionFromWire('open_pages'), ConciergeProposedAction.none);
  });
}
