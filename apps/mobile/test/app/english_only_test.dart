import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/preferences.dart';

/// English only (owner, 2026-12-01): Pidgin is gone, and somebody who chose
/// it on an older build sees English without being asked anything.
void main() {
  Future<ProviderContainer> containerWith(Map<String, Object> prefs) async {
    SharedPreferences.setMockInitialValues(prefs);
    final shared = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: <Override>[
        sharedPreferencesProvider.overrideWithValue(shared),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('the app ships English only', () {
    expect(
      AppLocalizations.supportedLocales.map((Locale l) => l.languageCode),
      <String>['en'],
    );
  });

  test('a stored pcm choice reads as no choice, so English shows', () async {
    final container = await containerWith(<String, Object>{'locale': 'pcm'});
    expect(container.read(localeControllerProvider), isNull);
  });

  test('a stored en choice is kept', () async {
    final container = await containerWith(<String, Object>{'locale': 'en'});
    expect(container.read(localeControllerProvider), const Locale('en'));
  });
}
