import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// Device preferences that survive a restart: the first-run flag, the
/// country and language before sign-in, and the theme. None of it is
/// sensitive — the session lives in secure storage (`secure_session_storage`)
/// — so plain SharedPreferences is the right tool (audit 2026-09-27 Y.14).
///
/// Overridden in `main()` with the instance loaded before the first frame,
/// and in tests with `SharedPreferences.setMockInitialValues`.
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('sharedPreferencesProvider not overridden'),
);

abstract final class _Keys {
  static const String welcomeSeen = 'welcome_seen';
  static const String addressPromptSeen = 'address_prompt_seen';
  static const String country = 'country_code';
  static const String locale = 'locale';
  static const String themeMode = 'theme_mode';
  static const String backendHost = 'backend_host';
}

/// First-run flag: until it is set, signed-out users see welcome →
/// onboarding → auth.
class WelcomeSeenController extends Notifier<bool> {
  @override
  bool build() =>
      ref.watch(sharedPreferencesProvider).getBool(_Keys.welcomeSeen) ?? false;

  void set(bool value) {
    state = value;
    unawaited(
      ref.read(sharedPreferencesProvider).setBool(_Keys.welcomeSeen, value),
    );
  }
}

final welcomeSeenProvider = NotifierProvider<WelcomeSeenController, bool>(
  WelcomeSeenController.new,
);

/// The home address step after sign in (2026-12-01) was answered on this
/// device: saved, typed or put off. Asked once; the profile keeps the way
/// back to it.
class AddressPromptSeenController extends Notifier<bool> {
  @override
  bool build() =>
      ref.watch(sharedPreferencesProvider).getBool(_Keys.addressPromptSeen) ??
      false;

  void set(bool value) {
    state = value;
    unawaited(
      ref
          .read(sharedPreferencesProvider)
          .setBool(_Keys.addressPromptSeen, value),
    );
  }
}

final addressPromptSeenProvider =
    NotifierProvider<AddressPromptSeenController, bool>(
      AddressPromptSeenController.new,
    );

/// Accounts do not carry over to another backend (an update can move the app
/// to a new Supabase project), so what the last one answered is forgotten and
/// the next account is asked again. Device settings are kept. Awaited in
/// `main()` before the first frame; no recorded host counts as a change.
Future<void> forgetAccountPreferencesOnBackendChange(
  SharedPreferences prefs,
  String backendUrl,
) async {
  final host = Uri.parse(backendUrl).host;
  if (prefs.getString(_Keys.backendHost) == host) return;
  // Forget first, so dying before the host is recorded repeats this rather
  // than skipping it.
  await prefs.remove(_Keys.addressPromptSeen);
  await prefs.setString(_Keys.backendHost, host);
}

/// The country the device is in, detected once per launch
/// (`detectDeviceCountry`); null when no signal names a served country.
/// Overridden in `main()`.
final deviceCountryProvider = Provider<String?>((ref) => null);

/// The country sent as the bootstrap hint and as sign-up metadata (ISO 3166-1
/// alpha-2): the one the device is in, else one stored by an older build's
/// country picker, else null. Nobody chooses it any more (owner, 2026-10-24),
/// and the server still has the last word: `get_bootstrap` serves a country
/// only while it is open.
class SelectedCountryController extends Notifier<String?> {
  @override
  String? build() =>
      ref.watch(deviceCountryProvider) ??
      ref.watch(sharedPreferencesProvider).getString(_Keys.country);

  void set(String countryCode) {
    state = countryCode;
    unawaited(
      ref.read(sharedPreferencesProvider).setString(_Keys.country, countryCode),
    );
  }
}

final selectedCountryProvider =
    NotifierProvider<SelectedCountryController, String?>(
      SelectedCountryController.new,
    );

/// null = follow system / country default. A stored code the app no longer
/// ships (`pcm`, removed 2026-12-01) reads as null, so English shows.
class LocaleController extends Notifier<Locale?> {
  @override
  Locale? build() {
    final code = ref.watch(sharedPreferencesProvider).getString(_Keys.locale);
    final supported = AppLocalizations.supportedLocales.any(
      (Locale l) => l.languageCode == code,
    );
    return code == null || !supported ? null : Locale(code);
  }

  void setLocale(Locale? locale) {
    state = locale;
    final prefs = ref.read(sharedPreferencesProvider);
    if (locale == null) {
      unawaited(prefs.remove(_Keys.locale));
    } else {
      unawaited(prefs.setString(_Keys.locale, locale.languageCode));
    }
  }
}

final localeControllerProvider = NotifierProvider<LocaleController, Locale?>(
  LocaleController.new,
);

/// Dark-first: a fresh install follows the system, and the system default on
/// most handsets in the launch markets is dark.
class ThemeModeController extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    final name = ref
        .watch(sharedPreferencesProvider)
        .getString(_Keys.themeMode);
    return ThemeMode.values.asNameMap()[name] ?? ThemeMode.system;
  }

  void setThemeMode(ThemeMode mode) {
    state = mode;
    unawaited(
      ref.read(sharedPreferencesProvider).setString(_Keys.themeMode, mode.name),
    );
  }
}

final themeModeControllerProvider =
    NotifierProvider<ThemeModeController, ThemeMode>(ThemeModeController.new);
