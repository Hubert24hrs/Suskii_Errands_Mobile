import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

const ValueKey<String> _note = ValueKey<String>('settings.trustedNote');

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  Future<TestApp> onSettings(WidgetTester tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    app.container.read(routerProvider).go(AppRoutes.customerSettings);
    await settle(tester);
    await tester.scrollUntilVisible(find.byKey(_note), 200);
    await settle(tester);
    return app;
  }

  // Contacts saved when the screen said they would be alerted on SOS are
  // the ones who most need telling that nothing messages them.
  testWidgets('with a contact saved, Settings says Suskii does not message '
      'trusted contacts', (tester) async {
    final app = await onSettings(tester);
    expect(app.database.trustedContacts['user-ada'], isNotEmpty);
    expect(
      tester.widget<Text>(find.byKey(_note)).data,
      l10n.settingsTrustedNote,
    );
    expect(find.byTooltip(l10n.actionRemove), findsWidgets);
    expect(find.text(l10n.settingsTrustedEmpty), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('with none saved, it says so as well as the note', (
    tester,
  ) async {
    final app = await onSettings(tester);
    app.database.trustedContacts['user-ada'] = <TrustedContact>[];
    app.container.invalidate(trustedContactsProvider);
    await settle(tester);
    expect(find.byKey(_note), findsOneWidget);
    expect(find.text(l10n.settingsTrustedEmpty), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('adding a contact shows the note too', (tester) async {
    final app = await onSettings(tester);
    await tester.scrollUntilVisible(find.text(l10n.settingsAddContact), 200);
    await tester.tap(find.text(l10n.settingsAddContact));
    await settle(tester);
    // The page's line and the sheet's.
    expect(find.text(l10n.settingsTrustedNote), findsNWidgets(2));
    await app.dispose(tester);
  });
}
