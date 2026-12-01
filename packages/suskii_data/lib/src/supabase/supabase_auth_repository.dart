import 'package:supabase/supabase.dart' hide AuthState;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_error_mapping.dart';
import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// Column list for the caller's own `profiles` row, shared with
/// SupabaseUserRepository (explicit lists — `*` naming an ungranted column
/// fails the whole query).
const String profileRowColumns =
    'user_id, display_name, country_code, language, avatar_path, '
    'active_mode, customer_verification, provider_verification, '
    'trust_level, created_at, role_selected_at, signup_role';

/// User metadata sent with an OTP request. GoTrue applies it only when the
/// request creates the user, and `private.handle_new_user` validates it
/// against the open countries, so it is a preference, not a claim.
Map<String, dynamic>? signUpMetadata({String? countryCode, String? language}) {
  final data = <String, dynamic>{
    if (countryCode != null && countryCode.isNotEmpty)
      'country_code': countryCode.toUpperCase(),
    if (language != null && language.isNotEmpty) 'language': language,
  };
  return data.isEmpty ? null : data;
}

/// AuthRepository over Supabase Auth (GoTrue) + the `profiles` row (own row
/// only — RLS). Phone/email OTP are GoTrue's, and Google/Apple sign-in is
/// GoTrue's `signInWithIdToken` with a token the device's native SDK issued.
class SupabaseAuthRepository implements AuthRepository {
  SupabaseAuthRepository(this._gateway);

  final SupabaseGateway _gateway;

  @override
  Stream<AuthState> authStateChanges() =>
      _gateway.auth.onAuthStateChange.asyncMap((authEvent) async {
        final session = authEvent.session;
        if (session == null || authEvent.event == AuthChangeEvent.signedOut) {
          return const AuthState(status: AuthStatus.signedOut);
        }
        try {
          return AuthState(
            status: AuthStatus.signedIn,
            user: await _fetchProfile(),
          );
        } on Object {
          // Profile unreadable (e.g. mid-signup before the row exists): the
          // session is real, the profile is not yet.
          return const AuthState(status: AuthStatus.signedIn);
        }
      });

  @override
  Future<void> requestPhoneOtp(
    String phoneE164, {
    String? countryCode,
    String? language,
  }) async {
    try {
      await _gateway.auth.signInWithOtp(
        phone: phoneE164,
        data: signUpMetadata(countryCode: countryCode, language: language),
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
  }

  @override
  Future<AppUser> verifyPhoneOtp(String phoneE164, String code) async {
    try {
      await _gateway.auth.verifyOTP(
        type: OtpType.sms,
        phone: phoneE164,
        token: code,
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
    return _fetchProfile();
  }

  @override
  Future<void> requestEmailOtp(
    String email, {
    String? countryCode,
    String? language,
  }) async {
    try {
      await _gateway.auth.signInWithOtp(
        email: email,
        data: signUpMetadata(countryCode: countryCode, language: language),
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
  }

  @override
  Future<AppUser> verifyEmailOtp(String email, String code) async {
    try {
      await _gateway.auth.verifyOTP(
        type: OtpType.email,
        email: email,
        token: code,
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
    return _fetchProfile();
  }

  @override
  Future<AppUser> signInWithPassword(String email, String password) async {
    try {
      await _gateway.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
    return _fetchProfile();
  }

  /// GoTrue answers an email that already has an account exactly as it
  /// answers a new one (with confirmations on), and sends nothing.
  @override
  Future<void> signUpWithPassword(
    String email,
    String password, {
    String? countryCode,
    String? language,
  }) async {
    try {
      await _gateway.auth.signUp(
        email: email.trim(),
        password: password,
        data: signUpMetadata(countryCode: countryCode, language: language),
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
  }

  @override
  Future<AppUser> confirmSignUp(String email, String code) async {
    try {
      await _gateway.auth.verifyOTP(
        type: OtpType.signup,
        email: email.trim(),
        token: code,
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
    return _fetchProfile();
  }

  @override
  Future<void> resendSignUpCode(String email) async {
    try {
      await _gateway.auth.resend(type: OtpType.signup, email: email.trim());
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
  }

  @override
  Future<void> requestPasswordReset(String email) async {
    try {
      await _gateway.auth.resetPasswordForEmail(email.trim());
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
  }

  @override
  Future<AppUser> verifyPasswordReset(String email, String code) async {
    try {
      await _gateway.auth.verifyOTP(
        type: OtpType.recovery,
        email: email.trim(),
        token: code,
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
    return _fetchProfile();
  }

  @override
  Future<void> updatePassword(String newPassword) async {
    try {
      await _gateway.auth.updateUser(UserAttributes(password: newPassword));
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
  }

  /// `signInWithIdToken` against GoTrue (the Google or Apple provider must
  /// be enabled with the app's client IDs, `supabase/deploy/
  /// write-remote-config.sh`). The token carries no sign-up metadata, so a
  /// new account's country is set here, once, through `set_initial_country`.
  @override
  Future<AppUser> signInWithIdToken(
    SocialProvider provider, {
    required String idToken,
    String? accessToken,
    String? rawNonce,
    String? countryCode,
    String? language,
  }) async {
    try {
      await _gateway.auth.signInWithIdToken(
        provider: switch (provider) {
          SocialProvider.google => OAuthProvider.google,
          SocialProvider.apple => OAuthProvider.apple,
        },
        idToken: idToken,
        accessToken: accessToken,
        nonce: rawNonce,
      );
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
    final user = await _fetchProfile();
    if (user.countryCode.isNotEmpty || countryCode == null) return user;
    await _gateway.rpc('set_initial_country', <String, Object?>{
      'p_country_code': countryCode,
      'p_language': language,
    });
    return _fetchProfile();
  }

  @override
  Future<void> signOut() async {
    try {
      await _gateway.auth.signOut();
    } on Object catch (error) {
      throw mapSupabaseError(error);
    }
  }

  /// The caller's own `profiles` row (RLS-scoped) merged with the GoTrue
  /// identity for phone/email, which `profiles` deliberately does not carry.
  Future<AppUser> _fetchProfile() async {
    final authUser = _gateway.auth.currentUser;
    if (authUser == null) throw const AppError(ErrorCodes.unauthenticated);
    final row = await _gateway.selectSingle(
      'profiles',
      profileRowColumns,
      column: 'user_id',
      value: authUser.id,
    );
    if (row == null) throw const AppError(ErrorCodes.unauthenticated);
    return appUserFromProfileRow(
      row,
      phoneE164: authUser.phone,
      email: authUser.email,
    );
  }
}
