import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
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
  ]) => Completer<dynamic>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
      prefs: const <String, Object>{'welcome_seen': true},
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
}
