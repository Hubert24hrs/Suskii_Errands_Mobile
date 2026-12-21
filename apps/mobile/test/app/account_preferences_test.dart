import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suskii_mobile/app/preferences.dart';

/// An update that moves the app to another backend forgets what the last
/// backend's account answered on this device, and keeps what belongs to the
/// device itself.
void main() {
  const backend = 'https://new-ref.supabase.co';
  const deviceKeys = <String, Object>{
    'welcome_seen': true,
    'country_code': 'NG',
    'locale': 'en',
    'theme_mode': 'dark',
    'push.install_id': 'install-1',
    'push.permission_asked': true,
    'meet_data_saver': true,
  };

  Future<SharedPreferences> prefsWith(Map<String, Object> values) {
    SharedPreferences.setMockInitialValues(<String, Object>{
      ...deviceKeys,
      'address_prompt_seen': true,
      ...values,
    });
    return SharedPreferences.getInstance();
  }

  void expectDeviceKeysKept(SharedPreferences prefs) {
    for (final entry in deviceKeys.entries) {
      expect(prefs.get(entry.key), entry.value, reason: entry.key);
    }
  }

  test('the first start of this build asks the address again', () async {
    final prefs = await prefsWith(const <String, Object>{});

    await forgetAccountPreferencesOnBackendChange(prefs, backend);

    expect(prefs.containsKey('address_prompt_seen'), isFalse);
    expect(prefs.getString('backend_host'), 'new-ref.supabase.co');
    expectDeviceKeysKept(prefs);
    final container = ProviderContainer(
      overrides: <Override>[sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    expect(container.read(addressPromptSeenProvider), isFalse);
  });

  test('a change of backend forgets the answer and keeps the device', () async {
    final prefs = await prefsWith(const <String, Object>{
      'backend_host': 'old-ref.supabase.co',
    });

    await forgetAccountPreferencesOnBackendChange(prefs, backend);

    expect(prefs.containsKey('address_prompt_seen'), isFalse);
    expect(prefs.getString('backend_host'), 'new-ref.supabase.co');
    expectDeviceKeysKept(prefs);
  });

  test('the same backend keeps the answer', () async {
    final prefs = await prefsWith(const <String, Object>{
      'backend_host': 'new-ref.supabase.co',
    });

    await forgetAccountPreferencesOnBackendChange(prefs, backend);

    expect(prefs.getBool('address_prompt_seen'), isTrue);
    expect(prefs.getString('backend_host'), 'new-ref.supabase.co');
    expectDeviceKeysKept(prefs);
  });
}
