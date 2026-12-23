import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/dialler.dart';
import 'package:suskii_mobile/app/external_links.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// What the provider's job page tells them once the customer has paid.
void main() {
  const job = 'req-p1';

  Future<TestApp> signedIn(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: overrides,
    );
    await signInThroughUi(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    return app;
  }

  // Finding 26: the address was plain words.
  testWidgets('the pickup and the drop-off open the way there', (tester) async {
    final urls = <String>[];
    final app = await signedIn(
      tester,
      overrides: <Override>[
        externalUrlProvider.overrideWithValue((url) async {
          urls.add(url);
          return true;
        }),
      ],
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(job));
    for (final label in <String>[
      l10n.detailPickupLabel,
      l10n.detailDestinationLabel,
    ]) {
      await tapOn(
        tester,
        find.bySemanticsLabel('$label: ${l10n.openInGoogleMaps}'),
      );
    }
    expect(urls, <String>[
      'https://www.google.com/maps/dir/?api=1&destination=6.447800,3.473100',
      'https://www.google.com/maps/dir/?api=1&destination=6.437900,3.444200',
    ]);
    await app.dispose(tester);
  });

  testWidgets('a drop-off given in words alone has no way to open', (
    tester,
  ) async {
    final app = await signedIn(tester);
    app.database.requests[job] = app.database.requests[job]!.copyWith(
      destination: const PlaceRef(label: 'The blue gate'),
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(job));
    await reveal(tester, find.text('The blue gate'));
    expect(
      find.text(l10n.openInGoogleMaps, skipOffstage: false),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  // Finding 27: what a business typed for the provider reached nobody.
  testWidgets('a business says who to ask for, and what to quote', (
    tester,
  ) async {
    final called = <String>[];
    final app = await signedIn(
      tester,
      overrides: <Override>[
        diallerProvider.overrideWithValue((number) async {
          called.add(number);
          return true;
        }),
      ],
    );
    app.database.requestBusinessDetails[job] = const RequestBusinessDetails(
      organizationId: 'org-1',
      onsiteContactName: 'Front desk',
      onsiteContactPhone: '+234 800 000 0000',
      poReference: 'PO-77',
      costCenter: 'Facilities',
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(job));
    await reveal(tester, find.text(l10n.jobAskFor('Front desk')));
    expect(find.text('PO-77'), findsOneWidget);
    expect(find.text('Facilities'), findsOneWidget);
    await tapOn(tester, find.text(l10n.jobCallNumber('+234 800 000 0000')));
    expect(called, <String>['+234 800 000 0000']);
    await app.dispose(tester);
  });

  testWidgets('and nothing is said of what was left out', (tester) async {
    final app = await signedIn(tester);
    app.database.requestBusinessDetails[job] = const RequestBusinessDetails(
      organizationId: 'org-1',
      costCenter: '  ',
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(job));
    await reveal(tester, find.text(l10n.detailUrgencyLabel));
    for (final label in <String>[
      l10n.detailOnsiteContactLabel,
      l10n.detailPoLabel,
      l10n.detailCostCenterLabel,
    ]) {
      expect(find.text(label, skipOffstage: false), findsNothing);
    }
    await app.dispose(tester);
  });
}
