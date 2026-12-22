import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

const MethodChannel _share = MethodChannel('suskii/share');
const Key _number = ValueKey<String>('phone.number');
const Key _save = ValueKey<String>('phone.save');
const Key _code = ValueKey<String>('phone.friendCode');
const Key _without = ValueKey<String>('phone.noFriendCode');
const Key _pageCode = ValueKey<String>('referral.friendCode');
const Key _pageAdd = ValueKey<String>('referral.friendCode.add');
const String _ada = 'ADAK7M2Q';

/// The code of whoever invited somebody, at sign up and on the Referrals
/// page, and that person's own code to share (owner, 2026-12-22).
void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  String path(TestApp app) =>
      app.container.read(routerProvider).state.matchedLocation;

  /// Signed in as somebody who has just joined, on the phone number question
  /// unless [hasPhone].
  Future<(TestApp, _Calls)> newcomer(
    WidgetTester tester, {
    bool hasPhone = false,
    double textScale = 1,
  }) async {
    final calls = _Calls();
    final app = await TestApp.pump(
      tester,
      textScale: textScale,
      overrides: <Override>[
        userRepositoryProvider.overrideWith(
          (Ref ref) => _Users(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            calls,
          ),
        ),
        referralRepositoryProvider.overrideWith(
          (Ref ref) => _Referrals(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            calls,
          ),
        ),
      ],
    );
    final ada = app.database.users[app.behavior.currentUserId]!;
    app.database.users['user-new'] = ada.copyWith(
      id: 'user-new',
      hasContactPhone: hasPhone,
    );
    app.behavior.currentUserId = 'user-new';
    await signInThroughUi(tester);
    expect(path(app), hasPhone ? AppRoutes.customerHome : AppRoutes.setupPhone);
    return (app, calls);
  }

  Future<void> tap(WidgetTester tester, Key key) async {
    await tester.ensureVisible(find.byKey(key));
    await settle(tester);
    await tester.tap(find.byKey(key));
    await settle(tester);
  }

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route);
    await settle(tester);
  }

  group('at sign up', () {
    testWidgets('it is optional: without one only the number is saved', (
      tester,
    ) async {
      final (app, calls) = await newcomer(tester);
      expect(find.text(l10n.referralCodeOptional), findsOneWidget);
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      await tap(tester, _save);
      expect(calls.phones, hasLength(1));
      expect(calls.claims, isEmpty);
      expect(path(app), AppRoutes.customerHome);
      await app.dispose(tester);
    });

    testWidgets('a pasted invitation link is enough', (tester) async {
      final (app, calls) = await newcomer(tester);
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      await tester.enterText(
        find.byKey(_code),
        'Join me on Suskii: ${referralShareLink(_ada)}',
      );
      await tap(tester, _save);
      expect(calls.claims.single.$1, _ada);
      expect(app.database.referredBy['user-new'], 'user-ada');
      expect(path(app), AppRoutes.customerHome);
      await app.dispose(tester);
    });

    testWidgets('a wrong one says so under the field with the number saved, '
        'and the right one does not save the number again', (tester) async {
      final (app, calls) = await newcomer(tester);
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      await tester.enterText(find.byKey(_code), 'ZZZZ9999');
      await tap(tester, _save);
      expect(find.text(l10n.errReferralCodeNotFound), findsOneWidget);
      expect(path(app), AppRoutes.setupPhone);
      expect(app.database.contactPhones['user-new']?.e164, '+2348031234567');

      await tester.enterText(find.byKey(_code), 'adak 7m2q');
      await settle(tester);
      expect(find.text(l10n.errReferralCodeNotFound), findsNothing);
      await tap(tester, _save);
      expect(app.database.referredBy['user-new'], 'user-ada');
      expect(calls.phones, hasLength(1));
      expect(calls.claims[1].$2, isNot(calls.claims[0].$2));
      expect(path(app), AppRoutes.customerHome);
      await app.dispose(tester);
    });

    testWidgets('or they go on without it', (tester) async {
      final (app, calls) = await newcomer(tester);
      expect(find.byKey(_without), findsNothing);
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      // Not a code at all: nothing to ask the server, and the number is
      // saved all the same.
      await tester.enterText(find.byKey(_code), 'my friend');
      await tap(tester, _save);
      expect(find.text(l10n.referralCodeInvalid), findsOneWidget);
      expect(calls.phones, hasLength(1));
      expect(calls.claims, isEmpty);

      await tap(tester, _without);
      expect(path(app), AppRoutes.customerHome);
      expect(calls.phones, hasLength(1));
      expect(calls.claims, isEmpty);
      await app.dispose(tester);
    });

    testWidgets('a number corrected meanwhile is saved', (tester) async {
      final (app, calls) = await newcomer(tester);
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      await tester.enterText(find.byKey(_code), 'ZZZZ9999');
      await tap(tester, _save);
      await tester.enterText(find.byKey(_number), '0803 765 4321');
      await tap(tester, _without);
      expect(calls.phones, hasLength(2));
      expect(app.database.contactPhones['user-new']?.e164, '+2348037654321');
      expect(path(app), AppRoutes.customerHome);
      await app.dispose(tester);
    });

    testWidgets('an answer that is lost is asked for again as the same '
        'request', (tester) async {
      final (app, calls) = await newcomer(tester);
      calls.loseAnswers = 1;
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      await tester.enterText(find.byKey(_code), _ada);
      await tap(tester, _save);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      await tap(tester, _save);
      expect(calls.claims, hasLength(2));
      expect(calls.claims[1], calls.claims[0]);
      expect(calls.phones, hasLength(1));
      expect(path(app), AppRoutes.customerHome);
      await app.dispose(tester);
    });

    testWidgets('and one that never comes holds nobody up', (tester) async {
      final (app, calls) = await newcomer(tester);
      calls.neverAnswer = true;
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      await tester.enterText(find.byKey(_code), _ada);
      await tap(tester, _save);
      expect(calls.phones, hasLength(1));
      expect(find.byKey(_without), findsNothing);
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      await tap(tester, _without);
      expect(path(app), AppRoutes.customerHome);
      await app.dispose(tester);
    });

    testWidgets('it is not asked when only the number is changed', (
      tester,
    ) async {
      final (app, _) = await newcomer(tester, hasPhone: true);
      await go(tester, app, '${AppRoutes.setupPhone}?from=settings');
      expect(find.byKey(_number), findsOneWidget);
      expect(find.byKey(_code), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('the page works at the largest text', (tester) async {
      final (app, _) = await newcomer(tester, textScale: 2);
      await tester.enterText(find.byKey(_number), '0803 123 4567');
      await tester.ensureVisible(find.byKey(_code));
      await tester.enterText(find.byKey(_code), 'ZZZZ9999');
      await tap(tester, _save);
      expect(find.text(l10n.errReferralCodeNotFound), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, _without);
      expect(path(app), AppRoutes.customerHome);
      await app.dispose(tester);
    });
  });

  group('on the Referrals page', () {
    /// What was handed to the share sheet, and to the clipboard.
    late List<String> shared;
    late List<String> copied;

    void shareSheet(WidgetTester tester, {required bool there}) {
      shared = <String>[];
      copied = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(_share, (MethodCall call) async {
          if (!there) throw MissingPluginException();
          shared.add(call.arguments as String);
          return true;
        })
        ..setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied.add(
              (call.arguments as Map<Object?, Object?>)['text']! as String,
            );
          }
          return null;
        });
      addTearDown(
        () => messenger
          ..setMockMethodCallHandler(_share, null)
          ..setMockMethodCallHandler(SystemChannels.platform, null),
      );
    }

    Future<void> tapTooltip(WidgetTester tester, String tooltip) async {
      await tester.tap(find.byTooltip(tooltip));
      await settle(tester);
    }

    testWidgets('the code and the link are there to copy and to share', (
      tester,
    ) async {
      shareSheet(tester, there: true);
      final (app, _) = await newcomer(tester, hasPhone: true);
      await go(tester, app, AppRoutes.customerReferrals);
      final mine = app.container.read(referralSummaryProvider).value!;
      expect(find.text(mine.code), findsOneWidget);
      expect(find.text(mine.shareLink), findsOneWidget);

      await tapTooltip(tester, l10n.referralCopyCode);
      expect(find.text(l10n.referralCopied), findsOneWidget);
      await tapTooltip(tester, l10n.referralCopyLink);
      expect(copied, <String>[mine.code, mine.shareLink]);

      await tap(tester, const ValueKey<String>('referral.share'));
      expect(shared.single, contains(mine.code));
      expect(shared.single, contains(mine.shareLink));
      // What a friend pastes from it is the code again.
      expect(referralCodeFrom(shared.single), mine.code);
      expect(copied, hasLength(2));
      await app.dispose(tester);
    });

    testWidgets('where the phone has no share sheet the link is copied', (
      tester,
    ) async {
      shareSheet(tester, there: false);
      final (app, _) = await newcomer(tester, hasPhone: true);
      await go(tester, app, AppRoutes.customerReferrals);
      await tap(tester, const ValueKey<String>('referral.share'));
      expect(copied.single, startsWith('https://'));
      expect(find.text(l10n.referralLinkCopied), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('it says nothing about money while there is none', (
      tester,
    ) async {
      final (app, _) = await newcomer(tester, hasPhone: true);
      await go(tester, app, AppRoutes.customerReferrals);
      expect(find.text(l10n.referralHowBody), findsOneWidget);
      expect(find.text(l10n.referralEmpty), findsOneWidget);
      expect(
        find.textContaining(
          RegExp('earn|reward|bonus|withdraw|pending', caseSensitive: false),
        ),
        findsNothing,
      );
      await app.dispose(tester);
    });

    testWidgets('and shows it once there is some', (tester) async {
      final app = await TestApp.pump(tester);
      await signInThroughUi(tester);
      await go(tester, app, AppRoutes.customerReferrals);
      expect(find.text(l10n.referralTotalEarned), findsOneWidget);
      expect(find.text(l10n.referralPending), findsOneWidget);
      expect(find.text(l10n.referralWithdraw), findsOneWidget);
      expect(find.text(l10n.referralJoined), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets("a friend's code can be added by somebody who has none, once", (
      tester,
    ) async {
      final (app, calls) = await newcomer(tester, hasPhone: true);
      await go(tester, app, AppRoutes.customerReferrals);
      expect(find.text(l10n.referralFriendTitle), findsOneWidget);
      await tester.ensureVisible(find.byKey(_pageCode));
      await tester.enterText(find.byKey(_pageCode), _ada);
      await tap(tester, _pageAdd);
      expect(calls.claims.single.$1, _ada);
      expect(find.text(l10n.referralFriendAdded), findsOneWidget);
      expect(find.text(l10n.referralFriendTitle), findsNothing);

      await go(tester, app, AppRoutes.customerProfile);
      await go(tester, app, AppRoutes.customerReferrals);
      expect(find.text(l10n.referralFriendTitle), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('every refusal is said in words', (tester) async {
      final (app, _) = await newcomer(tester, hasPhone: true);
      await go(tester, app, AppRoutes.customerReferrals);
      final mine = app.container.read(referralSummaryProvider).value!.code;

      Future<void> says(String code, String words) async {
        await tester.ensureVisible(find.byKey(_pageCode));
        await tester.enterText(find.byKey(_pageCode), code);
        await tap(tester, _pageAdd);
        expect(find.text(words), findsOneWidget, reason: words);
      }

      await says('', l10n.referralCodeInvalid);
      await says('ZZZZ9999', l10n.errReferralCodeNotFound);
      await says(mine, l10n.errReferralSelf);
      // An errand of theirs since: too late for a code.
      final errand = app.database.requests.values.first;
      app.database.requests['req-new'] = errand.copyWith(
        id: 'req-new',
        customerId: 'user-new',
        status: JobStatus.closed,
      );
      await says(_ada, l10n.errReferralTooLate);
      // One the server holds for a check, which it does not show.
      app.database.referredBy['user-new'] = 'user-ada';
      await says(_ada, l10n.errReferralAlreadyAttributed);
      await app.dispose(tester);
    });

    testWidgets('the page works at the largest text, and Profile leads to '
        'it', (tester) async {
      final (app, _) = await newcomer(tester, hasPhone: true, textScale: 2);
      await go(tester, app, AppRoutes.customerProfile);
      final row = find.byKey(const ValueKey<String>('profile.referrals'));
      await tester.scrollUntilVisible(row, 200);
      // Clear of the tab bar, which the list runs under.
      await Scrollable.ensureVisible(tester.element(row), alignment: 0.5);
      await settle(tester);
      expect(
        find.descendant(
          of: row,
          matching: find.text(l10n.profileReferralsNote),
        ),
        findsOneWidget,
      );
      await tester.tap(row);
      await settle(tester);
      expect(path(app), AppRoutes.customerReferrals);
      // The page itself: a text field scrolls too.
      await tester.scrollUntilVisible(
        find.text(l10n.referralEmpty),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.takeException(), isNull);
      await app.dispose(tester);
    });
  });
}

class _Calls {
  /// Each number saved.
  final List<String> phones = <String>[];

  /// Each code sent, with its key.
  final List<(String, String)> claims = <(String, String)>[];

  /// So many claims are recorded and their answer lost on the way back.
  int loseAnswers = 0;
  bool neverAnswer = false;
}

class _Users extends MockUserRepository {
  _Users(super.db, super.behavior, this.calls);

  final _Calls calls;

  @override
  Future<ContactPhone> setContactPhone(
    String phoneE164, {
    required String idempotencyKey,
  }) {
    calls.phones.add(phoneE164);
    return super.setContactPhone(phoneE164, idempotencyKey: idempotencyKey);
  }
}

class _Referrals extends MockReferralRepository {
  _Referrals(super.db, super.behavior, this.calls);

  final _Calls calls;

  @override
  Future<void> claimCode(String code, {required String idempotencyKey}) async {
    calls.claims.add((code, idempotencyKey));
    if (calls.neverAnswer) return Completer<void>().future;
    await super.claimCode(code, idempotencyKey: idempotencyKey);
    if (calls.loseAnswers > 0) {
      calls.loseAnswers--;
      throw const AppError(ErrorCodes.network);
    }
  }
}
