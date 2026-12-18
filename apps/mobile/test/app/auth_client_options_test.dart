import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/auth_client_options.dart';
import 'package:suskii_mobile/app/secure_session_storage.dart';

void main() {
  test('the session lives in secure storage and is never read from a link', () {
    final options = appAuthClientOptions();
    expect(options.detectSessionInUri, isFalse);
    expect(options.localStorage, isA<SecureSessionStorage>());
  });
}
