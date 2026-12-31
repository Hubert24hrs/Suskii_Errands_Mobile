import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/job_alerts.dart';
import 'package:suskii_mobile/app/push_notifications.dart';
import 'package:suskii_mobile/app/router.dart';

/// What the server sends for a new job (fan_out_request + pushPayload), as
/// strings, the way FCM delivers data.
const _jobPush = <String, String>{
  'notification_id': '4242',
  'kind': 'request_matched',
  'title_key': 'notifRequestMatchedTitle',
  'request_id': 'b5999999-9999-4999-8999-aaaaaaaaaaaa',
  'deep_link': '/provider/requests/b5999999-9999-4999-8999-aaaaaaaaaaaa',
  'alert': 'job',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('isJobAlert', () {
    test("only the server's mark makes a job alert", () {
      expect(isJobAlert(_jobPush), isTrue);
      expect(isJobAlert(const {'alert': 'job'}), isTrue);
    });

    test('a new job without the mark is an ordinary push', () {
      // The kind alone never rings: quiet hours, or an older server.
      expect(isJobAlert({..._jobPush}..remove('alert')), isFalse);
      expect(isJobAlert(const {}), isFalse);
      expect(isJobAlert(const {'alert': 'siren'}), isFalse);
      expect(isJobAlert(const {'alert': null}), isFalse);
      expect(isJobAlert(const {'kind': 'offer_accepted'}), isFalse);
    });
  });

  group('the job_alerts channel', () {
    test('is loud: max importance, its own sound, the pattern, lights', () {
      final channel = jobAlertChannel();
      expect(channel.id, 'job_alerts');
      expect(channel.name, 'Job alerts and calls'); // ADR-0067
      expect(
        channel.description,
        'New jobs near you, and calls about an errand',
      );
      expect(channel.importance, Importance.max);
      expect(channel.playSound, isTrue);
      expect(channel.sound, isA<RawResourceAndroidNotificationSound>());
      expect(channel.sound!.sound, 'job_alert');
      expect(channel.enableVibration, isTrue);
      expect(channel.vibrationPattern, [0, 600, 200, 600, 200, 600]);
      expect(channel.enableLights, isTrue);
    });

    test('a foreground alert is shown on that same channel', () {
      final android = jobAlertDetails().android!;
      final channel = jobAlertChannel();
      expect(android.channelId, channel.id);
      expect(android.channelName, channel.name);
      expect(android.channelDescription, channel.description);
      expect(android.importance, Importance.max);
      expect(android.priority, Priority.max);
      expect(android.sound!.sound, channel.sound!.sound);
      expect(android.vibrationPattern, channel.vibrationPattern);
      expect(android.enableLights, isTrue);
    });

    test('agrees with what the server sends (fcm.ts)', () {
      // A channel and a push that disagree ring one way in the foreground and
      // another in the background, so the two are checked against each other.
      final fcm = File('../../supabase/functions/_shared/notifications/fcm.ts')
          .readAsStringSync();
      expect(fcm, contains('channel_id: "$jobAlertChannelId"'));
      expect(fcm, contains('sound: "$jobAlertSound"'));
      final timings = jobAlertVibrationMs
          .map((ms) => '"${ms == 0 ? '0' : ms / 1000}s"')
          .join(', ');
      expect(fcm, contains('vibrate_timings: [$timings]'));
      expect(fcm, contains('const TITLE = "$jobAlertTitle";'));
      expect(fcm, contains('const BODY = "$jobAlertBody";'));
    });

    test('its sound is in the app, and kept through resource shrinking', () {
      expect(
        File('android/app/src/main/res/raw/$jobAlertSound.wav').existsSync(),
        isTrue,
      );
      final keep = File('android/app/src/main/res/raw/keep.xml')
          .readAsStringSync();
      expect(keep, contains('@raw/$jobAlertSound'));
    });
  });

  group('a job alert while the app is open', () {
    test("is shown under the push's own id, with what a tap needs", () async {
      final shown = <(int, String)>[];
      final did = await presentForegroundJobAlert(_jobPush, (
        id,
        payload,
      ) async {
        shown.add((id, payload));
      });
      expect(did, isTrue);
      expect(shown, hasLength(1));
      expect(shown.single.$1, 4242);
      // The payload is what a tap hands back: ids and a link, nothing a lock
      // screen should not show.
      expect(jsonDecode(shown.single.$2), {
        'notification_id': '4242',
        'kind': 'request_matched',
        'request_id': 'b5999999-9999-4999-8999-aaaaaaaaaaaa',
        'deep_link': '/provider/requests/b5999999-9999-4999-8999-aaaaaaaaaaaa',
      });
    });

    test('any other push shows nothing, as before', () async {
      var calls = 0;
      for (final data in <Map<String, Object?>>[
        {..._jobPush}..remove('alert'),
        const {'kind': 'chat_message', 'notification_id': '9'},
        const {},
      ]) {
        expect(
          await presentForegroundJobAlert(data, (_, _) async => calls++),
          isFalse,
        );
      }
      expect(calls, 0);
    });

    test('a server id too big for Android still makes a valid id', () {
      expect(jobAlertNotificationId(const {'notification_id': '4242'}), 4242);
      final big = jobAlertNotificationId(const {
        'notification_id': '9223372036854775807',
      });
      expect(big, inInclusiveRange(0, 0x7fffffff));
      expect(jobAlertNotificationId(const {}), 0);
    });

    test('a new errand and a call say what they are, as the push itself does '
        '(fcm.ts)', () {
      expect(jobAlertTitle, 'Suskii : Errands & Meet');
      expect(
        jobAlertText(_jobPush),
        'New errand near you. Open the app to see it.',
      );
      expect(
        jobAlertText(const {'kind': 'call_incoming', 'alert': 'job'}),
        'Someone is calling you about an errand. Tap to answer.',
      );
      final fcm = File('../../supabase/functions/_shared/notifications/fcm.ts')
          .readAsStringSync();
      expect(fcm, contains('request_matched: { body: "$newErrandAlertBody"'));
      expect(fcm, contains('call_incoming: { body: "$callAlertBody"'));
    });

    test('a kind this build does not know gets the general line', () {
      expect(
        jobAlertText(const {'kind': 'something_new', 'alert': 'job'}),
        'You have a new update. Open the app to see it.',
      );
    });
  });

  group('a tap on a job alert', () {
    test('comes back as the push data, and opens the provider feed', () {
      final data = jobAlertTapData(jobAlertTapPayload(_jobPush))!;
      expect(data['deep_link'], _jobPush['deep_link']);
      expect(data['request_id'], _jobPush['request_id']);
      // Routed by the same code as a tapped push, so both open the same page.
      expect(
        routeForPushLink(
          data['deep_link'],
          UserMode.provider,
          requestId: data['request_id'],
        ),
        AppRoutes.providerFeed,
      );
    });

    test('a payload that is not one of ours is ignored', () {
      expect(jobAlertTapData(null), isNull);
      expect(jobAlertTapData(''), isNull);
      expect(jobAlertTapData('not json'), isNull);
      expect(jobAlertTapData('[1, 2]'), isNull);
      expect(jobAlertTapData('{"deep_link": 5, "other": "x"}'), isEmpty);
    });

    test('reaches the same listener as a tapped push', () async {
      final push = StreamController<Map<String, String>>.broadcast();
      final alerts = StreamController<Map<String, String>>.broadcast();
      final seen = <String?>[];
      final sub = withJobAlertTaps(
        push.stream,
        alerts.stream,
      ).listen((d) => seen.add(d['deep_link']));
      push.add(const {'deep_link': '/jobs/a'});
      alerts.add(const {'deep_link': '/provider/requests/b'});
      await Future<void>.delayed(Duration.zero);
      expect(seen, ['/jobs/a', '/provider/requests/b']);
      await sub.cancel();
      expect(push.hasListener || alerts.hasListener, isFalse);
    });

    test("with no job alerts, the push's own taps pass through untouched", () {
      final pushTaps = StreamController<Map<String, String>>().stream;
      expect(withJobAlertTaps(pushTaps, null), same(pushTaps));
    });
  });

  group('starting up on Android', () {
    const platform = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(platform, null);
    });

    test(
      'creates the channel first, even if the plugin will not start',
      () async {
        // A failed initialise must not cost the background alarm: Android
        // rings a backgrounded push through the channel, not through this code.
        messenger.setMockMethodCallHandler(platform, (call) async {
          calls.add(call);
          if (call.method == 'initialize') {
            throw PlatformException(code: 'invalid_icon');
          }
          return null;
        });
        expect(await JobAlerts.start(), isNull);
        expect(calls.first.method, 'createNotificationChannel');
        final channel = Map<String, Object?>.from(calls.first.arguments as Map);
        expect(channel['id'], 'job_alerts');
        expect(channel['name'], 'Job alerts and calls');
        expect(
          channel['description'],
          'New jobs near you, and calls about an errand',
        );
        expect(channel['importance'], Importance.max.value);
        expect(channel['playSound'], isTrue);
        expect(channel['sound'], 'job_alert');
        // 0 is the plugin's `rawResource`: a file in res/raw, not a URI.
        expect(channel['soundSource'], 0);
        expect(channel['enableVibration'], isTrue);
        expect(channel['vibrationPattern'], [0, 600, 200, 600, 200, 600]);
        expect(channel['enableLights'], isTrue);
        expect(calls.map((c) => c.method), contains('initialize'));
      },
    );
  });
}
