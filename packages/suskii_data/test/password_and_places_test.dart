import 'package:supabase/supabase.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Answers a sign up with [answer], or takes it when there is none.
class _SignUpGateway implements SupabaseGateway, GoTrueClient {
  _SignUpGateway(this.answer);

  final Object? answer;

  @override
  GoTrueClient get auth => this;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.memberName == #signUp
      ? answer == null
            ? Future<AuthResponse>.value(AuthResponse())
            : Future<AuthResponse>.error(answer!)
      : super.noSuchMethod(invocation);
}

/// Email and password sign in and the home address (2026-12-01).
void main() {
  late MockDatabase db;
  late MockBehavior behavior;

  setUp(() {
    db = MockDatabase();
    behavior = MockBehavior(latency: Duration.zero);
  });

  group('Supabase Auth codes for passwords', () {
    test('a wrong password and an unknown email are the same code', () {
      expect(
        mapSupabaseError(
          const AuthApiException(
            'Invalid login credentials',
            code: 'invalid_credentials',
          ),
        ).code,
        ErrorCodes.invalidCredentials,
      );
    });

    test("unconfirmed, weak and unchanged passwords, and a staff account's, "
        'map to their codes', () {
      expect(
        mapSupabaseError(
          const AuthApiException('x', code: 'email_not_confirmed'),
        ).code,
        ErrorCodes.emailNotConfirmed,
      );
      expect(
        mapSupabaseError(const AuthApiException('x', code: 'weak_password'))
            .code,
        ErrorCodes.weakPassword,
      );
      expect(
        mapSupabaseError(const AuthApiException('x', code: 'same_password'))
            .code,
        ErrorCodes.samePassword,
      );
      expect(
        mapSupabaseError(const AuthApiException('x', code: 'insufficient_aal'))
            .code,
        ErrorCodes.secondFactorRequired,
      );
    });
  });

  group('signing up with an email that already has an account', () {
    Future<void> signUp(Object? answer) =>
        SupabaseAuthRepository(_SignUpGateway(answer))
            .signUpWithPassword('ada@example.com', 'letters-and-1');

    // On our projects GoTrue says so, and the page read "Something went wrong.
    // Please try again." instead of what to do.
    test('completes like a new one', () async {
      await signUp(null);
      await signUp(
        const AuthApiException(
          'User already registered',
          statusCode: '422',
          code: 'user_already_exists',
        ),
      );
    });

    test('and any other refusal is still said', () async {
      await expectLater(
        signUp(
          const AuthApiException('x', statusCode: '422', code: 'weak_password'),
        ),
        throwsA(
          isA<AppError>().having(
            (AppError e) => e.code,
            'code',
            ErrorCodes.weakPassword,
          ),
        ),
      );
      await expectLater(
        signUp(
          const AuthApiException(
            'x',
            statusCode: '422',
            code: 'signup_disabled',
          ),
        ),
        throwsA(
          isA<AppError>().having(
            (AppError e) => e.code,
            'code',
            ErrorCodes.unknown,
          ),
        ),
      );
    });
  });

  group('MockAuthRepository passwords', () {
    test('sign up, confirm, then only that password signs in', () async {
      final auth = MockAuthRepository(db, behavior);
      await expectLater(
        auth.signUpWithPassword('new@example.com', 'lettersonly'),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.weakPassword,
          ),
        ),
      );
      await auth.signUpWithPassword('new@example.com', 'errands2026');
      await auth.confirmSignUp('new@example.com', '123456');
      await auth.signOut();
      await expectLater(
        auth.signInWithPassword('new@example.com', 'errands2025'),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.invalidCredentials,
          ),
        ),
      );
      final user = await auth.signInWithPassword(
        'NEW@example.com',
        'errands2026',
      );
      expect(user.id, behavior.currentUserId);
    });

    test('a reset code signs in and sets the password', () async {
      final auth = MockAuthRepository(db, behavior);
      await auth.requestPasswordReset('ada@example.com');
      await auth.verifyPasswordReset('ada@example.com', '123456');
      await auth.updatePassword('newpass2026');
      await auth.signOut();
      await expectLater(
        auth.signInWithPassword('ada@example.com', 'errands2026'),
        throwsA(isA<AppError>()),
      );
      await auth.signInWithPassword('ada@example.com', 'newpass2026');
    });
  });

  group('MockPlacesRepository', () {
    test('one home address, moved in place, replayed by its key', () async {
      final places = MockPlacesRepository(db, behavior);
      expect(await places.getHomePlace(), isNull);
      const lekki = GeoPoint(latitude: 6.4459, longitude: 3.475);
      final first = await places.setHomePlace(
        '12 Admiralty Way',
        lekki,
        idempotencyKey: 'key-home-0000000001',
      );
      final replay = await places.setHomePlace(
        '12 Admiralty Way',
        lekki,
        idempotencyKey: 'key-home-0000000001',
      );
      expect(replay.id, first.id);
      final moved = await places.setHomePlace(
        '3 Bourdillon Road',
        const GeoPoint(latitude: 6.45, longitude: 3.43),
        idempotencyKey: 'key-home-0000000002',
      );
      expect(moved.id, first.id);
      expect((await places.getHomePlace())!.label, '3 Bourdillon Road');
    });

    test('reverse geocoding names a street, or is unavailable', () async {
      final places = MockPlacesRepository(db, behavior);
      expect(
        await places.reverseGeocode(
          const GeoPoint(latitude: 6.4459, longitude: 3.475),
        ),
        '12 Admiralty Way, Lekki Phase 1, Lagos',
      );
      behavior.geocodingAvailable = false;
      await expectLater(
        places.reverseGeocode(
          const GeoPoint(latitude: 6.4459, longitude: 3.475),
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.featureUnavailable,
          ),
        ),
      );
    });

    test('an address search answers in the country asked for, or not at all, '
        'or is unavailable', () async {
      final places = MockPlacesRepository(db, behavior);
      final found = await places.searchAddress(
        '3 bourdillon road',
        countryCode: 'NG',
      );
      expect(found!.label, '3 Bourdillon Road, Ikoyi, Lagos');
      expect(found.point.latitude, 6.45);
      expect(
        await places.searchAddress('3 bourdillon road', countryCode: 'RW'),
        isNull,
      );
      expect(
        await places.searchAddress('nowhere at all', countryCode: 'NG'),
        isNull,
      );
      behavior.geocodingAvailable = false;
      await expectLater(
        places.searchAddress('3 bourdillon road', countryCode: 'NG'),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.featureUnavailable,
          ),
        ),
      );
    });
  });
}
