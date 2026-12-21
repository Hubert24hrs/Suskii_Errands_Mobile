import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/auth_client_options.dart';
import 'package:suskii_mobile/app/secure_session_storage.dart';

void main() {
  test('the session lives in secure storage and is never read from a link', () {
    final options = appAuthClientOptions('https://abc.supabase.co');
    expect(options.detectSessionInUri, isFalse);
    expect(options.localStorage, isA<SecureSessionStorage>());
  });

  test('the session is kept under the host of the backend URL', () async {
    final stored = <String, String>{};
    FlutterSecureStorage.setMockInitialValues(stored);
    final options = appAuthClientOptions('https://abc.supabase.co');
    await options.localStorage!.persistSession('session');
    expect(stored, <String, String>{
      'supabase.session.abc.supabase.co': 'session',
    });
  });
}
