import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/job_alerts.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// A phone whose location can be switched on and off.
class _Phone implements DeviceLocation {
  LocationReading reading = const LocationReading.missing('location_off');
  LocationAccess access = LocationAccess.serviceOff;
  bool askable = false;
  int readings = 0;
  final List<String> opened = <String>[];

  void switchOn() {
    reading = const LocationReading.fix(
      GeoPoint(latitude: 5.52, longitude: 5.75),
    );
    access = LocationAccess.granted;
  }

  @override
  Future<bool> canAsk() async => askable;

  @override
  Future<LocationAccess> ensureAccess() async => access;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async {
    readings++;
    return reading;
  }

  @override
  Future<bool> openSettings() async {
    opened.add('app');
    return true;
  }

  @override
  Future<bool> openLocationSettings() async {
    opened.add('location');
    return true;
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What stops jobs from reaching a provider on their own phone, and says so.
void main() {
  final noPosition = find.byKey(const ValueKey<String>('feed.noPosition'));

  Future<TestApp> atWork(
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
    await goTo(tester, app, AppRoutes.providerFeed);
    return app;
  }

  Future<void> goOnline(WidgetTester tester) =>
      tapOn(tester, find.text(l10n.providerOfflineNow));

  Future<void> leaveAndComeBack(WidgetTester tester) async {
    for (final state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
  }

  // V9: without a position the server looks around the centre of the area
  // the provider chose, and the page said only "You are online".
  testWidgets('location switched off is said, and forgotten once it is on', (
    tester,
  ) async {
    final phone = _Phone();
    final app = await atWork(
      tester,
      overrides: <Override>[deviceLocationProvider.overrideWithValue(phone)],
    );
    // Offline: alerts still come, by the area and not by the position.
    expect(find.text(l10n.feedOfflineNote), findsOneWidget);
    expect(noPosition, findsNothing);

    await goOnline(tester);
    expect(find.text(l10n.feedOfflineNote), findsNothing);
    expect(find.text(l10n.feedLocationOff), findsOneWidget);

    await tapOn(tester, find.text(l10n.mapTurnOnLocation));
    expect(phone.opened, <String>['location']);
    expect(noPosition, findsOneWidget);

    phone.switchOn();
    await leaveAndComeBack(tester);
    expect(noPosition, findsNothing);
    expect(app.database.reportedPositions, isNotEmpty);
    await app.dispose(tester);
  });

  testWidgets('a refused permission leads to the settings of the app', (
    tester,
  ) async {
    final phone = _Phone()
      ..reading = const LocationReading.missing('location_denied')
      ..access = LocationAccess.blocked;
    final app = await atWork(
      tester,
      overrides: <Override>[deviceLocationProvider.overrideWithValue(phone)],
    );
    await goOnline(tester);
    await tapOn(tester, find.text(l10n.mapTurnOnLocation));
    expect(phone.opened, <String>['app']);
    await app.dispose(tester);
  });

  // The phone's own question closing is a resume like any other: reading the
  // position then would ask again at once.
  testWidgets('a phone that can still ask is not made to ask on return', (
    tester,
  ) async {
    final phone = _Phone()
      ..reading = const LocationReading.missing('location_denied')
      ..askable = true;
    final app = await atWork(
      tester,
      overrides: <Override>[deviceLocationProvider.overrideWithValue(phone)],
    );
    await goOnline(tester);
    final before = phone.readings;
    await leaveAndComeBack(tester);
    expect(phone.readings, before);
    await app.dispose(tester);
  });

  testWidgets('one missed fix is not news once the server has a position', (
    tester,
  ) async {
    final phone = _Phone()..switchOn();
    final app = await atWork(
      tester,
      overrides: <Override>[deviceLocationProvider.overrideWithValue(phone)],
    );
    await goOnline(tester);
    expect(noPosition, findsNothing);
    phone.reading = const LocationReading.missing('location_unavailable');
    await tester.pump(const Duration(seconds: 45));
    await settle(tester);
    expect(phone.readings, greaterThan(1));
    expect(noPosition, findsNothing);
    // Switched off is news: no other position will come.
    phone.reading = const LocationReading.missing('location_off');
    await tester.pump(const Duration(seconds: 45));
    await settle(tester);
    expect(noPosition, findsOneWidget);
    await app.dispose(tester);
  });

  // V12: the phone asks once, right after sign in, and a refusal was never
  // mentioned again.
  testWidgets('notifications refused on the phone are said on both pages', (
    tester,
  ) async {
    bool? allowed = false;
    final phone = _Phone()..switchOn();
    final app = await atWork(
      tester,
      overrides: <Override>[
        deviceLocationProvider.overrideWithValue(phone),
        phoneNotificationsReaderProvider.overrideWithValue(() async => allowed),
      ],
    );
    expect(find.text(l10n.feedAlertsOff), findsOneWidget);
    await tapOn(tester, find.text(l10n.addressOpenSettings));
    expect(phone.opened, <String>['app']);

    await goTo(tester, app, AppRoutes.customerSettings);
    final row = find.byKey(const ValueKey<String>('settings.phoneAlertsOff'));
    await tapOn(tester, row);
    expect(phone.opened, <String>['app', 'app']);

    allowed = true;
    await leaveAndComeBack(tester);
    expect(row, findsNothing);
    await goTo(tester, app, AppRoutes.providerFeed);
    expect(find.text(l10n.feedAlertsOff), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a phone that cannot tell says nothing', (tester) async {
    final app = await atWork(tester);
    expect(find.text(l10n.feedAlertsOff), findsNothing);
    await app.dispose(tester);
  });

  // The first thing somebody sees once they are approved is an empty list,
  // which gave no reason to keep the app.
  group('an empty list says that an errand will sound', () {
    Future<TestApp> nothingNearby(WidgetTester tester, bool? allowed) async {
      final app = await atWork(
        tester,
        overrides: <Override>[
          nearbyRequestsProvider.overrideWith(
            (ref) => Stream<List<JobRequest>>.value(const <JobRequest>[]),
          ),
          phoneNotificationsReaderProvider.overrideWithValue(
            () async => allowed,
          ),
        ],
      );
      await reveal(tester, find.text(l10n.feedNearbyEmpty));
      return app;
    }

    testWidgets('to a verified provider whose phone lets it', (tester) async {
      final app = await nothingNearby(tester, true);
      expect(find.text(l10n.feedAlertsOn), findsOneWidget);
      await app.dispose(tester);
    });

    for (final allowed in <bool?>[false, null]) {
      testWidgets('not when the phone says $allowed', (tester) async {
        final app = await nothingNearby(tester, allowed);
        expect(find.text(l10n.feedAlertsOn), findsNothing);
        await app.dispose(tester);
      });
    }

    testWidgets('not when push is switched off in Settings', (tester) async {
      final app = await nothingNearby(tester, true);
      final me = app.behavior.currentUserId;
      app.database.notificationPrefs[me] = const NotificationPreferences(
        push: false,
        sms: true,
        email: true,
        marketing: false,
      );
      app.container.invalidate(notificationPrefsProvider);
      await settle(tester);
      expect(find.text(l10n.feedAlertsOn), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('not to somebody who is not verified any more', (tester) async {
      final app = await nothingNearby(tester, true);
      final me = app.behavior.currentUserId;
      app.database.users[me] = app.database.users[me]!.copyWith(
        providerVerification: VerificationStatus.rejected,
      );
      app.container.invalidate(providerHomeProvider);
      await settle(tester);
      expect(find.text(l10n.feedAlertsOn), findsNothing);
      await app.dispose(tester);
    });
  });
}
