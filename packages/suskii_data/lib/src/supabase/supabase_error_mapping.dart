import 'dart:async';
import 'dart:io';

import 'package:supabase/supabase.dart';
import 'package:suskii_core/suskii_core.dart';

/// Maps Supabase transport/auth failures to [AppError] with the stable wire
/// codes the UI localizes — raw exception text never reaches a screen. A
/// request that got no answer in time is a transport failure like any other.
///
/// Backend functions raise `ERR_*` codes with `raise exception`, which
/// PostgREST surfaces as the exception *message* (the Postgres code, e.g.
/// P0001, is in [PostgrestException.code]). The wire code is therefore
/// recovered from the message text. [AppError.details] carries PostgREST's
/// `details`, which some codes use for a machine-readable payload (e.g.
/// ERR_CONTENT_NOT_ALLOWED's rule key, ERR_PROOF_REQUIRED's missing list). On
/// ERR_UNKNOWN from PostgREST it is the code the failure came with, such as
/// the database's own (SQLSTATE).
AppError mapSupabaseError(Object error) {
  if (error is AppError) return error;
  if (error is PostgrestException) return _mapPostgrest(error);
  if (error is AuthException) return _mapAuth(error);
  if (error is FunctionException) return _mapFunction(error);
  if (error is SocketException ||
      error is HttpException ||
      error is TimeoutException) {
    return const AppError(ErrorCodes.network);
  }
  return const AppError(ErrorCodes.unknown);
}

final RegExp _wireCode = RegExp(r'ERR_[A-Z0-9_]+');

AppError _mapPostgrest(PostgrestException e) {
  final wire = _wireCode.stringMatch(e.message);
  if (wire != null) {
    return AppError(wire, details: e.details?.toString());
  }
  return switch (e.code) {
    // Insufficient privilege (RLS/grant denial) — no wire code was raised.
    '42501' => const AppError(ErrorCodes.permissionDenied),
    // JWT expired/invalid.
    'PGRST301' ||
    'PGRST302' ||
    'PGRST303' => const AppError(ErrorCodes.unauthenticated),
    // The server did not answer in time: a statement timeout, or a gateway
    // in front of PostgREST answering for it (postgrest-dart puts the HTTP
    // status in `code` when the body is not JSON). Same as no answer at all.
    '57014' || '502' || '503' || '504' => const AppError(ErrorCodes.network),
    _ => AppError(ErrorCodes.unknown, details: e.code),
  };
}

/// An Edge Function answers `{error: {code}}` (contracts/v1
/// edge-functions.openapi.yaml) or, as `payments-client` does, `{error:
/// code}`; the code is what the UI localizes.
AppError _mapFunction(FunctionException e) {
  final details = e.details;
  final error = details is Map ? details['error'] : null;
  final code = error is Map ? error['code'] : error;
  if (code is String && _wireCode.hasMatch(code)) return AppError(code);
  if (e.status == 401) return const AppError(ErrorCodes.unauthenticated);
  return const AppError(ErrorCodes.unknown);
}

/// What Supabase Auth says when the mail service refuses an email, for a new
/// account, a password reset and a code alike ("Error sending confirmation
/// email"). It comes as a plain 500 with no code of its own, which the
/// library hands over as a lost connection.
final RegExp _emailRefused = RegExp(r'Error sending [a-z ]*email');

AppError _mapAuth(AuthException e) {
  if (_emailRefused.hasMatch(e.message)) {
    return const AppError(ErrorCodes.emailNotSent);
  }
  if (e is AuthRetryableFetchException)
    return const AppError(ErrorCodes.network);
  final wire = _wireCode.stringMatch(e.message);
  if (wire != null) return AppError(wire);
  return switch (e.code) {
    'otp_expired' || 'otp_disabled' => const AppError(ErrorCodes.otpInvalid),
    'invalid_credentials' => const AppError(ErrorCodes.invalidCredentials),
    'email_not_confirmed' => const AppError(ErrorCodes.emailNotConfirmed),
    'weak_password' => const AppError(ErrorCodes.weakPassword),
    'same_password' => const AppError(ErrorCodes.samePassword),
    'insufficient_aal' => const AppError(ErrorCodes.secondFactorRequired),
    'over_sms_send_rate_limit' ||
    'over_email_send_rate_limit' ||
    'over_request_rate_limit' ||
    'request_timeout' => const AppError(ErrorCodes.otpRateLimited),
    'user_not_found' ||
    'session_not_found' ||
    'session_expired' => const AppError(ErrorCodes.unauthenticated),
    _ => const AppError(ErrorCodes.unknown),
  };
}
