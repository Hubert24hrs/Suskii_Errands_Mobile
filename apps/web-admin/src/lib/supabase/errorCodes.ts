// What Supabase's own codes mean here. Backend functions send `ERR_*` codes themselves; these
// come from PostgREST and Supabase Auth, and follow contracts/v1/error-codes/auth-mapping.json.
// Pure and import-free, so `node --test` can load it.

/** Undefined for a code this console has no words for. */
export function consoleCode(code: string): `ERR_${string}` | undefined {
  switch (code) {
    case '42501':
    case '403':
    case 'user_banned':
      return 'ERR_PERMISSION_DENIED';
    // A wrong email and a wrong password look the same on purpose.
    case 'invalid_credentials':
      return 'ERR_INVALID_CREDENTIALS';
    case 'PGRST301':
    case 'PGRST302':
    case 'PGRST303':
    case '401':
    case 'session_not_found':
    case 'session_expired':
    case 'refresh_token_not_found':
    // The token is good but its account is gone.
    case 'user_not_found':
      return 'ERR_UNAUTHENTICATED';
    case 'mfa_verification_failed':
    case 'mfa_challenge_expired':
      return 'ERR_MFA_INVALID';
    case 'over_request_rate_limit':
    case 'too_many_enrolled_mfa_factors':
      return 'ERR_INVALID_STATE';
    // Cloudflare Turnstile, when the project has captcha protection on.
    case 'captcha_failed':
      return 'ERR_CAPTCHA_FAILED';
    default:
      return undefined;
  }
}
