import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

import '../support/drive.dart';
import '../support/harness.dart';

/// A one-pixel PNG.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNQaHD4DwADhAHg'
  'G0PjMwAAAABJRU5ErkJggg==',
);

/// Finding 25: the customer's photos were loaded and drawn on no page.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const good = 'user-chidi/good.jpg';
  const gone = 'user-chidi/gone.jpg';

  Finder photo(int number) =>
      find.byKey(ValueKey<String>('request.photo.$number'));

  Future<TestApp> withPhotos(WidgetTester tester, String requestId) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        requestPhotoProvider.overrideWith(
          (ref, path) => path == good
              ? _png
              : throw const AppError(ErrorCodes.permissionDenied),
        ),
      ],
    );
    app.database.requests[requestId] = app.database.requests[requestId]!
        .copyWith(mediaPaths: const <String>[good, gone]);
    await signInThroughUi(tester);
    return app;
  }

  /// Both are there; the first opens full screen, and the one that could not
  /// be loaded is a box that does nothing.
  Future<void> checkPhotos(WidgetTester tester) async {
    await reveal(tester, photo(1));
    expect(
      tester.getSemantics(find.bySemanticsLabel(l10n.requestPhotoOpen(1))),
      isSemantics(isButton: true, hasTapAction: true),
    );
    expect(photo(2), findsOneWidget);
    expect(tester.widget<InkWell>(photo(2)).onTap, isNull);
    await tapOn(tester, photo(1));
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsNothing);
  }

  testWidgets('the customer sees them on their request', (tester) async {
    final app = await withPhotos(tester, 'req-2');
    await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
    await checkPhotos(tester);
    await app.dispose(tester);
  });

  testWidgets('a provider sees them before the offer and on the job', (
    tester,
  ) async {
    final app = await withPhotos(tester, 'req-feed-1');
    app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
      mediaPaths: const <String>[good, gone],
    );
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
        of: find.text(app.database.requests['req-feed-1']!.description),
        matching: find.byType(JobCard),
      ),
    );
    await checkPhotos(tester);

    await goTo(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
    await checkPhotos(tester);
    await app.dispose(tester);
  });
}
