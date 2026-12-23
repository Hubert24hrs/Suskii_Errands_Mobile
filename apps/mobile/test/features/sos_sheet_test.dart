import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/dialler.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/app/trip_map.dart';
import 'package:suskii_mobile/features/customer/sos_sheet.dart';

import '../support/harness.dart';

/// The mock bootstrap as a backend that sends [flags] and whose country pack
/// lists [numbers]; either left null keeps the mock's own.
class _Boot implements BootstrapRepository {
  _Boot(this.inner, {this.flags, this.numbers});

  final BootstrapRepository inner;
  final Map<String, bool>? flags;
  final List<EmergencyNumber>? numbers;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    final boot = await inner.getBootstrap(countryCode: countryCode);
    return boot.copyWith(
      featureFlags: flags ?? boot.featureFlags,
      countryPack: numbers == null
          ? boot.countryPack
          : boot.countryPack.copyWith(emergencyNumbers: numbers!),
    );
  }

  @override
  Stream<AppNotification> watchNotifications() => inner.watchNotifications();
}

Override _boot({Map<String, bool>? flags, List<EmergencyNumber>? numbers}) =>
    bootstrapRepositoryProvider.overrideWith(
      (ref) => _Boot(
        MockBootstrapRepository(
          ref.watch(mockDatabaseProvider),
          ref.watch(mockBehaviorProvider),
        ),
        flags: flags,
        numbers: numbers,
      ),
    );

/// Location as the sheet sees it: [point] where the app already has
/// permission, null where it has not, and no answer at all unless
/// [answers]. Counts every way of asking for permission, which the SOS flow
/// must never use.
class _Location implements DeviceLocation {
  _Location({this.point, this.answers = true});

  final GeoPoint? point;
  final bool answers;
  int reads = 0;
  int prompts = 0;

  @override
  Future<GeoPoint?> positionForAlert({
    Duration wait = const Duration(seconds: 4),
    Duration maxAge = const Duration(minutes: 5),
  }) {
    reads++;
    return answers
        ? Future<GeoPoint?>.value(point)
        : Completer<GeoPoint?>().future;
  }

  @override
  Future<LocationAccess> ensureAccess() async {
    prompts++;
    return LocationAccess.denied;
  }

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async {
    prompts++;
    return const LocationReading.missing('location_denied');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

enum _Watch { answers, silent, fails }

/// The mock's safety repository with what a real network can do to it:
/// sends that fail or never answer, sends that reach the server only after
/// the app stopped waiting ([lose], then [land]), a status that never comes
/// or cannot be read. Records every send.
class _Safety implements SafetyRepository {
  _Safety(this.inner);

  final SafetyRepository inner;
  int failures = 0;
  bool hang = false;
  bool lose = false;
  _Watch watch = _Watch.answers;
  final List<({String key, GeoPoint? location})> sends =
      <({String key, GeoPoint? location})>[];
  final List<Future<SosAlert> Function()> _lost =
      <Future<SosAlert> Function()>[];

  /// The sends [lose] held back reach the server now; their answers never
  /// reach the app.
  Future<void> land() async {
    final lost = List<Future<SosAlert> Function()>.of(_lost);
    _lost.clear();
    for (final send in lost) {
      await send();
    }
  }

  @override
  Future<SosAlert> triggerSos({
    required String jobId,
    required String idempotencyKey,
    GeoPoint? location,
  }) {
    sends.add((key: idempotencyKey, location: location));
    if (lose) {
      _lost.add(
        () => inner.triggerSos(
          jobId: jobId,
          idempotencyKey: idempotencyKey,
          location: location,
        ),
      );
      return Completer<SosAlert>().future;
    }
    if (hang) return Completer<SosAlert>().future;
    if (failures > 0) {
      failures--;
      return Future<SosAlert>.error(const AppError(ErrorCodes.network));
    }
    return inner.triggerSos(
      jobId: jobId,
      idempotencyKey: idempotencyKey,
      location: location,
    );
  }

  @override
  Stream<SosAlert?> watchActiveSos(String jobId) => switch (watch) {
    _Watch.answers => inner.watchActiveSos(jobId),
    _Watch.silent => StreamController<SosAlert?>().stream,
    _Watch.fails => Stream<SosAlert?>.error(const AppError(ErrorCodes.network)),
  };

  @override
  Future<TripShare> createTripShareLink(
    String jobId, {
    required String idempotencyKey,
  }) => inner.createTripShareLink(jobId, idempotencyKey: idempotencyKey);

  @override
  Future<void> stopTripShare(String shareId) => inner.stopTripShare(shareId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A job the mock has under way (the provider is en route). The mock refuses
/// SOS outside the states in which the app shows the button; the server
/// accepts one from a participant in any state.
const String _job = 'req-2';
const String _customer = 'user-ada';
const String _provider = 'provider-musa';

const ValueKey<String> _send = ValueKey<String>('sos.send');
const ValueKey<String> _sendFailed = ValueKey<String>('sos.sendFailed');
const ValueKey<String> _dialFailed = ValueKey<String>('sos.dialFailed');

const GeoPoint _lagos = GeoPoint(latitude: 6.45, longitude: 3.39);

/// Rwanda's pack: five numbers, one with the longest label there is.
const List<EmergencyNumber> _rwanda = <EmergencyNumber>[
  EmergencyNumber(labelKey: 'emergencyGeneral', number: '112'),
  EmergencyNumber(labelKey: 'emergencyAmbulance', number: '912'),
  EmergencyNumber(labelKey: 'emergencyFire', number: '111'),
  EmergencyNumber(labelKey: 'emergencyGbv', number: '3512'),
  EmergencyNumber(labelKey: 'emergencyChildHelpline', number: '116'),
];

/// The sheet over a bare page, on the mock with no latency.
class _Sheet {
  _Sheet(this.db, this.safety, this.location, this.dialled);

  final MockDatabase db;
  final _Safety safety;
  final _Location location;
  final List<String> dialled;

  SosAlert? get stored =>
      db.sosAlerts[MockDatabase.sosAlertKey(_job, _customer)];
}

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  Future<_Sheet> pumpSheet(
    WidgetTester tester, {
    List<EmergencyNumber>? numbers,
    _Location? location,
    bool dialOpens = true,
    double textScale = 1,
    Size size = kPhoneSize,
    void Function(MockDatabase db)? seed,
    void Function(_Safety safety)? network,
  }) async {
    await loadAppFonts();
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = MockDatabase();
    seed?.call(db);
    final behavior = MockBehavior(latency: Duration.zero);
    final safety = _Safety(MockSafetyRepository(db, behavior));
    network?.call(safety);
    final here = location ?? _Location();
    final dialled = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bootstrapProvider.overrideWith((ref) async {
            final boot = await MockBootstrapRepository(
              db,
              behavior,
            ).getBootstrap();
            return numbers == null
                ? boot
                : boot.copyWith(
                    countryPack: boot.countryPack.copyWith(
                      emergencyNumbers: numbers,
                    ),
                  );
          }),
          safetyRepositoryProvider.overrideWithValue(safety),
          deviceLocationProvider.overrideWithValue(here),
          diallerProvider.overrideWithValue((String number) async {
            dialled.add(number);
            return dialOpens;
          }),
        ],
        child: MaterialApp(
          theme: SAppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => Center(
                child: TextButton(
                  onPressed: () =>
                      showSosSheet(context, _job, canShareTrip: true),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('open'));
    await settle(tester);
    return _Sheet(db, safety, here, dialled);
  }

  /// Unmounts and lets every timer left (provider retries) run out.
  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
  }

  /// Delivers the sends held back to the server, pumping while the mock
  /// answers, as the fake clock needs.
  Future<void> landed(WidgetTester tester, _Sheet sheet) async {
    final landing = sheet.safety.land();
    await settle(tester);
    await landing;
  }

  Future<void> tapSend(WidgetTester tester) async {
    await tester.tap(find.byKey(_send));
    await settle(tester);
  }

  void expectNumbersAndSend() {
    expect(find.text(l10n.sosCallFirst), findsOneWidget);
    expect(find.text('112'), findsOneWidget);
    expect(find.byKey(_send), findsOneWidget);
  }

  Future<TestApp> onTracking(
    WidgetTester tester, {
    String job = _job,
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      overrides: [
        deviceLocationProvider.overrideWithValue(_Location()),
        ...overrides,
      ],
    );
    await signInThroughUi(tester);
    app.container
        .read(routerProvider)
        .go(
          AppRoutes.customerRequestTrackPath(job),
          extra: const InAppLaunch(),
        );
    await settle(tester);
    expect(tester.takeException(), isNull);
    return app;
  }

  Future<void> openSos(WidgetTester tester) async {
    await tester.tap(find.byTooltip(l10n.sosButton).last);
    await settle(tester);
  }

  Future<void> send(WidgetTester tester) async {
    await tester.tap(find.text(l10n.sosSend));
    await settle(tester);
  }

  group('the SOS sheet says only what an alert does', () {
    testWidgets('before sending: call first, the number, who is alerted', (
      tester,
    ) async {
      final app = await onTracking(tester);
      await openSos(tester);
      expect(find.text(l10n.sosCallFirst), findsOneWidget);
      expect(find.text(l10n.sosEmergencyNumbers), findsOneWidget);
      expect(find.text('112'), findsOneWidget);
      expect(find.text(l10n.sosConfirmBody), findsOneWidget);
      expect(find.text(l10n.sosSend), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('after sending: the alert is confirmed, the number stays and '
        'the person is told to contact their trusted contacts themselves', (
      tester,
    ) async {
      final app = await onTracking(tester);
      await openSos(tester);
      await send(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.text(l10n.sosActiveBody), findsOneWidget);
      expect(find.text('112'), findsOneWidget);
      expect(find.text(l10n.sosContactsYourself), findsOneWidget);
      // Send stays, with what a second press does.
      expect(find.text(l10n.sosSend), findsOneWidget);
      expect(find.text(l10n.sosSendAgainHint), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('a country whose pack lists no number shows no empty list', (
      tester,
    ) async {
      final app = await onTracking(
        tester,
        overrides: [_boot(numbers: const <EmergencyNumber>[])],
      );
      await openSos(tester);
      expect(find.text(l10n.sosCallFirst), findsOneWidget);
      expect(find.text(l10n.sosEmergencyNumbers), findsNothing);
      expect(find.text(l10n.sosTapToCall), findsNothing);
      await send(tester);
      expect(find.text(l10n.sosActiveBody), findsOneWidget);
      expect(find.text(l10n.sosEmergencyNumbers), findsNothing);
      await app.dispose(tester);
    });

    test('the words say what happens, and nothing the app does not do', () {
      expect(l10n.sosCallFirst, contains('call the emergency services'));
      expect(l10n.sosConfirmBody, contains("Suskii's safety team"));
      expect(l10n.sosConfirmBody, contains('not an emergency service'));
      expect(
        l10n.sosConfirmBody,
        contains('does not message your trusted contacts'),
      );
      // A position goes only where the app already may read one, and it can
      // be a last known one, or a coarse one where only that is allowed.
      expect(l10n.sosConfirmBody, contains('already has permission'));
      for (final sentence in <String>[
        l10n.sosConfirmBody,
        l10n.sosLocationSent,
      ]) {
        expect(sentence, contains('a few minutes old or only approximate'));
      }
      expect(l10n.sosLocationSent, contains('tell them where you are'));
      // A tap opens the dialler; the person still presses call.
      expect(l10n.sosTapToCall, contains('dialler'));
      // What is known is that it was sent, not that anybody saw it.
      expect(l10n.sosActiveBody, contains('has been sent to'));
      expect(l10n.sosActiveBody, contains('call the emergency services now'));
      expect(l10n.sosSendFailed, contains('could not confirm'));
      expect(l10n.sosSendFailed, contains('call the emergency services'));
      expect(l10n.sosLocationNotSent, contains('was not sent'));
      // raise_sos joins an open alert and tells the desk nothing new.
      expect(l10n.sosSendAgainHint, contains('does not add a second'));
      for (final sentence in <String>[
        l10n.sosContactsYourself,
        l10n.settingsTrustedNote,
      ]) {
        expect(sentence, contains('does not message your trusted contacts'));
      }
      final said = <String>[
        l10n.sosTitle,
        l10n.sosCallFirst,
        l10n.sosConfirmBody,
        l10n.sosSend,
        l10n.sosSendFailed,
        l10n.sosActiveTitle,
        l10n.sosActiveBody,
        l10n.sosLocationSent,
        l10n.sosLocationNotSent,
        l10n.sosContactsYourself,
        l10n.sosSendAgainHint,
        l10n.settingsTrustedNote,
        l10n.settingsTrustedEmpty,
      ].join(' ').toLowerCase();
      for (final promise in <String>[
        'security partner',
        'live location',
        'were alerted',
        'has been alerted',
        'we alert',
        'trip share',
        'will call you',
        'nobody else',
      ]) {
        expect(said, isNot(contains(promise)), reason: promise);
      }
    });
  });

  // The sheet can be closed while the alert is on its way. When that then
  // failed nobody was told, and the person thought that help was coming.
  group('closed while the alert is on its way', () {
    Future<void> sendAndClose(WidgetTester tester) async {
      await tester.tap(find.byKey(_send));
      await tester.pump();
      Navigator.of(tester.element(find.byType(SosSheet))).pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SosSheet), findsNothing);
    }

    testWidgets('it opens again when the alert fails, with the way to send', (
      tester,
    ) async {
      final sheet = await pumpSheet(
        tester,
        network: (safety) => safety.hang = true,
      );
      await sendAndClose(tester);
      await tester.pump(const Duration(seconds: 21));
      await settle(tester);
      expect(find.byKey(_sendFailed), findsOneWidget);
      expectNumbersAndSend();
      sheet.safety.hang = false;
      await tapSend(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.byKey(_sendFailed), findsNothing);
      await end(tester);
    });

    testWidgets('over the page somebody has gone on to', (tester) async {
      final app = await onTracking(
        tester,
        overrides: [
          safetyRepositoryProvider.overrideWith(
            (ref) => _Safety(
              MockSafetyRepository(
                ref.watch(mockDatabaseProvider),
                ref.watch(mockBehaviorProvider),
              ),
            )..hang = true,
          ),
        ],
      );
      await openSos(tester);
      await sendAndClose(tester);
      app.container.read(routerProvider).go(AppRoutes.customerHome);
      await settle(tester);
      expect(find.byTooltip(l10n.sosButton), findsNothing);
      await tester.pump(const Duration(seconds: 21));
      await settle(tester);
      expect(find.byKey(_sendFailed), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('it stays closed when the alert was sent', (tester) async {
      // Five seconds go by for a position that does not come.
      final sheet = await pumpSheet(
        tester,
        location: _Location(answers: false),
      );
      await sendAndClose(tester);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      expect(sheet.stored?.status, SosStatus.active);
      expect(find.byType(SosSheet), findsNothing);
      await end(tester);
    });

    testWidgets('and shows the alert when that had arrived after all', (
      tester,
    ) async {
      final sheet = await pumpSheet(
        tester,
        network: (safety) => safety.lose = true,
      );
      await sendAndClose(tester);
      await landed(tester, sheet);
      await tester.pump(const Duration(seconds: 21));
      await settle(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.byKey(_sendFailed), findsNothing);
      await end(tester);
    });
  });

  group('every state keeps the numbers and the way to send', () {
    testWidgets('while the alert status is still loading', (tester) async {
      final sheet = await pumpSheet(
        tester,
        network: (safety) => safety.watch = _Watch.silent,
      );
      expectNumbersAndSend();
      await tapSend(tester);
      // The send answered: that is enough to say so.
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(sheet.safety.sends, hasLength(1));
      await end(tester);
    });

    testWidgets('when the alert status cannot be read', (tester) async {
      await pumpSheet(tester, network: (safety) => safety.watch = _Watch.fails);
      expectNumbersAndSend();
      expect(find.text(l10n.errNetwork), findsNothing);
      await tapSend(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      await end(tester);
    });

    testWidgets('a failed send says so on the sheet, keeps the numbers and '
        'Send, and a retry is the same intent', (tester) async {
      final sheet = await pumpSheet(
        tester,
        location: _Location(point: _lagos),
        network: (safety) => safety.failures = 1,
      );
      await tapSend(tester);
      expect(find.byKey(_sendFailed), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(_sendFailed)).data,
        l10n.sosSendFailed,
      );
      expectNumbersAndSend();
      await tapSend(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.byKey(_sendFailed), findsNothing);
      final sends = sheet.safety.sends;
      expect(sends, hasLength(2));
      // One key and one position for one intent: if the first attempt
      // reached the server after all, the retry returns that alert.
      expect(sends[1].key, sends[0].key);
      expect(sends[1].location, _lagos);
      expect(sheet.location.reads, 1);
      await end(tester);
    });

    testWidgets('a send that never answers ends in the same message', (
      tester,
    ) async {
      await pumpSheet(tester, network: (safety) => safety.hang = true);
      await tester.tap(find.byKey(_send));
      await tester.pump(const Duration(seconds: 19));
      expect(find.byKey(_sendFailed), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.byKey(_sendFailed), findsOneWidget);
      expectNumbersAndSend();
      await end(tester);
    });

    testWidgets('opened on an alert already open: the alert, the number and '
        'Send, which joins the open alert rather than adding one', (
      tester,
    ) async {
      final sheet = await pumpSheet(
        tester,
        seed: (db) =>
            db.sosAlerts[MockDatabase.sosAlertKey(_job, _customer)] = SosAlert(
              id: 'sos-open',
              jobId: _job,
              triggeredBy: _customer,
              status: SosStatus.active,
              createdAt: DateTime.utc(2026, 12, 20, 9),
            ),
      );
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.text('112'), findsOneWidget);
      expect(find.text(l10n.sosLocationNotSent), findsOneWidget);
      expect(find.text(l10n.sosSendAgainHint), findsOneWidget);
      await tapSend(tester);
      expect(sheet.safety.sends, hasLength(1));
      expect(sheet.stored!.id, 'sos-open');
      expect(
        sheet.db.sosAlerts.values.where((a) => a.status == SosStatus.active),
        hasLength(1),
      );
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.byKey(_sendFailed), findsNothing);
      await end(tester);
    });

    testWidgets("the other person's alert on the errand is not shown", (
      tester,
    ) async {
      await pumpSheet(
        tester,
        seed: (db) =>
            db.sosAlerts[MockDatabase.sosAlertKey(_job, _provider)] = SosAlert(
              id: 'sos-theirs',
              jobId: _job,
              triggeredBy: _provider,
              status: SosStatus.active,
              createdAt: DateTime.utc(2026, 12, 20, 9),
            ),
      );
      expect(find.text(l10n.sosActiveTitle), findsNothing);
      expectNumbersAndSend();
      await end(tester);
    });

    testWidgets('a send whose answer is lost but which reached the server: '
        'the alert shows once the status does, the deadline reports no '
        'failure, and the next press after closing is a new alert', (
      tester,
    ) async {
      final sheet = await pumpSheet(
        tester,
        network: (safety) => safety.lose = true,
      );
      await tester.tap(find.byKey(_send));
      await tester.pump(const Duration(seconds: 5));
      await landed(tester, sheet);
      await settle(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      final first = sheet.stored!.id;
      await tester.pump(const Duration(seconds: 16));
      await settle(tester);
      expect(find.byKey(_sendFailed), findsNothing);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      sheet.db.closeSosAlerts(_job);
      await settle(tester);
      expectNumbersAndSend();
      sheet.safety.lose = false;
      await tapSend(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(sheet.stored!.id, isNot(first));
      expect(sheet.stored!.status, SosStatus.active);
      final sends = sheet.safety.sends;
      expect(sends, hasLength(2));
      expect(sends[1].key, isNot(sends[0].key));
      await end(tester);
    });

    testWidgets('a send that reached the server after the deadline: the '
        'failure shown goes when the alert appears, and the next press after '
        'closing is a new alert', (tester) async {
      final sheet = await pumpSheet(
        tester,
        network: (safety) => safety.lose = true,
      );
      await tester.tap(find.byKey(_send));
      await tester.pump(const Duration(seconds: 21));
      await settle(tester);
      expect(find.byKey(_sendFailed), findsOneWidget);
      await landed(tester, sheet);
      await settle(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.byKey(_sendFailed), findsNothing);
      final first = sheet.stored!.id;
      sheet.db.closeSosAlerts(_job);
      await settle(tester);
      sheet.safety.lose = false;
      await tapSend(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(sheet.stored!.id, isNot(first));
      expect(sheet.stored!.status, SosStatus.active);
      final sends = sheet.safety.sends;
      expect(sends, hasLength(2));
      expect(sends[1].key, isNot(sends[0].key));
      await end(tester);
    });

    testWidgets('with the status unreadable, a retry that replays an alert '
        'staff have since closed sends again under a new key', (tester) async {
      final sheet = await pumpSheet(
        tester,
        network: (safety) => safety
          ..lose = true
          ..watch = _Watch.fails,
      );
      await tester.tap(find.byKey(_send));
      await tester.pump(const Duration(seconds: 21));
      await settle(tester);
      expect(find.byKey(_sendFailed), findsOneWidget);
      await landed(tester, sheet);
      final first = sheet.stored!.id;
      sheet.db.closeSosAlerts(_job);
      sheet.safety.lose = false;
      await tapSend(tester);
      final sends = sheet.safety.sends;
      expect(sends, hasLength(3));
      // The retry is the same intent, and its answer is the closed alert.
      expect(sends[1].key, sends[0].key);
      expect(sends[2].key, isNot(sends[0].key));
      expect(sheet.stored!.id, isNot(first));
      expect(sheet.stored!.status, SosStatus.active);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.byKey(_sendFailed), findsNothing);
      await end(tester);
    });

    testWidgets('after a success the key is spent: once staff close the '
        'alert, Send opens a new one', (tester) async {
      final sheet = await pumpSheet(tester);
      await tapSend(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      final first = sheet.stored!.id;
      sheet.db.closeSosAlerts(_job);
      await settle(tester);
      expectNumbersAndSend();
      await tapSend(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(sheet.stored!.id, isNot(first));
      expect(sheet.stored!.status, SosStatus.active);
      final sends = sheet.safety.sends;
      expect(sends, hasLength(2));
      expect(sends[1].key, isNot(sends[0].key));
      await end(tester);
    });
  });

  group('location goes only when the app already may read it', () {
    testWidgets('a position the app may read goes with the alert', (
      tester,
    ) async {
      final sheet = await pumpSheet(tester, location: _Location(point: _lagos));
      await tapSend(tester);
      expect(sheet.safety.sends.single.location, _lagos);
      expect(sheet.stored!.location, _lagos);
      expect(find.text(l10n.sosLocationSent), findsOneWidget);
      expect(sheet.location.prompts, 0);
      await end(tester);
    });

    testWidgets('without permission the alert goes at once, without one, and '
        'the sheet says so', (tester) async {
      final sheet = await pumpSheet(tester, location: _Location());
      await tapSend(tester);
      expect(sheet.safety.sends.single.location, isNull);
      expect(find.text(l10n.sosLocationNotSent), findsOneWidget);
      expect(find.text(l10n.sosLocationSent), findsNothing);
      expect(sheet.location.prompts, 0);
      await end(tester);
    });

    testWidgets('a position that does not come is not waited for past 5 s', (
      tester,
    ) async {
      final sheet = await pumpSheet(
        tester,
        location: _Location(answers: false),
      );
      await tester.tap(find.byKey(_send));
      await tester.pump(const Duration(seconds: 4));
      expect(sheet.safety.sends, isEmpty);
      await tester.pump(const Duration(milliseconds: 1100));
      await settle(tester);
      expect(sheet.safety.sends.single.location, isNull);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.text(l10n.sosLocationNotSent), findsOneWidget);
      expect(sheet.location.prompts, 0);
      await end(tester);
    });
  });

  group('the numbers dial', () {
    testWidgets('a tap opens the dialler with the number, before and after '
        'sending', (tester) async {
      final sheet = await pumpSheet(tester);
      expect(find.text(l10n.sosTapToCall), findsOneWidget);
      await tester.tap(find.text('112'));
      await settle(tester);
      await tapSend(tester);
      await tester.tap(find.text('112'));
      await settle(tester);
      expect(sheet.dialled, <String>['112', '112']);
      expect(find.byKey(_dialFailed), findsNothing);
      await end(tester);
    });

    testWidgets('a phone that cannot dial is told to, on the sheet', (
      tester,
    ) async {
      await pumpSheet(tester, dialOpens: false);
      await tester.tap(find.text('112'));
      await settle(tester);
      expect(
        tester.widget<Text>(find.byKey(_dialFailed)).data,
        l10n.dialFailed('112'),
      );
      await end(tester);
    });
  });

  testWidgets('five numbers at twice the text size on a small phone: no '
      'overflow, every number reachable, Send on screen and working', (
    tester,
  ) async {
    const small = Size(360, 640);
    final sheet = await pumpSheet(
      tester,
      numbers: _rwanda,
      textScale: 2,
      size: small,
    );
    expect(tester.takeException(), isNull);
    final button = tester.getRect(find.byKey(_send));
    expect(button.top, greaterThanOrEqualTo(0));
    expect(button.bottom, lessThanOrEqualTo(small.height));
    final scroller = find.descendant(
      of: find.byType(SosSheet),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('116'),
      100,
      scrollable: scroller.first,
    );
    await tester.tap(find.text('116'));
    await settle(tester);
    expect(sheet.dialled, <String>['116']);
    await tapSend(tester);
    expect(tester.takeException(), isNull);
    expect(find.text(l10n.sosActiveTitle), findsOneWidget);
    expect(sheet.safety.sends, hasLength(1));
    // Sent, Send is still on screen.
    final again = tester.getRect(find.byKey(_send));
    expect(again.top, greaterThanOrEqualTo(0));
    expect(again.bottom, lessThanOrEqualTo(small.height));
    await end(tester);
  });

  group('Share live trip follows the server', () {
    testWidgets('switched on, the tracking screen and the SOS sheet offer it', (
      tester,
    ) async {
      final app = await onTracking(tester);
      expect(find.text(l10n.trackingShareTrip), findsOneWidget);
      await openSos(tester);
      await send(tester);
      expect(find.text(l10n.sosShareTrip), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('an errand in dispute has no trip to share, and still takes '
        'an SOS', (tester) async {
      final app = await onTracking(tester, job: 'req-3');
      expect(find.text(l10n.trackingStopped), findsOneWidget);
      expect(find.text(l10n.trackingShareTrip), findsNothing);
      await openSos(tester);
      await send(tester);
      expect(find.text(l10n.sosActiveTitle), findsOneWidget);
      expect(find.text(l10n.sosShareTrip), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('a backend that sends no switch hides both buttons', (
      tester,
    ) async {
      final app = await onTracking(
        tester,
        overrides: [_boot(flags: const <String, bool>{})],
      );
      expect(find.text(l10n.trackingShareTrip), findsNothing);
      // The rest of the tracking screen is still there.
      expect(find.byType(TripMap), findsOneWidget);
      await openSos(tester);
      await send(tester);
      expect(find.text(l10n.sosActiveBody), findsOneWidget);
      expect(find.text(l10n.sosShareTrip), findsNothing);
      await app.dispose(tester);
    });
  });
}
