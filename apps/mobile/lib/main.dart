import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';

import 'app/app.dart';
import 'app/auth_client_options.dart';
import 'app/crash_reporting.dart';
import 'app/device_country.dart';
import 'app/providers.dart';
import 'app/push_notifications.dart';
import 'app/release_error_widget.dart';
import 'app/revenuecat_store.dart';

/// Single entrypoint; the flavor comes from --dart-define-from-file:
///   flutter run --flavor dev --dart-define-from-file=config/env/dev.json
///
/// Supabase is initialized only when the flavor carries a URL + anon key;
/// until a project is provisioned the app runs entirely on the mock layer.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final config = AppConfig.fromEnvironment();
  // The release script refuses to build with a secret Supabase key; this
  // refuses to run with one. The message names the kind of key, never the
  // key itself.
  final keyProblem = clientKeyProblem(config.supabaseAnonKey);
  if (keyProblem != null) {
    throw StateError(
      'SUPABASE_ANON_KEY is $keyProblem. An app carries only the '
      'publishable (anon) key.',
    );
  }
  // A screen that fails to build shows a plain sentence, not the error.
  if (kReleaseMode) {
    ErrorWidget.builder = (_) => const ReleaseErrorWidget();
  }
  final info = await PackageInfo.fromPlatform();
  final prefs = await SharedPreferences.getInstance();
  final deviceCountry = await detectDeviceCountry();
  registerDesignLicenses();

  await runWithCrashReporting(
    config,
    '${info.packageName}@${info.version}+${info.buildNumber}',
    () async {
      // Every layout is designed for portrait on phones (audit Y.24).
      await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]);
      if (!config.usesMockBackend) {
        // Before runApp, so the router never reads what the last backend's
        // account answered.
        await forgetAccountPreferencesOnBackendChange(
          prefs,
          config.supabaseUrl,
        );
        await Supabase.initialize(
          url: config.supabaseUrl,
          publishableKey: config.supabaseAnonKey,
          authOptions: appAuthClientOptions(config.supabaseUrl),
        );
      }
      // The VIP store, once, and only when this build carries the
      // platform's public RevenueCat key; a mock build never touches it.
      final storeKey = config.usesMockBackend
          ? ''
          : revenueCatKeyFor(config, defaultTargetPlatform);
      if (storeKey.isNotEmpty) {
        unawaited(
          RevenueCatSubscriptionStore(storeKey)
              .configure()
              .catchError((Object _) {}),
        );
      }
      // Only a build with a backend registers for push: a mock build has no
      // server to tell the token to.
      final push = config.usesMockBackend ? null : await initializePush(config);
      runApp(
        ProviderScope(
          retry: appRetry,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            pushMessagingProvider.overrideWithValue(push),
            deviceCountryProvider.overrideWithValue(deviceCountry),
            appPackageNameProvider.overrideWithValue(info.packageName),
            appVersionProvider.overrideWithValue(
              '${info.version} (${info.buildNumber})',
            ),
          ],
          child: const SuskiiApp(),
        ),
      );
    },
  );
}
