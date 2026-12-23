import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// The server refuses an amount of nothing and a text that is too long, and
/// its answer names no field: the form has to keep both from being sent.
void main() {
  Future<TestApp> form(WidgetTester tester, String categoryId) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        homePlaceProvider.overrideWith(
          (ref) async => const HomePlace(
            id: 'home',
            label: 'Opebi Road',
            point: GeoPoint(latitude: 6.59, longitude: 3.36),
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    unawaited(
      app.container
          .read(routerProvider)
          .push(
            Uri(
              path: AppRoutes.customerRequestsNew,
              // A landmark handed over opens "More details".
              queryParameters: <String, String>{
                'categoryId': categoryId,
                'description': 'Take the parcel to the bus stop',
                'landmark': 'By the bank',
              },
            ).toString(),
          ),
    );
    await settle(tester);
    return app;
  }

  for (final label in <String>[
    l10n.createBudgetLabel,
    l10n.createItemFloatLabel,
    l10n.createDeclaredValueLabel,
  ]) {
    testWidgets('a zero in "$label" is no amount', (tester) async {
      final app = await form(tester, 'parcel_delivery');
      final before = app.database.requests.length;
      await enterInto(tester, label, '0');
      await tapOn(tester, find.text(l10n.createPublish));
      await settle(tester, timeout: const Duration(seconds: 5));

      expect(app.database.requests.length, before + 1);
      final posted = app.database.requests.values.last;
      expect(posted.status, JobStatus.published);
      expect(posted.preferredPrice, isNull);
      expect(posted.itemFloat, isNull);
      expect(posted.declaredValue, isNull);
      await app.dispose(tester);
    });
  }

  testWidgets('an amount that is typed is sent', (tester) async {
    final app = await form(tester, 'parcel_delivery');
    await enterInto(tester, l10n.createItemFloatLabel, '500');
    await tapOn(tester, find.text(l10n.createPublish));
    await settle(tester, timeout: const Duration(seconds: 5));
    final posted = app.database.requests.values.last;
    expect(posted.itemFloat, const Money(50000, 'NGN'));
    await app.dispose(tester);
  });

  testWidgets('no text can be longer than the server takes', (tester) async {
    final app = await form(tester, 'custom');
    for (final (String label, int limit) in <(String, int)>[
      (l10n.createCustomCategoryLabel, 80),
      (l10n.createDescriptionLabel, 2000),
      (l10n.createPickupLabel, 200),
      (l10n.createDestinationLabel, 200),
      (l10n.createLandmarkLabel, 300),
    ]) {
      await enterInto(tester, label, 'a' * (limit + 1));
      final field = tester.widget<STextField>(
        find.ancestor(of: find.text(label), matching: find.byType(STextField)),
      );
      expect(field.controller!.text.length, limit, reason: label);
    }
    await app.dispose(tester);
  });
}
