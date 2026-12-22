import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

const _number = ValueKey<String>('phone.number');
const _savePhone = ValueKey<String>('phone.save');
const _skipAddress = ValueKey<String>('address.skip');
const _home = ValueKey<String>('home.newRequest');
const _notNow = ValueKey<String>('onboarding.notNow');

/// The questions after sign in (the role, the phone number, the home address)
/// hold the screen the person was on the way to. The last one opens it over
/// home, so nobody ends on a page without a way back (M4).
void main() {
  String path(TestApp app) =>
      app.container.read(routerProvider).state.matchedLocation;

  group('a question', () {
    String ask(String question, String from) =>
        questionRedirect(question, Uri.parse(from));

    test('holds the screen it interrupted', () {
      expect(
        ask(AppRoutes.setupPhone, '/customer/wallet'),
        '${AppRoutes.setupPhone}?next=%2Fcustomer%2Fwallet',
      );
      expect(
        ask(AppRoutes.setupAddress, '/meet?from=%2Fmeet%2Fchats'),
        '${AppRoutes.setupAddress}?next=%2Fmeet%3Ffrom%3D%252Fmeet%252Fchats',
      );
      for (final passedThrough in <String>[AppRoutes.splash, AppRoutes.auth]) {
        expect(ask(AppRoutes.setupPhone, passedThrough), AppRoutes.setupPhone);
      }
    });

    test('takes over what the one before was holding, never that one', () {
      expect(
        ask(AppRoutes.setupAddress, '${AppRoutes.setupPhone}?next=%2Fmeet'),
        '${AppRoutes.setupAddress}?next=%2Fmeet',
      );
      expect(
        ask(AppRoutes.setupAddress, AppRoutes.setupPhone),
        AppRoutes.setupAddress,
      );
    });

    test('goes on only to a screen of this app', () {
      expect(questionNext(null), isNull);
      expect(questionNext('/meet?from=home'), '/meet?from=home');
      expect(questionNext('https://example.com/x'), isNull);
      expect(questionNext('//example.com/x'), isNull);
      expect(questionNext('customer/home'), isNull);
      expect(questionNext(AppRoutes.setupPhone), isNull);
      expect(questionNext('${AppRoutes.setupAddress}?from=profile'), isNull);
    });
  });

  /// A phone that has asked nothing yet, and a new account when [newAccount].
  Future<TestApp> signedIn(
    WidgetTester tester, {
    bool newAccount = false,
    bool phone = false,
    bool v5 = false,
    Duration meetAnswersAfter = Duration.zero,
    Duration roleAnswersAfter = Duration.zero,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'address_prompt_seen': false},
      overrides: <Override>[
        meetAccessRepositoryProvider.overrideWith(
          (Ref ref) => _SlowMeetAccess(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            meetAnswersAfter,
          ),
        ),
        userRepositoryProvider.overrideWith(
          (Ref ref) => _SlowRole(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            roleAnswersAfter,
          ),
        ),
      ],
    );
    final me = app.behavior.currentUserId;
    app.database.users[me] = app.database.users[me]!.copyWith(
      roleSelected: !newAccount,
      hasContactPhone: phone,
    );
    app.database.meet.v5 = v5;
    if (newAccount) app.database.meet.eligibility.remove(me);
    await signInThroughUi(tester);
    return app;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> answerPhone(WidgetTester tester) async {
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tap(tester, find.byKey(_savePhone));
  }

  for (final bool v5 in <bool>[true, false]) {
    for (final slow in <bool>[false, true]) {
      testWidgets('choosing Meet at sign up ends in Meet, with a way back '
          '(Meet v5 ${v5 ? 'on' : 'off'}${slow ? ', slow to answer' : ''})', (
        tester,
      ) async {
        final app = await signedIn(
          tester,
          newAccount: true,
          v5: v5,
          meetAnswersAfter: slow ? const Duration(seconds: 20) : Duration.zero,
        );
        expect(path(app), AppRoutes.chooseRole);
        await tap(tester, find.byKey(const Key('role-meet')));
        // Straight to the number, whatever Meet is still thinking about.
        expect(path(app), AppRoutes.setupPhone);
        await answerPhone(tester);
        expect(path(app), AppRoutes.setupAddress);
        await tap(tester, find.byKey(_skipAddress));

        if (slow) {
          expect(path(app), AppRoutes.meet);
          expect(app.container.read(routerProvider).canPop(), isTrue);
          await tester.pump(const Duration(seconds: 20));
          await settle(tester);
        }
        if (v5) {
          // Meet's own first page, which closes to home.
          expect(path(app), AppRoutes.meetWelcome);
          await tap(tester, find.byKey(const ValueKey('meet.gate.close')));
        } else {
          // Today's meet-ups page, with a back arrow.
          expect(path(app), AppRoutes.meet);
          expect(find.byKey(const ValueKey('meet.create')), findsOneWidget);
          await tap(tester, find.byType(BackButton));
        }
        expect(path(app), AppRoutes.customerHome);
        expect(find.byKey(_home), findsOneWidget);
        await app.dispose(tester);
      });
    }
  }

  testWidgets("Meet's profile form, the first thing after its gate, closes to "
      'home', (tester) async {
    final app = await signedIn(tester, newAccount: true, v5: true);
    final meet = app.database.meet;
    final me = app.behavior.currentUserId;
    // Through the gate already, with no profile yet.
    meet.eligibility[me] = MeetEligibility.eligible;
    meet.acceptedGuidelines[me] = meet.guidelinesVersion;
    meet.profileOf.remove(me);
    await tap(tester, find.byKey(const Key('role-meet')));
    await answerPhone(tester);
    await tap(tester, find.byKey(_skipAddress));
    expect(path(app), AppRoutes.meetOnboarding);
    expect(app.container.read(routerProvider).canPop(), isFalse);

    await tap(tester, find.byKey(const ValueKey('meet.onboarding.close')));
    expect(path(app), AppRoutes.customerHome);
    expect(find.byKey(_home), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the choice is kept when the account reads as having answered '
      'before the answer arrives', (tester) async {
    final app = await signedIn(
      tester,
      newAccount: true,
      phone: true,
      roleAnswersAfter: const Duration(seconds: 20),
    );
    await tap(tester, find.byKey(const Key('role-meet')));
    expect(path(app), AppRoutes.chooseRole);
    // The server has the answer, and the session's profile is read again.
    app.container.invalidate(authStateProvider);
    await settle(tester);
    expect(path(app), AppRoutes.setupAddress);
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    await tap(tester, find.byKey(_skipAddress));
    expect(path(app), AppRoutes.meet);
    await app.dispose(tester);
  });

  testWidgets('a link opened on a new phone waits for the address question', (
    tester,
  ) async {
    final app = await signedIn(tester, phone: true);
    expect(path(app), AppRoutes.setupAddress);
    app.container.read(routerProvider).go(AppRoutes.customerWallet);
    await settle(tester);
    expect(path(app), AppRoutes.setupAddress);
    await tap(tester, find.byKey(_skipAddress));
    expect(path(app), AppRoutes.customerWallet);
    await tap(tester, find.byType(BackButton));
    expect(path(app), AppRoutes.customerHome);
    await app.dispose(tester);
  });

  testWidgets('and for the number and the address, one after the other', (
    tester,
  ) async {
    final app = await signedIn(tester);
    expect(path(app), AppRoutes.setupPhone);
    app.container.read(routerProvider).go(AppRoutes.customerSettings);
    await settle(tester);
    await answerPhone(tester);
    expect(path(app), AppRoutes.setupAddress);
    await tap(tester, find.byKey(_skipAddress));
    expect(path(app), AppRoutes.customerSettings);
    await tap(tester, find.byType(BackButton));
    expect(path(app), AppRoutes.customerHome);
    await app.dispose(tester);
  });

  testWidgets('a new provider goes to provider onboarding, and is asked for '
      'the address only on arriving home', (tester) async {
    final app = await signedIn(tester, newAccount: true);
    await tap(tester, find.byKey(const Key('role-provider')));
    await tap(tester, find.byKey(const Key('role-continue')));
    expect(path(app), AppRoutes.setupPhone);
    await answerPhone(tester);
    expect(path(app), AppRoutes.providerOnboarding);
    // Nothing to go back to, so the page has a way on of its own.
    expect(app.container.read(routerProvider).canPop(), isFalse);
    await tap(tester, find.byKey(_notNow));
    expect(path(app), AppRoutes.setupAddress);
    await tap(tester, find.byKey(_skipAddress));
    expect(path(app), AppRoutes.customerHome);

    // Opened from home it has the back arrow, and only that.
    app.container
        .read(routerProvider)
        .push(AppRoutes.providerOnboarding)
        .ignore();
    await settle(tester);
    expect(find.byKey(_notNow), findsNothing);
    await tap(tester, find.byType(BackButton));
    expect(path(app), AppRoutes.customerHome);
    await app.dispose(tester);
  });
}

/// `select_initial_role` saved at once, its answer slow to come back.
class _SlowRole extends MockUserRepository {
  _SlowRole(super.db, super.behavior, this.after);

  final Duration after;

  @override
  Future<AppUser> selectInitialRole(
    UserMode role, {
    required String idempotencyKey,
  }) async {
    final user = await super.selectInitialRole(
      role,
      idempotencyKey: idempotencyKey,
    );
    if (after > Duration.zero) await Future<void>.delayed(after);
    return user;
  }
}

/// `meet_get_state` over a slow network.
class _SlowMeetAccess extends MockMeetAccessRepository {
  _SlowMeetAccess(super.db, super.behavior, this.after);

  final Duration after;

  @override
  Future<MeetState> getState() async {
    if (after > Duration.zero) await Future<void>.delayed(after);
    return super.getState();
  }
}
