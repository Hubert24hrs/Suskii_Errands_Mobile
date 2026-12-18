import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:suskii_core/suskii_core.dart';

/// Crash and error reporting (audit 2026-09-27 Y.15). Off unless the flavor
/// carries a DSN. Nothing personal leaves the device: no user, no request
/// bodies, no breadcrumbs from HTTP, no screenshots (spec security.mobile:
/// "No sensitive data in logs, analytics events, or crash reports").
Future<void> runWithCrashReporting(
  AppConfig config,
  String release,
  Future<void> Function() appRunner,
) async {
  if (config.sentryDsn.isEmpty) {
    await appRunner();
    return;
  }
  await SentryFlutter.init((options) {
    options
      ..dsn = config.sentryDsn
      ..environment = config.flavor.name
      ..release = release
      ..sendDefaultPii = false
      ..attachScreenshot = false
      ..enableAutoPerformanceTracing = false
      ..beforeSend = scrubEvent
      ..beforeBreadcrumb = scrubBreadcrumb;
  }, appRunner: appRunner);
}

/// Strips identity and request payloads from an event before it is sent,
/// and the quoted values inside error messages (see [scrubErrorText]).
SentryEvent? scrubEvent(SentryEvent event, Hint hint) {
  event
    ..user = null
    ..request = null
    ..serverName = null;
  for (final exception in event.exceptions ?? const <SentryException>[]) {
    exception.value = scrubErrorText(exception.value);
  }
  final message = event.message;
  if (message != null) {
    message
      ..formatted = scrubErrorText(message.formatted) ?? ''
      ..params = null;
  }
  return event;
}

final RegExp _quoted = RegExp('"[^"]*"');

/// An error message with its quoted values blanked. A server error often
/// quotes back what was sent (`invalid input syntax for type uuid: "..."`),
/// and that can be somebody's input. The message around it, the `ERR_` code
/// and the SQLSTATE stay, because those are what a crash report is for.
String? scrubErrorText(String? text) => text?.replaceAll(_quoted, '"…"');

/// HTTP breadcrumbs carry URLs with ids and query strings; drop them.
Breadcrumb? scrubBreadcrumb(Breadcrumb? breadcrumb, Hint hint) {
  if (breadcrumb == null) return null;
  if (breadcrumb.type == 'http' || breadcrumb.category == 'http') return null;
  return breadcrumb;
}
