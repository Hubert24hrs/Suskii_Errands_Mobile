import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/dialler.dart';
import 'package:suskii_mobile/features/customer/concierge_page.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Ask Suskii's "Are you safe?" card with Nigeria's number, and what the
/// dialler was asked for.
Future<List<String>> _pump(WidgetTester tester, {bool opens = true}) async {
  final dialled = <String>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        diallerProvider.overrideWithValue((String number) async {
          dialled.add(number);
          return opens;
        }),
      ],
      child: MaterialApp(
        theme: SAppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: ConciergeSosCard(
            numbers: <EmergencyNumber>[
              EmergencyNumber(labelKey: 'emergencyGeneral', number: '112'),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return dialled;
}

void main() {
  testWidgets("the card's 'Call 112' opens the dialler with 112", (
    tester,
  ) async {
    final dialled = await _pump(tester);
    await tester.tap(find.text(l10n.conciergeSosCall('112')));
    await tester.pump();
    expect(dialled, <String>['112']);
    expect(find.text(l10n.dialFailed('112')), findsNothing);
  });

  testWidgets('a phone that cannot dial is told to call the number', (
    tester,
  ) async {
    await _pump(tester, opens: false);
    await tester.tap(find.text(l10n.conciergeSosCall('112')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(l10n.dialFailed('112')), findsOneWidget);
  });
}
