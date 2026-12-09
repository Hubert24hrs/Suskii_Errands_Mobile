import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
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
