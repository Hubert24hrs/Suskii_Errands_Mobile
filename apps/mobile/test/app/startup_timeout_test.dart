import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/external_links.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// A backend that accepts the connection and never answers, as on
/// 2026-11-29/30: the app 1.4.0 sat on the splash for the whole outage.
class _SilentGateway implements SupabaseGateway {
  @override
  String? get currentAuthUserId => null;

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) => Completer<dynamic>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fails the next [failures] bootstraps with [error], then answers.
class _FlakyBootstrap implements BootstrapRepository {
  _FlakyBootstrap(this.inner);

  final BootstrapRepository inner;
  int failures = 0;
  int calls = 0;
  Object error = const AppError(ErrorCodes.network);

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) {
    calls++;
    if (failures > 0) {
      failures--;
      return Future<AppBootstrap>.error(error);
    }
    return inner.getBootstrap(countryCode: countryCode);
  }

  @override
  Stream<AppNotification> watchNotifications() => inner.watchNotifications();
}

class _SilentBootstrap implements BootstrapRepository {
  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) =>
      Completer<AppBootstrap>().future;

  @override
  Stream<AppNotification> watchNotifications() =>
      const Stream<AppNotification>.empty();
}

/// Answers from [current], which the test swaps once the backend is back.
class _SwitchableBootstrap implements BootstrapRepository {
  _SwitchableBootstrap(this.current);

  BootstrapRepository current;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) =>
      current.getBootstrap(countryCode: countryCode);

  @override
  Stream<AppNotification> watchNotifications() => current.watchNotifications();
}

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  testWidgets('a backend that never answers ends on the startup error, and '
      'Retry bootstraps again', (tester) async {
    final bootstrap = _SwitchableBootstrap(
      SupabaseBootstrapRepository(_SilentGateway()),
    );
    final app = await TestApp.pump(
      tester,
      overrides: [bootstrapRepositoryProvider.overrideWithValue(bootstrap)],
    );
    String location() =>
        app.container.read(routerProvider).state.matchedLocation;

    // TestApp.pump settles for at most three seconds of fake time, so
    // fifteen more is still inside the deadline.
    await tester.pump(const Duration(seconds: 15));
    expect(location(), AppRoutes.splash);

    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(location(), AppRoutes.startupError);
    expect(find.text(l10n.errNetwork), findsOneWidget);

    bootstrap.current = MockBootstrapRepository(app.database, app.behavior);
    await tester.tap(find.text(l10n.actionRetry));
    await settle(tester);
    expect(location(), AppRoutes.auth);

    await app.dispose(tester);
  });

  testWidgets('a cold start answered with a statement timeout goes to the '
      'startup error without automatic retries', (tester) async {
    final bootstrap = _FlakyBootstrap(_SilentBootstrap())
      ..failures = 1000
      ..error = mapSupabaseError(
        const PostgrestException(
          message: 'canceling statement due to statement timeout',
          code: '57014',
        ),
      );
    final app = await TestApp.pump(
      tester,
      overrides: [bootstrapRepositoryProvider.overrideWithValue(bootstrap)],
    );

    expect(
      app.container.read(routerProvider).state.matchedLocation,
      AppRoutes.startupError,
    );
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(bootstrap.failures, 999);

    await app.dispose(tester);
  });

  testWidgets('a version the server no longer accepts reads "please update" '
      'at once', (tester) async {
    final bootstrap = _FlakyBootstrap(_SilentBootstrap())
      ..failures = 1000
      ..error = mapSupabaseError(
        const PostgrestException(
          message: 'ERR_FORCE_UPDATE_REQUIRED',
          code: 'P0001',
        ),
      );
    final opened = <String>[];
    final app = await TestApp.pump(
      tester,
      overrides: [
        bootstrapRepositoryProvider.overrideWithValue(bootstrap),
        externalUrlProvider.overrideWithValue((url) async {
          opened.add(url);
          return true;
        }),
      ],
    );

    expect(
      app.container.read(routerProvider).state.matchedLocation,
      AppRoutes.startupError,
    );
    expect(find.text(l10n.errForceUpdateRequired), findsOneWidget);
    expect(bootstrap.failures, 999);

    await tester.tap(find.text(l10n.updateCta));
    await settle(tester);
    expect(opened, <String>[playStoreUrl]);
    expect(bootstrap.failures, 999);

    // Updated in the meantime, or the rule was lifted.
    bootstrap.failures = 0;
    await tester.tap(find.text(l10n.actionRetry));
    await settle(tester);
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      isNot(AppRoutes.startupError),
    );

    await app.dispose(tester);
  });

  testWidgets('a refetch after sign-in that hits a network blip recovers on '
      'its own, without the splash or the startup error', (tester) async {
    late _FlakyBootstrap bootstrap;
    final app = await TestApp.pump(
      tester,
      overrides: [
        bootstrapRepositoryProvider.overrideWith((ref) {
          return bootstrap = _FlakyBootstrap(
            MockBootstrapRepository(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          );
        }),
      ],
    );
    String location() =>
        app.container.read(routerProvider).state.matchedLocation;
    final seen = <String>[];
    app.container
        .read(routerProvider)
        .routerDelegate
        .addListener(() => seen.add(location()));
    expect(location(), AppRoutes.auth);
    final callsBefore = bootstrap.calls;

    bootstrap.failures = 1;
    await signInThroughUi(tester);
    // Riverpod's default retry waits 200 ms after the first failure.
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);

    // The sign-in refetch failed once and Riverpod's retry fetched again.
    expect(bootstrap.calls - callsBefore, 2);
    final refetched = app.container.read(bootstrapProvider);
    expect(refetched.error, isNull);
    expect(refetched.value?.user, isNotNull);
    expect(seen, isNot(contains(AppRoutes.splash)));
    expect(seen, isNot(contains(AppRoutes.startupError)));

    await app.dispose(tester);
  });
}
