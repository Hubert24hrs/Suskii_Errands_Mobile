import 'dart:async';
import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Job alerts (ADR-0059): when a new job reaches a provider, the phone beeps
/// and vibrates.
///
/// The server decides (`private.notification_alert`) and marks the push
/// `alert: "job"`. With the app closed or in the background, Android shows
/// that push itself on the [jobAlertChannelId] channel, and the channel owns
/// the sound and the vibration. With the app open Android shows nothing, so
/// [JobAlerts] shows it, on the same channel and with the same words: a lock
/// screen learns that a new errand or a call (ADR-0067) is there, not who,
/// what or where (SH-17, ADR-0078). Every other push that comes while the app
/// is open is said inside it (push_notifications.dart).
///
/// Android only. iOS push is not wired (no APNs key yet), so nothing rings
/// there.

/// Android fixes a channel's sound, vibration and importance when the channel
/// is first created, and after that they belong to the user: changing one
/// needs a new id (`job_alerts_v2`), not a new value here.
const jobAlertChannelId = 'job_alerts';
const jobAlertChannelName = 'Job alerts and calls';
const jobAlertChannelDescription =
    'New jobs near you, and calls about an errand';

/// `android/app/src/main/res/raw/job_alert.wav`, made by
/// `tool/sounds/generate_job_alert_tone.py`. `res/raw/keep.xml` keeps it
/// through resource shrinking, which would otherwise drop a file that only
/// Dart and the server name.
const jobAlertSound = 'job_alert';

/// Wait, buzz, pause, buzz, pause, buzz (milliseconds): in step with the
/// tone's three beeps, and the same pattern the server sends for Android 7
/// (`vibrate_timings` in supabase/functions/_shared/notifications/fcm.ts).
const jobAlertVibrationMs = <int>[0, 600, 200, 600, 200, 600];

/// The status-bar icon, `res/drawable/ic_stat_suskii.xml`: a white shape on
/// transparency, which is how Android draws a small icon. The launcher icon is
/// adaptive and drew as a solid block (audit 2026-12-19, B.6). The manifest
/// names the same icon for the pushes Android shows itself.
const jobAlertSmallIcon = 'ic_stat_suskii';

/// The push's visible text, exactly as the server sends it (fcm.ts).
const jobAlertTitle = 'Suskii : Errands & Meet';
const jobAlertBody = 'You have a new update. Open the app to see it.';
const newErrandAlertBody = 'New errand near you. Open the app to see it.';
const callAlertBody = 'Someone is calling you about an errand. Tap to answer.';

String jobAlertText(Map<String, Object?> data) => switch (data['kind']) {
  'request_matched' => newErrandAlertBody,
  'call_incoming' => callAlertBody,
  _ => jobAlertBody,
};

/// Whether a push is a job alert. The server decides and the app only reads
/// the mark, so a kind on its own never rings.
bool isJobAlert(Map<String, Object?> data) => data['alert'] == 'job';

AndroidNotificationChannel jobAlertChannel() => AndroidNotificationChannel(
  jobAlertChannelId,
  jobAlertChannelName,
  description: jobAlertChannelDescription,
  importance: Importance.max,
  sound: const RawResourceAndroidNotificationSound(jobAlertSound),
  vibrationPattern: Int64List.fromList(jobAlertVibrationMs),
  enableLights: true,
);

/// The same channel, as a notification shown on it. Android uses the
/// channel's settings; these only matter if the channel was deleted, when
/// showing recreates it from them.
NotificationDetails jobAlertDetails() => NotificationDetails(
  android: AndroidNotificationDetails(
    jobAlertChannelId,
    jobAlertChannelName,
    channelDescription: jobAlertChannelDescription,
    importance: Importance.max,
    priority: Priority.max,
    icon: jobAlertSmallIcon,
    sound: const RawResourceAndroidNotificationSound(jobAlertSound),
    vibrationPattern: Int64List.fromList(jobAlertVibrationMs),
    enableLights: true,
  ),
);

/// An Android notification id is 32 bits; the server's ids are not.
int jobAlertNotificationId(Map<String, Object?> data) =>
    (int.tryParse('${data['notification_id']}') ?? 0) & 0x7fffffff;

/// What a tap hands back: the keys a tapped push carries, so the tap is
/// routed by the same code as the push's own (`routeForPushLink`).
const _tapKeys = ['notification_id', 'kind', 'request_id', 'deep_link'];

String jobAlertTapPayload(Map<String, Object?> data) => jsonEncode({
  for (final key in _tapKeys)
    if (data[key] != null) key: '${data[key]}',
});

Map<String, String>? jobAlertTapData(String? payload) {
  if (payload == null || payload.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(payload);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  return {
    for (final key in _tapKeys)
      if (decoded[key] case final String value) key: value,
  };
}

/// Shows a push that arrived while the app was open, if it is a job alert,
/// and says whether it did. [show] is the platform call.
Future<bool> presentForegroundJobAlert(
  Map<String, Object?> data,
  Future<void> Function(int id, String payload) show,
) async {
  if (!isJobAlert(data)) return false;
  await show(jobAlertNotificationId(data), jobAlertTapPayload(data));
  return true;
}

/// Whether the phone lets Suskii show notifications, or null when it cannot
/// be told: a build without Firebase.
Future<bool?> readPhoneNotifications() async {
  try {
    final settings = await FirebaseMessaging.instance.getNotificationSettings();
    return settings.authorizationStatus != AuthorizationStatus.denied;
  } on Object {
    return null;
  }
}

final phoneNotificationsReaderProvider = Provider<Future<bool?> Function()>(
  (ref) => readPhoneNotifications,
);

/// [readPhoneNotifications], read again whenever the app comes back: the
/// answer changes in the phone's settings, where a refusal is sent.
final phoneNotificationsProvider = FutureProvider.autoDispose<bool?>((ref) {
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  return ref.watch(phoneNotificationsReaderProvider)();
});

/// A push's own taps and a job alert's, as one stream.
Stream<Map<String, String>> withJobAlertTaps(
  Stream<Map<String, String>> pushTaps,
  Stream<Map<String, String>>? alertTaps,
) {
  if (alertTaps == null) return pushTaps;
  final subscriptions = <StreamSubscription<Map<String, String>>>[];
  late final StreamController<Map<String, String>> merged;
  merged = StreamController<Map<String, String>>(
    onListen: () => subscriptions
      ..add(pushTaps.listen(merged.add, onError: merged.addError))
      ..add(alertTaps.listen(merged.add, onError: merged.addError)),
    onCancel: () => Future.wait(subscriptions.map((s) => s.cancel())),
  );
  return merged.stream;
}

/// Creates the channel at startup and shows the job alerts that arrive while
/// the app is open. A tap comes back as push data on [taps] or [launchTap].
class JobAlerts {
  JobAlerts._(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;
  final _taps = StreamController<Map<String, String>>.broadcast();
  bool _launchRead = false;

  /// Null off Android, or when the plugin will not start: the app works
  /// without it.
  static Future<JobAlerts?> start() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    final plugin = FlutterLocalNotificationsPlugin();
    // The channel first, and on its own: a push to a backgrounded app rings
    // through it whether or not the rest of this starts. Creating it needs
    // only the plugin's attachment to the engine, not `initialize`.
    try {
      await plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.createNotificationChannel(jobAlertChannel());
    } on Object {
      // Without it a job alert still arrives, with the default sound.
    }
    try {
      final alerts = JobAlerts._(plugin);
      await plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings(jobAlertSmallIcon),
        ),
        onDidReceiveNotificationResponse: alerts._tapped,
      );
      FirebaseMessaging.onMessage.listen(
        (message) => unawaited(
          alerts._present(message.data).catchError((Object _) => false),
        ),
      );
      return alerts;
    } on Object {
      return null;
    }
  }

  Stream<Map<String, String>> get taps => _taps.stream;

  /// The job alert that launched the app from a cold start, if any, once.
  ///
  /// The plugin keeps describing the same launch for as long as the process
  /// lives, so a second sign-in without a restart, perhaps as somebody else,
  /// would be sent to the first one's job again (audit 2026-12-19, B.7).
  Future<Map<String, String>?> launchTap() async {
    if (_launchRead) return null;
    _launchRead = true;
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    return jobAlertTapData(details.notificationResponse?.payload);
  }

  Future<bool> _present(Map<String, dynamic> data) => presentForegroundJobAlert(
    data,
    (id, payload) => _plugin.show(
      id: id,
      title: jobAlertTitle,
      body: jobAlertText(data),
      notificationDetails: jobAlertDetails(),
      payload: payload,
    ),
  );

  void _tapped(NotificationResponse response) {
    final data = jobAlertTapData(response.payload);
    if (data != null) _taps.add(data);
  }
}
