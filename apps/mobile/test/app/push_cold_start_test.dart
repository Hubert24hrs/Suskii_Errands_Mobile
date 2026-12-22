import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/push_notifications.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

const _job = '6f1c2a9e-1b2c-4d3e-8f90-123456789abc';

/// The notification the app was opened with, ready at once.
class _Messaging implements PushMessaging {
  @override
  Future<Map<String, String>?> launchTap() async => const <String, String>{
    'deep_link': '/chat/$_job',
    'request_id': _job,
  };

  @override
  Stream<Map<String, String>> get taps =>
      const Stream<Map<String, String>>.empty();

  @override
  Stream<Map<String, String>> get arrivals =>
      const Stream<Map<String, String>>.empty();

  @override
  Stream<String> get tokenRefreshes => const Stream<String>.empty();

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<String?> token() async => 'tok-1';

  @override
  Future<void> deleteToken() async {}
}

/// Signed in from the start, as a phone that kept its session is.
class _Restored extends MockAuthRepository {
  _Restored(super.db, super.behavior);

  @override
  Stream<AuthState> authStateChanges() => Stream<AuthState>.value(
    AuthState(
      status: AuthStatus.signedIn,
      user: db.users[behavior.currentUserId],
    ),
  );
}

class _SlowBootstrap extends MockBootstrapRepository {
  _SlowBootstrap(super.db, super.behavior);

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    return super.getBootstrap(countryCode: countryCode);
  }
}

/// C7: a chat notification that started the app was followed before the
/// start-up data was in, so the splash swallowed it, and a provider was sent
/// to the customer's side.
void main() {
  Future<TestApp> openedFromNotification(
    WidgetTester tester,
    UserMode mode, {
    bool registrationFails = false,
  }) => TestApp.pump(
    tester,
    prefs: const <String, Object>{'welcome_seen': true},
    overrides: <Override>[
      authRepositoryProvider.overrideWith((ref) {
        final db = ref.watch(mockDatabaseProvider);
        db.users['user-ada'] = db.users['user-ada']!.copyWith(activeMode: mode);
        db.requests[_job] = db.requests['req-p2']!.copyWith(id: _job);
        db.chats[_job] = <ChatMessage>[
          for (final m in db.chats['req-2']!) m.copyWith(jobId: _job),
        ];
        return _Restored(db, ref.watch(mockBehaviorProvider));
      }),
      bootstrapRepositoryProvider.overrideWith(
        (ref) => _SlowBootstrap(
          ref.watch(mockDatabaseProvider),
          ref.watch(mockBehaviorProvider),
        ),
      ),
      pushRegistrationProvider.overrideWith(
        (ref) => PushRegistration(
          messaging: _Messaging(),
          prefs: ref.watch(sharedPreferencesProvider),
          register: (_, _) async {
            if (registrationFails) throw const AppError(ErrorCodes.network);
          },
          navigate: (data) => followPushTap(ref, data),
        ),
      ),
    ],
  );

  String location(TestApp app) =>
      app.container.read(routerProvider).state.uri.path;

  testWidgets("a provider's launch from a chat alert opens that chat", (
    tester,
  ) async {
    final app = await openedFromNotification(tester, UserMode.provider);
    await settle(tester);
    expect(location(app), AppRoutes.providerJobChatPath(_job));
    expect(
      find.text(app.database.chats[_job]!.last.text!),
      findsOneWidget,
      reason: 'the conversation itself, not an empty one',
    );
    await app.dispose(tester);
  });

  testWidgets("a customer's launch from a chat alert opens that chat", (
    tester,
  ) async {
    final app = await openedFromNotification(tester, UserMode.customer);
    await settle(tester);
    expect(location(app), AppRoutes.customerRequestChatPath(_job));
    await app.dispose(tester);
  });

  testWidgets('a failed registration does not lose the tap', (tester) async {
    final app = await openedFromNotification(
      tester,
      UserMode.customer,
      registrationFails: true,
    );
    await settle(tester);
    expect(location(app), AppRoutes.customerRequestChatPath(_job));
    await app.dispose(tester);
  });
}
