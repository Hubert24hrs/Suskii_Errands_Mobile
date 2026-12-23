'use client';

// Sign in (2026-12-01): email and password, or Google, via
// authRepository: Supabase GoTrue when the gateway is configured, the mock
// persona otherwise (the demo hint shows only then). There is no sign in with
// a phone number. Google leaves the page and comes back here signed in. A new
// account takes the country the browser is in, which the form shows and lets
// people change; where the browser names none that is open, they are asked
// before the account is made (OD-90). Every message about an
// email is worded so it never says whether the email has an account. Every step
// says what continuing accepts (OD-80). Mirrors
// apps/mobile/lib/features/auth/auth_page.dart.

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { countryName, pickCountry, signUpCountry, visitorCountry } from '@/lib/deviceCountry';
import { addressPromptSeen } from '@/lib/addressLookup';
import { PUBLIC_SITE_ORIGIN } from '@/lib/referralLink';
import { authRepository, bootstrapRepository, supabaseGateway } from '@/lib/repositories';
import { signInReturn } from '@/lib/signInReturn';
import { useTurnstile } from '@/lib/turnstile';
import { isAppError, ErrorCodes } from '@/mocks/errors';
import type { AuthState, SocialProvider } from '@/mocks/types';
import { errorText } from '../requests/_shared';
import { CountryQuestion } from './CountryQuestion';

const inputClasses =
  'w-full rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary placeholder:text-ink-secondary disabled:opacity-50 dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary dark:placeholder:text-ink-dark-secondary';

const primaryButton =
  'w-full rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';

const secondaryButton =
  'flex w-full items-center justify-center gap-sm rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';

const linkButton = 'text-label-large text-brand-primary hover:underline disabled:opacity-50 dark:text-brand-secondary';

// The pages the app's TERMS_URL and PRIVACY_POLICY_URL name (apps/mobile/config/env/prod.json).
const TERMS_URL = `${PUBLIC_SITE_ORIGIN}/en/legal/terms`;
const PRIVACY_POLICY_URL = `${PUBLIC_SITE_ORIGIN}/en/legal/privacy`;

type Step = 'signIn' | 'create' | 'confirm' | 'resetRequest' | 'resetVerify';

const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

/** The rule the server enforces (supabase/config.toml), checked here only to say so sooner. */
export function isStrongPassword(value: string): boolean {
  return value.length >= 8 && /[A-Za-z]/.test(value) && /[0-9]/.test(value);
}

/**
 * What continuing accepts. On every step, because the first one creates accounts too: Google's
 * first sign in does. New tabs, so reading either page does not lose a half-filled form.
 */
function LegalNotice({ t }: { t: Dictionary['auth'] }) {
  const link = (href: string, label: string) => (
    <a
      href={href}
      target="_blank"
      rel="noreferrer"
      className="font-semibold text-brand-primary underline dark:text-brand-secondary"
    >
      {label}
    </a>
  );
  return (
    <p
      data-testid="auth-legal"
      className="mt-lg text-center text-body-small text-ink-secondary dark:text-ink-dark-secondary"
    >
      {t.legalPrefix} {link(TERMS_URL, t.legalTerms)} {t.legalAnd} {link(PRIVACY_POLICY_URL, t.legalPrivacy)}.
    </p>
  );
}

export function AuthClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.auth;
  const router = useRouter();
  const [auth, setAuth] = useState<AuthState>({ status: 'unknown' });
  const [step, setStep] = useState<Step>('signIn');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [passwordAgain, setPasswordAgain] = useState('');
  const [code, setCode] = useState('');
  const [showPassword, setShowPassword] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  // A reset code signs the person in before the new password is saved. While
  // this is set the form stays up (not the signed in panel), so a failure to
  // save shows here; `resetVerified` means the code is spent and Save only
  // retries the password.
  const [recovering, setRecovering] = useState(false);
  const resetVerified = useRef(false);
  // Off unless a Turnstile site key was built in; then each checked call takes its own token.
  const captcha = useTurnstile();
  const queryClient = useQueryClient();
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
    retry: false,
  });
  // Where this person is, as the browser or their own answer says.
  const [here, setHere] = useState(visitorCountry);
  /** The country a new account starts in; undefined when that is for them to say. */
  const country = bootstrap.data && signUpCountry(here, bootstrap.data);
  // The question is open: somebody pressed Change, or Google before their country is known.
  const [asking, setAsking] = useState<'change' | 'google' | null>(null);
  // The answer to it is where the keyboard and the screen reader go on from.
  const answered = useRef(false);

  useEffect(() => authRepository.authStateChanges(setAuth), []);

  function choose(code: string) {
    pickCountry(code);
    setHere(code);
    setAsking(null);
    answered.current = true;
    // The site's pages follow: prices and services are the country's.
    void queryClient.invalidateQueries({ queryKey: ['bootstrap'] });
  }

  /** `country` for somebody quicker than the start-up answer. */
  async function countryNow(): Promise<string | undefined> {
    const start = bootstrap.data ?? (await bootstrap.refetch({ throwOnError: true })).data;
    return start && signUpCountry(here, start);
  }

  function go(next: Step) {
    setStep(next);
    setAsking(null);
    setError(null);
    setNotice(null);
    setCode('');
    if (next === 'signIn' || next === 'create') setPasswordAgain('');
    if (next === 'resetVerify') setPassword('');
  }

  /** Signed in: the address step once per browser, then the page they came from, or home. */
  function onSignedIn() {
    router.push(addressPromptSeen() ? (signInReturn(locale) ?? `/${locale}`) : `/${locale}/address`);
    router.refresh();
  }

  async function run(action: () => Promise<void>) {
    setBusy(true);
    setError(null);
    try {
      await action();
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  }

  function validEmail(): string | null {
    const value = email.trim();
    if (EMAIL.test(value)) return value;
    setError(t.emailInvalid);
    return null;
  }

  async function signIn() {
    const value = validEmail();
    if (!value) return;
    await run(async () => {
      try {
        await authRepository.signInWithPassword(value, password, await captcha.token());
        onSignedIn();
      } catch (e) {
        // The password was right and the email is not confirmed: ask for the
        // code and send it again, in that order. A new one is refused within a
        // minute of the last, and the last one still works.
        if (!isAppError(e, ErrorCodes.emailNotConfirmed)) throw e;
        go('confirm');
        await authRepository.resendSignUpCode(value, await captcha.token());
      }
    });
  }

  async function create() {
    const value = validEmail();
    if (!value) return;
    if (!isStrongPassword(password)) return setError(dict.errors.ERR_WEAK_PASSWORD);
    if (password !== passwordAgain) return setError(t.passwordMismatch);
    await run(async () => {
      const countryCode = await countryNow();
      // Not known: the question has taken the form's place.
      if (countryCode === undefined) return;
      await authRepository.signUpWithPassword(
        value,
        password,
        { countryCode, language: locale },
        await captcha.token(),
      );
      go('confirm');
    });
  }

  async function confirm() {
    await run(async () => {
      await authRepository.confirmSignUp(email.trim(), code.trim());
      onSignedIn();
    });
  }

  async function sendReset() {
    const value = validEmail();
    if (!value) return;
    await run(async () => {
      await authRepository.requestPasswordReset(value, await captcha.token());
      go('resetVerify');
    });
  }

  async function savePassword() {
    if (!isStrongPassword(password)) return setError(dict.errors.ERR_WEAK_PASSWORD);
    await run(async () => {
      if (!resetVerified.current) {
        setRecovering(true);
        try {
          await authRepository.verifyPasswordReset(email.trim(), code.trim());
        } catch (e) {
          setRecovering(false);
          throw e;
        }
        resetVerified.current = true;
      }
      await authRepository.updatePassword(password);
      resetVerified.current = false;
      setRecovering(false);
      setNotice(t.passwordSaved);
      onSignedIn();
    });
  }

  /** Once a reset code has signed in, back means carrying on without the new password. */
  function back() {
    if (resetVerified.current) {
      resetVerified.current = false;
      setRecovering(false);
      return;
    }
    go('signIn');
  }

  async function resend() {
    await run(async () => {
      if (step === 'confirm') await authRepository.resendSignUpCode(email.trim(), await captcha.token());
      else await authRepository.requestPasswordReset(email.trim(), await captcha.token());
    });
  }

  async function social(provider: SocialProvider, picked?: string) {
    setBusy(true);
    setError(null);
    try {
      const countryCode = picked ?? (await countryNow());
      if (countryCode === undefined) {
        setAsking('google');
        setBusy(false);
        return;
      }
      await authRepository.signInWithProvider(provider, {
        countryCode,
        redirectTo: `${window.location.origin}/${locale}/auth`,
      });
      // With Supabase the browser is on its way to the provider; the mock
      // signs in on the spot.
      if (!supabaseGateway) onSignedIn();
    } catch (e) {
      setError(errorText(dict, e));
      setBusy(false);
    }
  }

  if (auth.status === 'signed_in' && auth.user && !recovering) {
    return (
      <div className="mx-auto mt-xxl w-full max-w-sm rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
        <h1 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
        <p className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {t.signedInAs}{' '}
          <span className="font-semibold text-ink-primary dark:text-ink-dark-primary">
            {auth.user.displayName || auth.user.email || auth.user.phoneE164}
          </span>
        </p>
        {notice ? (
          <p role="status" className="mt-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {notice}
          </p>
        ) : null}
        <button type="button" className={`mt-lg ${primaryButton}`} onClick={onSignedIn}>
          {t.continue}
        </button>
      </div>
    );
  }

  const heading: Record<Step, [string, string]> = {
    signIn: [t.title, t.subtitle],
    create: [t.createTitle, t.createSubtitle],
    confirm: [t.confirmTitle, t.confirmSent.replace('{email}', email.trim())],
    resetRequest: [t.resetTitle, t.resetSubtitle],
    resetVerify: [t.resetTitle, t.resetSent.replace('{email}', email.trim())],
  };
  const [title, subtitle] = heading[step];

  const emailField = (
    <label className="flex flex-col gap-xs">
      <span className="text-label-large text-ink-primary dark:text-ink-dark-primary">{t.emailLabel}</span>
      <input
        className={inputClasses}
        type="email"
        data-testid="auth-email"
        value={email}
        onChange={(e) => setEmail(e.target.value)}
        placeholder={t.emailHint}
        autoComplete="email"
        required
        disabled={busy}
      />
    </label>
  );

  const passwordField = (testId: string, label: string, value: string, set: (v: string) => void, isNew: boolean) => (
    <label className="flex flex-col gap-xs">
      <span className="text-label-large text-ink-primary dark:text-ink-dark-primary">{label}</span>
      <input
        className={inputClasses}
        type={showPassword ? 'text' : 'password'}
        data-testid={testId}
        value={value}
        onChange={(e) => set(e.target.value)}
        autoComplete={isNew ? 'new-password' : 'current-password'}
        required
        disabled={busy}
      />
    </label>
  );

  const codeField = (
    <label className="flex flex-col gap-xs">
      <span className="text-label-large text-ink-primary dark:text-ink-dark-primary">{t.codeLabel}</span>
      <input
        className={`${inputClasses} tracking-widest`}
        type="text"
        inputMode="numeric"
        data-testid="auth-code"
        maxLength={6}
        value={code}
        onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))}
        autoComplete="one-time-code"
        required
        disabled={busy}
      />
    </label>
  );

  const showToggle = (
    <button type="button" className={`self-end ${linkButton}`} onClick={() => setShowPassword((v) => !v)}>
      {showPassword ? t.hidePassword : t.showPassword}
    </button>
  );

  const submit: Record<Step, [() => Promise<void>, string, string]> = {
    signIn: [signIn, t.signIn, t.signingIn],
    create: [create, t.createAccount, t.signingIn],
    confirm: [confirm, t.verify, t.verifying],
    resetRequest: [sendReset, t.resetSend, t.verifying],
    resetVerify: [savePassword, t.savePassword, t.verifying],
  };
  const [onSubmit, label, busyLabel] = submit[step];

  const start = bootstrap.data;
  // No account is made before its country is known, so on that form the question comes first.
  const askFirst = step === 'create' && start !== undefined && (country === undefined || asking === 'change');

  return (
    <div className="mx-auto mt-xxl w-full max-w-sm rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
      <h1 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{title}</h1>
      <p data-testid="auth-subtitle" className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {subtitle}
      </p>

      {start && (askFirst || asking === 'google') ? (
        <CountryQuestion
          locale={locale}
          t={t.country}
          openCountries={start.openCountries}
          closedCountry={country === undefined ? start.closedCountry : undefined}
          forGoogle={asking === 'google'}
          onPick={(code) => {
            const goOn = asking === 'google';
            choose(code);
            if (goOn) void social('google', code);
          }}
        />
      ) : null}

      <form
        className="mt-lg flex flex-col gap-md"
        onSubmit={(e) => {
          e.preventDefault();
          if (!busy) void onSubmit();
        }}
      >
        {step === 'signIn' ? (
          <>
            {emailField}
            {passwordField('auth-password', t.passwordLabel, password, setPassword, false)}
            <div className="flex items-center justify-between">
              {showToggle}
              <button type="button" data-testid="auth-forgot" className={linkButton} onClick={() => go('resetRequest')}>
                {t.forgotPassword}
              </button>
            </div>
          </>
        ) : null}
        {step === 'create' && !askFirst ? (
          <>
            {start && country ? (
              <div className="flex flex-wrap items-center justify-between gap-sm">
                <p
                  data-testid="auth-country"
                  tabIndex={-1}
                  ref={(line) => {
                    if (answered.current) line?.focus();
                    answered.current = false;
                  }}
                  className="text-body-large text-ink-primary outline-none dark:text-ink-dark-primary"
                >
                  {t.country.line.replace('{country}', countryName(country, locale))}
                </p>
                {start.openCountries.length > 1 ? (
                  <button
                    type="button"
                    data-testid="auth-country-change"
                    className={linkButton}
                    onClick={() => setAsking('change')}
                    disabled={busy}
                  >
                    {t.country.change}
                  </button>
                ) : null}
              </div>
            ) : null}
            {emailField}
            {passwordField('auth-password', t.passwordLabel, password, setPassword, true)}
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{t.passwordRule}</p>
            {passwordField('auth-password-again', t.passwordAgainLabel, passwordAgain, setPasswordAgain, true)}
            {showToggle}
          </>
        ) : null}
        {step === 'confirm' ? codeField : null}
        {step === 'resetRequest' ? emailField : null}
        {step === 'resetVerify' ? (
          <>
            {codeField}
            {passwordField('auth-new-password', t.newPasswordLabel, password, setPassword, true)}
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{t.passwordRule}</p>
            {showToggle}
          </>
        ) : null}

        {captcha.enabled ? <div ref={captcha.ref} data-testid="auth-captcha" /> : null}

        {error ? (
          <p role="alert" data-testid="auth-error" className="text-body-medium text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}

        {askFirst ? null : (
          <button
            type="submit"
            data-testid="auth-submit"
            className={primaryButton}
            disabled={busy || ((step === 'confirm' || step === 'resetVerify') && code.length !== 6)}
          >
            {busy ? busyLabel : label}
          </button>
        )}

        {step === 'confirm' || step === 'resetVerify' ? (
          <button type="button" className={linkButton} onClick={() => void resend()} disabled={busy}>
            {t.resend}
          </button>
        ) : null}
        {step === 'signIn' ? (
          <button type="button" data-testid="auth-to-create" className={linkButton} onClick={() => go('create')}>
            {t.noAccount}
          </button>
        ) : step === 'create' ? (
          <button type="button" className={linkButton} onClick={() => go('signIn')}>
            {t.haveAccount}
          </button>
        ) : (
          <button type="button" data-testid="auth-back" className={linkButton} onClick={back}>
            {t.backToSignIn}
          </button>
        )}
      </form>

      {step === 'signIn' ? (
        <div className="mt-lg flex flex-col gap-sm">
          <div className="flex items-center gap-md text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            <span className="h-px flex-1 bg-outline dark:bg-outline-dark" />
            {t.orContinueWith}
            <span className="h-px flex-1 bg-outline dark:bg-outline-dark" />
          </div>
          <button
            type="button"
            className={secondaryButton}
            onClick={() => void social('google')}
            disabled={busy}
            data-testid="auth-google"
          >
            <span aria-hidden className="font-display font-bold">G</span>
            {t.continueWithGoogle}
          </button>
        </div>
      ) : null}

      {!supabaseGateway ? (
        <p className="mt-lg text-body-small text-ink-secondary dark:text-ink-dark-secondary">{t.demoHint}</p>
      ) : null}

      <LegalNotice t={t} />
    </div>
  );
}
