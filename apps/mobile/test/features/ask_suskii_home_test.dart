import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/providers.dart';

import '../support/harness.dart';

/// The mock start-up data with the switch for Ask Suskii set to [on].
class _Switched implements BootstrapRepository {
  _Switched(this.inner, {required this.on});

  final BootstrapRepository inner;
  final bool on;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    final boot = await inner.getBootstrap(countryCode: countryCode);
    return boot.copyWith(
      featureFlags: <String, bool>{...boot.featureFlags, 'concierge.text': on},
    );
  }

  @override
  Stream<AppNotification> watchNotifications() => inner.watchNotifications();
}

/// C8, D3: production has the switch off, and the first button on the home
/// page could only end in "This feature is not available yet."
void main() {
  final ask = find.byKey(const ValueKey<String>('home.askSuskii'));

  for (final on in <bool>[true, false]) {
    testWidgets('the home offers Ask Suskii while it is ${on ? 'on' : 'off'}: '
        '$on', (tester) async {
      final app = await TestApp.pump(
        tester,
        prefs: const <String, Object>{'welcome_seen': true},
        overrides: <Override>[
          bootstrapRepositoryProvider.overrideWith(
            (ref) => _Switched(
              MockBootstrapRepository(
                ref.watch(mockDatabaseProvider),
                ref.watch(mockBehaviorProvider),
              ),
              on: on,
            ),
          ),
        ],
      );
      await signInThroughUi(tester);
      expect(
        find.byKey(const ValueKey<String>('home.suskiiMeet')),
        findsOneWidget,
      );
      expect(ask, on ? findsOneWidget : findsNothing);
      await app.dispose(tester);
    });
  }
}
