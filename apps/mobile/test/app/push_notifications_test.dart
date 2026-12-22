import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/push_notifications.dart';
import 'package:suskii_mobile/app/router.dart';

class FakeMessaging implements PushMessaging {
  int permissionRequests = 0;
  int deletes = 0;
  String? currentToken = 'tok-1';
  Map<String, String>? launch;
  final refreshes = StreamController<String>.broadcast();
  final tapped = StreamController<Map<String, String>>.broadcast();
  final arrived = StreamController<Map<String, String>>.broadcast();

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return true;
  }

  @override
  Future<String?> token() async => currentToken;

  @override
  Stream<String> get tokenRefreshes => refreshes.stream;

  @override
  Future<void> deleteToken() async {
    deletes++;
    currentToken = null;
  }

  @override
  Future<Map<String, String>?> launchTap() async => launch;

  @override
  Stream<Map<String, String>> get taps => tapped.stream;

  @override
  Stream<Map<String, String>> get arrivals => arrived.stream;
}

const id = '6f1c2a9e-1b2c-4d3e-8f90-123456789abc';

void main() {
  group('routeForPushLink', () {
    test(
      'a job opens the request for a customer and the job for a provider',
      () {
        expect(
          routeForPushLink('/jobs/$id', UserMode.customer),
          '/customer/requests/$id',
        );
        expect(
          routeForPushLink('/jobs/$id', UserMode.provider),
          '/provider/jobs/$id',
        );
      },
    );

    test('an incoming call opens the call screen for its job, either side', () {
      const call = '11111111-2222-4333-8444-555555555555';
      expect(
        routeForPushLink('/calls/$call', UserMode.customer, requestId: id),
        '/customer/requests/$id/call',
      );
      expect(
        routeForPushLink('/calls/$call', UserMode.provider, requestId: id),
        '/provider/jobs/$id/call',
      );
      // Without the job it carries, a call link cannot be followed.
      expect(
        routeForPushLink('/calls/$call', UserMode.customer),
        '/customer/home',
      );
    });

    test('offers on a request open the request', () {
      expect(
        routeForPushLink('/requests/$id/offers', UserMode.customer),
        '/customer/requests/$id',
      );
    });

    test('chat follows the mode', () {
      expect(
        routeForPushLink('/chat/$id', UserMode.customer),
        '/customer/requests/$id/chat',
      );
      expect(
        routeForPushLink('/chat/$id', UserMode.provider),
        '/provider/jobs/$id/chat',
      );
    });

    test('named screens map to their routes', () {
      expect(
        routeForPushLink('/earnings', UserMode.provider),
        AppRoutes.providerEarnings,
      );
      // The payout-account check notifications (either mode).
      for (final mode in UserMode.values) {
        expect(
          routeForPushLink('/earnings/payout-accounts', mode),
          AppRoutes.payoutAccounts,
        );
      }
      expect(
        routeForPushLink('/referrals', UserMode.customer),
        AppRoutes.customerReferrals,
      );
      // A reply from support, and what staff decided about the account: each
      // opens in the mode the person is in (V1).
      for (final mode in UserMode.values) {
        expect(routeForPushLink('/support/$id', mode), '/customer/support/$id');
      }
      expect(
        routeForPushLink('/account', UserMode.customer),
        AppRoutes.customerProfile,
      );
      expect(
        routeForPushLink('/account', UserMode.provider),
        AppRoutes.providerProfile,
      );
      expect(
        routeForPushLink('/provider/jobs/$id', UserMode.provider),
        '/provider/jobs/$id',
      );
      expect(
        routeForPushLink('/provider/documents', UserMode.provider),
        AppRoutes.providerKyc,
      );
      // A legacy meet-up push now opens the meet-up under Meet's Events.
      expect(
        routeForPushLink('/meet/$id', UserMode.customer),
        '/meet/events/$id',
      );
    });

    test('Meet v5 links open the screen they name (design §6.9)', () {
      for (final UserMode mode in UserMode.values) {
        expect(routeForPushLink('/meet/chats/$id', mode), '/meet/chats/$id');
        expect(
          routeForPushLink('/meet/matches/$id', mode),
          '/meet/matches/$id',
        );
        expect(routeForPushLink('/meet/likes', mode), AppRoutes.meetLikes);
        expect(
          routeForPushLink('/meet/likes?tab=requests', mode),
          AppRoutes.meetLikes,
        );
        // A message request (meet_send_reach_request).
        expect(
          routeForPushLink('/meet/requests', mode),
          AppRoutes.meetRequests,
        );
        expect(
          routeForPushLink('/meet/statuses/$id', mode),
          '/meet/statuses/$id',
        );
        expect(routeForPushLink('/meet/me', mode), AppRoutes.meetMe);
        expect(
          routeForPushLink('/meet/me/photos', mode),
          AppRoutes.meetMePhotos,
        );
        // The photo-verification result (meet_v5_verification).
        expect(
          routeForPushLink('/meet/me/verify', mode),
          AppRoutes.meetMeVerify,
        );
        expect(routeForPushLink('/meet/events/$id', mode), '/meet/events/$id');
        // M2/M3 links and anything else open Meet, which decides.
        expect(routeForPushLink('/meet/cowries', mode), AppRoutes.meet);
        expect(routeForPushLink('/meet/calls/$id', mode), AppRoutes.meet);
        expect(routeForPushLink('/meet', mode), AppRoutes.meet);
        expect(routeForPushLink('/meet/chats/../x', mode), AppRoutes.meet);
        expect(routeForPushLink('/meet/chats', mode), AppRoutes.meet);
      }
    });

    test(
      'what only a provider can open is never the way in for a customer',
      () {
        // Followed in customer mode only when the app could not switch, because
        // the person is not a provider (V6).
        for (final (String link, String page) in <(String, String)>[
          // Money a referral earned, or a payout account of theirs.
          ('/earnings', AppRoutes.customerWallet),
          ('/offers', AppRoutes.customerHome),
          ('/business', AppRoutes.customerHome),
          ('/provider/jobs/$id', AppRoutes.customerHome),
          ('/provider/requests/$id', AppRoutes.customerHome),
          // Being checked comes before being a provider.
          ('/provider/documents', AppRoutes.providerKyc),
        ]) {
          expect(routeForPushLink(link, UserMode.customer), page, reason: link);
        }
        // What the server sends a provider for a new errand nearby.
        expect(
          routeForPushLink('/provider/requests/$id', UserMode.provider),
          AppRoutes.providerFeed,
        );
      },
    );

    test('a verification decision opens the provider checklist', () {
      // decide_kyc_step links to /verify, and the only steps a person can
      // send are a provider's. It used to open the customer identity page,
      // where nothing on a real backend can be finished.
      for (final mode in UserMode.values) {
        expect(routeForPushLink('/verify', mode), AppRoutes.providerKyc);
      }
    });

    test('anything unknown or malformed opens home, never a dead end', () {
      expect(routeForPushLink(null, UserMode.customer), AppRoutes.customerHome);
      expect(
        routeForPushLink('https://evil.example/x', UserMode.customer),
        AppRoutes.customerHome,
      );
      expect(
        routeForPushLink('/jobs/../../admin', UserMode.customer),
        AppRoutes.customerHome,
      );
      expect(
        routeForPushLink('/nope', UserMode.provider),
        AppRoutes.providerFeed,
      );
    });
  });

  group('PushRegistration', () {
    late FakeMessaging messaging;
    late SharedPreferences prefs;
    late List<(String, String)> registered;
    late List<Map<String, String>> navigated;

    PushRegistration make() => PushRegistration(
      messaging: messaging,
      prefs: prefs,
      register: (fingerprint, token) async =>
          registered.add((fingerprint, token)),
      navigate: navigated.add,
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      prefs = await SharedPreferences.getInstance();
      messaging = FakeMessaging();
      registered = <(String, String)>[];
      navigated = <Map<String, String>>[];
    });

    test(
      'sign-in asks once and registers the token under one install id',
      () async {
        final r = make();
        await r.signedIn();
        await r.signedIn();
        expect(messaging.permissionRequests, 1);
        expect(registered.length, 2);
        expect(registered.first.$2, 'tok-1');
        expect(registered.first.$1, startsWith('install:'));
        expect(registered.first.$1, registered.last.$1);
        await r.dispose();
      },
    );

    test('a refreshed token is registered again', () async {
      final r = make();
      await r.signedIn();
      messaging.refreshes.add('tok-2');
      await Future<void>.delayed(Duration.zero);
      expect(registered.last.$2, 'tok-2');
      await r.dispose();
    });

    test('a push that launched the app is followed after sign-in', () async {
      messaging.launch = {'deep_link': '/jobs/$id'};
      final r = make();
      await r.signedIn();
      expect(navigated, [
        {'deep_link': '/jobs/$id'},
      ]);
      await r.dispose();
    });

    test('a failed registration does not lose the launch', () async {
      messaging.launch = {'deep_link': '/jobs/$id'};
      final r = PushRegistration(
        messaging: messaging,
        prefs: prefs,
        register: (_, _) => throw const AppError(ErrorCodes.network),
        navigate: navigated.add,
      );
      await expectLater(r.signedIn(), throwsA(isA<AppError>()));
      expect(navigated, [
        {'deep_link': '/jobs/$id'},
      ]);
      await r.dispose();
    });

    test(
      'a launch is followed once, not again after signing out and in',
      () async {
        // As the job alert's launch details do: the same answer every call.
        messaging.launch = {'deep_link': '/jobs/$id'};
        final r = make();
        await r.signedIn();
        await r.signedOut();
        await r.signedIn();
        expect(navigated, [
          {'deep_link': '/jobs/$id'},
        ]);
        await r.dispose();
      },
    );

    test('a tap while running is followed', () async {
      final r = make();
      await r.signedIn();
      messaging.tapped.add({'deep_link': '/earnings'});
      await Future<void>.delayed(Duration.zero);
      expect(navigated.single['deep_link'], '/earnings');
      await r.dispose();
    });

    test('one that comes while the app is open is handed on once', () async {
      final said = <Map<String, String>>[];
      final r = PushRegistration(
        messaging: messaging,
        prefs: prefs,
        register: (_, _) async {},
        navigate: navigated.add,
        announce: said.add,
      );
      await r.signedIn();
      await r.signedOut();
      await r.signedIn();
      messaging.arrived.add({'kind': 'offer_received'});
      await Future<void>.delayed(Duration.zero);
      expect(said, [
        {'kind': 'offer_received'},
      ]);
      expect(navigated, isEmpty);
      await r.dispose();
    });

    test(
      'sign-out drops the token so the next person does not get these alerts',
      () async {
        final r = make();
        await r.signedIn();
        await r.signedOut();
        expect(messaging.deletes, 1);
        messaging.refreshes.add('tok-3');
        await Future<void>.delayed(Duration.zero);
        expect(registered.where((e) => e.$2 == 'tok-3'), isEmpty);
        await r.dispose();
      },
    );

    test('no token yet means nothing is registered', () async {
      messaging.currentToken = null;
      final r = make();
      await r.signedIn();
      expect(registered, isEmpty);
      await r.dispose();
    });
  });
}
