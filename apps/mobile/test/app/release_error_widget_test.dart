import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/release_error_widget.dart';

void main() {
  testWidgets('shown above the app, with nothing around it, it still reads', (
    tester,
  ) async {
    await tester.pumpWidget(const ReleaseErrorWidget());
    expect(tester.takeException(), isNull);
    expect(find.text(ReleaseErrorWidget.fallback), findsOneWidget);
  });

  testWidgets('inside the app it says the localized sentence, no details', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ReleaseErrorWidget()),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l10n.errUnknown), findsOneWidget);
    expect(find.byType(ReleaseErrorWidget), findsOneWidget);
  });
}
