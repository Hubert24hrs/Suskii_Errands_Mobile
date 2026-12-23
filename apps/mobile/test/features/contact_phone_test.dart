import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_country.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

const ValueKey<String> _number = ValueKey<String>('phone.number');
const ValueKey<String> _save = ValueKey<String>('phone.save');
const ValueKey<String> _signOut = ValueKey<String>('phone.signOut');

/// The account's own phone number (OD-79): required of every account, asked
/// after the role and before anything else, and changed from Settings.
void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  String location(TestApp app) =>
      app.container.read(routerProvider).state.uri.toString();

  String path(TestApp app) =>
      app.container.read(routerProvider).state.matchedLocation;

  /// The demo account as one created after OD-79: no number on file.
  void withoutPhone(TestApp app, {bool roleSelected = true}) {
    final me = app.behavior.currentUserId;
    app.database.users[me] = app.database.users[me]!.copyWith(
      hasContactPhone: false,
      roleSelected: roleSelected,
    );
    app.database.contactPhones.remove(me);
  }

  Future<void> tapSave(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(_save));
    await settle(tester);
    await tester.tap(find.byKey(_save));
    await settle(tester);
  }

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route);
    await settle(tester);
  }

  /// The app with every call to save recorded, not signed in yet.
  Future<(TestApp, _Calls)> recording(
    WidgetTester tester, {
    Map<String, Object> prefs = const <String, Object>{},
    String? phoneIn,
  }) async {
    final calls = _Calls();
    final app = await TestApp.pump(
      tester,
      prefs: prefs,
      overrides: <Override>[
        deviceCountryProvider.overrideWithValue(phoneIn),
        userRepositoryProvider.overrideWith(
          (Ref ref) => _RecordingUsers(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            calls,
          ),
        ),
      ],
    );
    return (app, calls);
  }

  /// Signed in on the question.
  Future<(TestApp, _Calls)> onQuestion(
    WidgetTester tester, {
    bool roleSelected = true,
    String? phoneIn,
  }) async {
    final (app, calls) = await recording(tester, phoneIn: phoneIn);
    withoutPhone(app, roleSelected: roleSelected);
    final goOn = find.byKey(const ValueKey<String>('country.closed.goOn'));
    if (goOn.evaluate().isNotEmpty) {
      await tester.tap(goOn);
      await settle(tester);
    }
    await signInThroughUi(tester);
    return (app, calls);
  }

  testWidgets('the demo accounts have a number and are not asked', (
    tester,
  ) async {
    final app = await TestApp.pump(tester);
    await signInThroughUi(tester);
    expect(path(app), AppRoutes.customerHome);
    expect(find.text(l10n.contactPhoneTitle), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('an account without one is asked straight after sign in, '
      'and the page says who sees it', (tester) async {
    final (app, _) = await onQuestion(tester);
    expect(path(app), AppRoutes.setupPhone);
    expect(find.text(l10n.contactPhoneTitle), findsOneWidget);
    expect(find.text(l10n.contactPhoneBody), findsOneWidget);
    expect(find.text(l10n.contactPhoneSignInNote), findsOneWidget);
    // It named Apple, which no Android phone offers (E1).
    expect(find.textContaining(RegExp('Google|Apple')), findsNothing);
    expect(find.text(l10n.contactPhoneFieldLabel), findsOneWidget);
    expect(find.text(l10n.contactPhoneSaveAndContinue), findsOneWidget);
    // Required: any other screen comes back here.
    await go(tester, app, AppRoutes.customerWallet);
    expect(path(app), AppRoutes.setupPhone);
    expect(location(app), contains('next=%2Fcustomer%2Fwallet'));
    await app.dispose(tester);
  });

  testWidgets('a number that cannot be one is refused on the page, and '
      'nothing is sent', (tester) async {
    final (app, calls) = await onQuestion(tester);
    await tester.enterText(find.byKey(_number), '0803 123');
    await tapSave(tester);
    expect(find.text(l10n.contactPhoneInvalid), findsOneWidget);
    expect(calls.saved, isEmpty);
    expect(path(app), AppRoutes.setupPhone);
    // Typing again clears the message.
    await tester.enterText(find.byKey(_number), '0803 123 4');
    await settle(tester);
    expect(find.text(l10n.contactPhoneInvalid), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a national number is sent as E.164 with a key, and the '
      'question is not asked again', (tester) async {
    final (app, calls) = await onQuestion(tester);
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    final (e164, key) = calls.saved.single;
    expect(e164, '+2348031234567');
    expect(key, isNotEmpty);
    expect(path(app), AppRoutes.customerHome);
    final me = app.behavior.currentUserId;
    expect(app.database.contactPhones[me]?.e164, '+2348031234567');
    // The signed-in user the router reads may still be the one fetched
    // before the save; the session remembers the answer.
    await go(tester, app, AppRoutes.customerWallet);
    expect(path(app), AppRoutes.customerWallet);
    await go(tester, app, AppRoutes.customerSettings);
    expect(path(app), AppRoutes.customerSettings);
    expect(find.text('+234••••••4567'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the calling code is the account country', (tester) async {
    final (app, calls) = await recording(tester);
    withoutPhone(app);
    final me = app.behavior.currentUserId;
    app.database.users[me] = app.database.users[me]!.copyWith(
      countryCode: 'RW',
    );
    await signInThroughUi(tester);
    expect(find.text('+250'), findsWidgets);
    await tester.enterText(find.byKey(_number), '0781 234 567');
    await tapSave(tester);
    expect(calls.saved.single.$1, '+250781234567');
    await app.dispose(tester);
  });

  // Suskii invites them to go on in Nigeria, and then took no number of
  // theirs: the picker offered the two open countries and nothing else.
  for (final (String country, String typed, String e164)
      in <(String, String, String)>[
        ('GH', '024 123 4567', '+233241234567'),
        ('KE', '0712 345 678', '+254712345678'),
        // Its numbers keep their 0 after the calling code.
        ('CI', '07 01 23 45 67', '+2250701234567'),
      ]) {
    testWidgets('somebody whose phone is in $country saves the number as they '
        'write it', (tester) async {
      final (app, calls) = await onQuestion(tester, phoneIn: country);
      expect(app.database.users[app.behavior.currentUserId]!.countryCode, 'NG');
      expect(path(app), AppRoutes.setupPhone);
      await tester.enterText(find.byKey(_number), typed);
      await tapSave(tester);
      expect(calls.saved.single.$1, e164);
      expect(path(app), AppRoutes.customerHome);
      await app.dispose(tester);
    });
  }

  testWidgets('a trip to the other open country does not change the calling '
      'code, nor does Settings', (tester) async {
    final (away, calls) = await onQuestion(tester, phoneIn: 'RW');
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(calls.saved.single.$1, '+2348031234567');
    await away.dispose(tester);

    final (app, changes) = await recording(tester, phoneIn: 'GH');
    await tester.tap(find.byKey(const ValueKey<String>('country.closed.goOn')));
    await settle(tester);
    await signInThroughUi(tester);
    await go(tester, app, '${AppRoutes.setupPhone}?from=settings');
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(changes.saved.single.$1, '+2348031234567');
    await app.dispose(tester);
  });

  testWidgets('the picker offers every country the app knows and the choice '
      'is used', (tester) async {
    final (app, calls) = await onQuestion(tester);
    await tester.tap(find.byType(DropdownMenu<SDialCode>));
    await settle(tester);
    for (final MapEntry(key: country, value: code)
        in countryDialCodes.entries) {
      expect(find.text('$country +$code'), findsWidgets);
    }
    await tester.tap(find.text('RW +250').last);
    await settle(tester);
    await tester.enterText(find.byKey(_number), '0781 234 567');
    await tapSave(tester);
    expect(calls.saved.single.$1, '+250781234567');
    expect(path(app), AppRoutes.customerHome);
    await app.dispose(tester);
  });

  testWidgets('a retry after a failure sends the same key; another number '
      'gets its own', (tester) async {
    final (app, calls) = await onQuestion(tester);
    app.behavior.offline = true;
    await tester.enterText(find.byKey(_number), '+234 803 123 4567');
    await tapSave(tester);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(path(app), AppRoutes.setupPhone);
    await tapSave(tester);
    expect(calls.saved, hasLength(2));
    expect(calls.saved[1], calls.saved[0]);

    await tester.enterText(find.byKey(_number), '+234 803 765 4321');
    await tapSave(tester);
    expect(calls.saved[2].$1, '+2348037654321');
    expect(calls.saved[2].$2, isNot(calls.saved[0].$2));

    app.behavior.offline = false;
    await tapSave(tester);
    expect(calls.saved[3], calls.saved[2]);
    expect(path(app), AppRoutes.customerHome);
    await app.dispose(tester);
  });

  // A key kept for a number the person moved away from would replay that
  // number's old answer, and the server would save nothing.
  testWidgets('back to a number whose answer was lost, after saving '
      'another, saves it again', (tester) async {
    final (app, calls) = await recording(tester);
    await signInThroughUi(tester);
    final me = app.behavior.currentUserId;
    final row = find.byKey(const ValueKey<String>('settings.phoneNumber'));
    await go(tester, app, AppRoutes.customerSettings);
    await tester.tap(row);
    await settle(tester);
    calls.loseAnswers = 1;
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(app.database.contactPhones[me]?.e164, '+2348031234567');
    await tester.enterText(find.byKey(_number), '0803 765 4321');
    await tapSave(tester);
    expect(path(app), AppRoutes.customerSettings);
    expect(app.database.contactPhones[me]?.e164, '+2348037654321');

    await tester.tap(row);
    await settle(tester);
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(app.database.contactPhones[me]?.e164, '+2348031234567');
    expect(path(app), AppRoutes.customerSettings);
    expect(find.text('+234••••••4567'), findsOneWidget);
    expect(calls.saved.last.$2, isNot(calls.saved.first.$2));
    await app.dispose(tester);
  });

  testWidgets('a number tried again after another gets a new key, even '
      'when neither answer arrived', (tester) async {
    final (app, calls) = await onQuestion(tester);
    final me = app.behavior.currentUserId;
    calls.loseAnswers = 2;
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    await tester.enterText(find.byKey(_number), '0803 765 4321');
    await tapSave(tester);
    expect(path(app), AppRoutes.setupPhone);
    expect(app.database.contactPhones[me]?.e164, '+2348037654321');

    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(app.database.contactPhones[me]?.e164, '+2348031234567');
    expect(path(app), AppRoutes.customerHome);
    expect(calls.saved, hasLength(3));
    expect(calls.saved[2].$2, isNot(calls.saved[0].$2));
    await app.dispose(tester);
  });

  testWidgets("the server's refusal shows on the page", (tester) async {
    final (app, calls) = await onQuestion(tester);
    calls.refuse = true;
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(calls.saved, hasLength(1));
    expect(find.text(l10n.contactPhoneInvalid), findsOneWidget);
    expect(path(app), AppRoutes.setupPhone);
    await app.dispose(tester);
  });

  testWidgets('signing out is the way past it without a number', (
    tester,
  ) async {
    final (app, calls) = await onQuestion(tester);
    await tester.ensureVisible(find.byKey(_signOut));
    await settle(tester);
    await tester.tap(find.byKey(_signOut));
    await settle(tester);
    expect(path(app), AppRoutes.auth);
    expect(calls.saved, isEmpty);
    await app.dispose(tester);
  });

  testWidgets('after the role and before provider onboarding', (tester) async {
    final (app, _) = await onQuestion(tester, roleSelected: false);
    expect(path(app), AppRoutes.chooseRole);
    await tester.tap(find.byKey(const Key('role-provider')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('role-continue')));
    await settle(tester);
    expect(path(app), AppRoutes.setupPhone);
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(path(app), AppRoutes.providerOnboarding);
    await app.dispose(tester);
  });

  for (final bool v5 in <bool>[false, true]) {
    testWidgets('choosing Meet asks for the number, then opens Meet '
        '(Meet v5 ${v5 ? 'on' : 'off'})', (tester) async {
      final (app, _) = await recording(tester);
      withoutPhone(app, roleSelected: false);
      app.database.meet.v5 = v5;
      await signInThroughUi(tester);
      expect(path(app), AppRoutes.chooseRole);
      await tester.tap(find.byKey(const Key('role-meet')));
      await settle(tester);
      expect(path(app), AppRoutes.setupPhone);
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      await tapSave(tester);
      expect(location(app), startsWith(AppRoutes.meet));
      await app.dispose(tester);
    });
  }

  testWidgets('a provider without one is asked too, and goes on to the feed', (
    tester,
  ) async {
    final (app, calls) = await recording(
      tester,
      prefs: const <String, Object>{'address_prompt_seen': false},
    );
    withoutPhone(app);
    await signInThroughUi(tester);
    // The demo account is an approved provider.
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await settle(tester);
    expect(app.container.read(modeControllerProvider), UserMode.provider);
    expect(path(app), AppRoutes.setupPhone);
    expect(find.text(l10n.contactPhoneSaveAndContinue), findsOneWidget);
    // Provider screens wait behind it as customer ones do.
    await go(tester, app, AppRoutes.providerEarnings);
    expect(path(app), AppRoutes.setupPhone);
    expect(location(app), contains('next=%2Fprovider%2Fearnings'));
    await go(tester, app, AppRoutes.setupPhone);
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(calls.saved.single.$1, '+2348031234567');
    // Home for a provider, with no home address question on the way.
    expect(path(app), AppRoutes.providerFeed);
    await app.dispose(tester);
  });

  testWidgets('and before the home address', (tester) async {
    final (app, _) = await recording(
      tester,
      prefs: const <String, Object>{'address_prompt_seen': false},
    );
    withoutPhone(app);
    await signInThroughUi(tester);
    expect(path(app), AppRoutes.setupPhone);
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(path(app), AppRoutes.setupAddress);
    await app.dispose(tester);
  });

  testWidgets('Settings shows the number masked and changes it, without '
      'being sent home', (tester) async {
    final app = await TestApp.pump(tester);
    await signInThroughUi(tester);
    await go(tester, app, AppRoutes.customerSettings);
    final row = find.byKey(const ValueKey<String>('settings.phoneNumber'));
    expect(find.text(l10n.settingsPhoneNumber), findsOneWidget);
    expect(find.text('+234••••••5678'), findsOneWidget);
    await tester.tap(row);
    await settle(tester);
    expect(path(app), AppRoutes.setupPhone);
    // From Settings: no sign out, and the button only saves.
    expect(find.byKey(_signOut), findsNothing);
    expect(find.text(l10n.actionSave), findsOneWidget);
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(path(app), AppRoutes.customerSettings);
    expect(find.text(l10n.settingsSaved), findsOneWidget);
    expect(find.text('+234••••••4567'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a provider reaches Settings and the number from the '
      'dashboard', (tester) async {
    final app = await TestApp.pump(tester);
    await signInThroughUi(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await settle(tester);
    expect(path(app), AppRoutes.providerFeed);
    await tester.tap(
      find.byKey(const ValueKey<String>('providerDash.settings')),
    );
    await settle(tester);
    expect(path(app), AppRoutes.customerSettings);
    await tester.tap(
      find.byKey(const ValueKey<String>('settings.phoneNumber')),
    );
    await settle(tester);
    await tester.enterText(find.byKey(_number), '0803 123 4567');
    await tapSave(tester);
    expect(path(app), AppRoutes.customerSettings);
    expect(find.text('+234••••••4567'), findsOneWidget);
    // The customer's own screens still send a provider to the feed.
    await go(tester, app, AppRoutes.customerRequests);
    expect(path(app), AppRoutes.providerFeed);
    await app.dispose(tester);
  });
}

class _Calls {
  final List<(String, String)> saved = <(String, String)>[];
  bool refuse = false;

  /// How many of the next saves reach the server and are written, with the
  /// answer lost on the way back.
  int loseAnswers = 0;
}

/// The mock user repository, recording what the page sends.
class _RecordingUsers extends MockUserRepository {
  _RecordingUsers(super.db, super.behavior, this.calls);

  final _Calls calls;

  @override
  Future<ContactPhone> setContactPhone(
    String phoneE164, {
    required String idempotencyKey,
  }) async {
    calls.saved.add((phoneE164, idempotencyKey));
    if (calls.refuse) throw const AppError(ErrorCodes.invalidArgument);
    final saved = await super.setContactPhone(
      phoneE164,
      idempotencyKey: idempotencyKey,
    );
    if (calls.loseAnswers > 0) {
      calls.loseAnswers--;
      throw const AppError(ErrorCodes.network);
    }
    return saved;
  }
}
