import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

/// Finding 30: the form promised to widen the search, which nothing does.
/// Publishing alerts the providers who serve the area.
void main() {
  testWidgets('with nobody online the form says what publishing does', (
    tester,
  ) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        homePlaceProvider.overrideWith(
          (ref) async => const HomePlace(
            id: 'home',
            label: 'Opebi Road',
            point: GeoPoint(latitude: 6.6, longitude: 3.35),
          ),
        ),
        nearbyProvidersProvider.overrideWith(
          (ref, at) async => const NearbyProviders(
            total: 0,
            radiusMeters: 5000,
            areas: <NearbyArea>[],
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    await goTo(
      tester,
      app,
      '${AppRoutes.customerRequestsNew}?categoryId=errands_delivery',
    );
    final line = find.byKey(const ValueKey<String>('create.nearby'));
    await reveal(tester, line);
    expect(
      tester.widget<Text>(line).data,
      'No providers online near you right now. Publish, and we will alert the '
      'providers who serve your area.',
    );
    await app.dispose(tester);
  });
}
