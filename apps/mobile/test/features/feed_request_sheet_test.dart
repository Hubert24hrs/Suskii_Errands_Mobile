import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/external_links.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// What a provider learns about an errand before they name a price.
void main() {
  /// Offered to the signed-in provider: from VI to Lekki, the drop-off by
  /// name only.
  const errand = 'req-feed-1';
  final area = find.text(l10n.feedSeeArea);

  /// Opens the errand from the feed; [change] is how it was posted.
  Future<(TestApp, List<String>)> open(
    WidgetTester tester, {
    JobRequest Function(JobRequest)? change,
    bool opens = true,
    List<Override> overrides = const <Override>[],
  }) async {
    final urls = <String>[];
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        externalUrlProvider.overrideWithValue((url) async {
          urls.add(url);
          return opens;
        }),
        ...overrides,
      ],
    );
    final posted = app.database.requests[errand]!;
    app.database.requests[errand] = change?.call(posted) ?? posted;
    await signInThroughUi(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerFeed);
    await tapOn(
      tester,
      find.ancestor(
        of: find.text(posted.description),
        matching: find.byType(JobCard),
      ),
    );
    return (app, urls);
  }

  // Finding 23: the pickup line was empty, so a provider named a price
  // without being told where the errand is.
  testWidgets('the area of the pickup opens on a map, and no more is said', (
    tester,
  ) async {
    final (app, urls) = await open(tester);
    expect(area, findsOneWidget);
    expect(find.text(l10n.feedAreaNote), findsOneWidget);
    // The names of the places come with the payment.
    expect(find.textContaining('Adeola'), findsNothing);
    expect(find.textContaining('Lekki Phase 1'), findsNothing);
    expect(find.text(l10n.feedIncludesDropOff), findsWidgets);

    await tapOn(tester, area);
    final exact = app.database.requests[errand]!.pickup.point!;
    String near(double degrees) =>
        ((degrees * 100).round() / 100).toStringAsFixed(6);
    expect(urls, <String>[
      'https://www.google.com/maps/search/?api=1&query='
          '${near(exact.latitude)},${near(exact.longitude)}',
    ]);
    expect(find.text(l10n.mapOpenFailed), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a drop-off with a point has its own map, and a phone that '
      'opens none says so', (tester) async {
    final (app, urls) = await open(
      tester,
      opens: false,
      change: (r) => r.copyWith(
        destination: const PlaceRef(
          label: 'Lekki Phase 1',
          point: GeoPoint(latitude: 6.4478, longitude: 3.4731),
        ),
      ),
    );
    expect(area, findsNWidgets(2));
    await reveal(tester, area.last);
    await tester.tap(area.last);
    await settle(tester);
    expect(urls.single, endsWith('query=6.450000,3.470000'));
    expect(find.text(l10n.mapOpenFailed), findsOneWidget);
    await app.dispose(tester);
  });

  // Finding 24: the goods money was first seen after the offer was accepted.
  for (final (minor, says) in <(int?, bool)>[
    (null, false),
    (0, false),
    (1250000, true),
  ]) {
    testWidgets('goods money of $minor is ${says ? '' : 'not '}said before '
        'the offer', (tester) async {
      final goods = minor == null ? null : Money(minor, 'NGN');
      final (app, _) = await open(
        tester,
        change: (r) => r.copyWith(itemFloat: goods),
      );
      expect(
        find.textContaining('Goods to buy'),
        says ? findsOneWidget : findsNothing,
      );
      if (goods != null && says) {
        expect(
          find.text(l10n.feedGoodsMoney(goods.format())),
          findsOneWidget,
        );
      }
      await app.dispose(tester);
    });
  }

  test('coordinates are written out whole', () {
    expect(
      mapPlaceUrl(const GeoPoint(latitude: -0.0000004, longitude: 30.0619)),
      endsWith('query=-0.000000,30.061900'),
    );
  });
}
