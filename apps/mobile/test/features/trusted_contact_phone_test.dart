import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/settings_page.dart';

import '../support/harness.dart';

const Key _phone = ValueKey<String>('settings.contactPhone');

/// A trusted contact's number, typed the way people write one (B19). The
/// server takes only a number with its country's code and the sheet sent what
/// was typed, so 0803… was refused, with the reason behind the sheet.
void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  Future<TestApp> onSheet(
    WidgetTester tester, {
    String country = 'NG',
    double textScale = 1,
  }) async {
    final app = await TestApp.pump(tester, textScale: textScale);
    final me = app.behavior.currentUserId;
    app.database.users[me] = app.database.users[me]!.copyWith(
      countryCode: country,
    );
    await signInThroughUi(tester);
    app.container.read(routerProvider).go(AppRoutes.customerSettings);
    await settle(tester);
    final add = find.text(l10n.settingsAddContact);
    await tester.scrollUntilVisible(add, 200);
    await settle(tester);
    await tester.tap(add);
    await settle(tester);
    expect(find.byType(AddContactSheet), findsOneWidget);
    return app;
  }

  Finder nameField() => find.descendant(
    of: find.widgetWithText(STextField, l10n.settingsContactName),
    matching: find.byType(TextField),
  );

  Future<void> add(WidgetTester tester) async {
    final button = find.descendant(
      of: find.byType(AddContactSheet),
      matching: find.byType(SButton),
    );
    await tester.ensureVisible(button);
    await settle(tester);
    await tester.tap(button);
    await settle(tester);
  }

  List<String> saved(TestApp app) => <String>[
    for (final c in app.database.trustedContacts[app.behavior.currentUserId]!)
      c.phoneE164,
  ];

  testWidgets('a local number takes the code of the account country', (
    tester,
  ) async {
    for (final (String country, String typed, String e164) in const [
      ('NG', '0803 123 4567', '+2348031234567'),
      ('RW', '078 812 3456', '+250788123456'),
    ]) {
      final app = await onSheet(tester, country: country);
      await tester.enterText(nameField(), 'Bola');
      await tester.enterText(find.byKey(_phone), typed);
      await add(tester);
      expect(saved(app).last, e164);
      expect(find.byType(AddContactSheet), findsNothing);
      await app.dispose(tester);
    }
  });

  testWidgets('a contact abroad: another code from the list, or a number '
      'typed with its own', (tester) async {
    final app = await onSheet(tester);
    await tester.tap(find.byType(DropdownMenu<SDialCode>));
    await settle(tester);
    await tester.tap(find.text('GH +233').last);
    await settle(tester);
    await tester.enterText(nameField(), 'Esi');
    await tester.enterText(find.byKey(_phone), '024 123 4567');
    await add(tester);
    expect(saved(app).last, '+233241234567');

    await tester.tap(find.text(l10n.settingsAddContact));
    await settle(tester);
    await tester.enterText(nameField(), 'Tayo');
    await tester.enterText(find.byKey(_phone), '+44 7700 900123');
    await add(tester);
    expect(saved(app).last, '+447700900123');
    await app.dispose(tester);
  });

  testWidgets('what is missing or wrong is said on the sheet, and nothing is '
      'sent', (tester) async {
    final app = await onSheet(tester);
    final before = saved(app);
    await add(tester);
    expect(find.text(l10n.settingsContactNameMissing), findsOneWidget);
    expect(find.text(l10n.contactPhoneInvalid), findsOneWidget);

    await tester.enterText(nameField(), 'Bola');
    await tester.enterText(find.byKey(_phone), '0803');
    await settle(tester);
    expect(find.text(l10n.settingsContactNameMissing), findsNothing);
    expect(find.text(l10n.contactPhoneInvalid), findsNothing);
    await add(tester);
    expect(find.text(l10n.contactPhoneInvalid), findsOneWidget);
    expect(saved(app), before);
    await app.dispose(tester);
  });

  testWidgets('the sheet works at the largest text', (tester) async {
    final app = await onSheet(tester, textScale: 2);
    await tester.enterText(nameField(), 'Bola');
    await tester.ensureVisible(find.byKey(_phone));
    await tester.enterText(find.byKey(_phone), '0803 123 4567');
    await add(tester);
    expect(tester.takeException(), isNull);
    expect(saved(app).last, '+2348031234567');
    await app.dispose(tester);
  });
}
