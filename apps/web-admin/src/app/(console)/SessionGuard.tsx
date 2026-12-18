'use client';

// Enforces the two limits in lib/sessionLimits.ts while the console is open: signs out here after
// 30 minutes without a pointer or a key, and asks for a new authenticator code before the
// backend's 12-hour limit on the last one, signing out if the admin declines or the limit passes
// with the question unanswered.

import { useCallback, useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQueryClient } from '@tanstack/react-query';
import { ReauthModal } from '@/components/ReauthModal';
import { dict } from '@/lib/i18n';
import { sessionRepository } from '@/lib/repositories';
import {
  ACTIVITY_WRITE_INTERVAL_MS,
  CHECK_INTERVAL_MS,
  clearActivity,
  isIdle,
  markActivity,
  readLastActivity,
  secondFactorExpired,
  secondFactorStale,
  setSignOutReason,
  type SignOutReason,
} from '@/lib/sessionLimits';
import { errorText, isSessionError } from './_shared';

const ACTIVITY_EVENTS = ['pointerdown', 'pointermove', 'keydown', 'wheel'] as const;

export function SessionGuard() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const [askCode, setAskCode] = useState(false);
  const [codeError, setCodeError] = useState<string | null>(null);
  const ending = useRef(false);
  const asking = useRef(false);
  /** A code is being verified: the old one may pass 12 hours meanwhile, and must not end the session. */
  const confirming = useRef(false);
  /** This tab's own record, used only when storage holds none (blocked, or cleared elsewhere). */
  const lastActivity = useRef(Date.now());

  const endSession = useCallback(
    async (reason: SignOutReason) => {
      if (ending.current) return;
      ending.current = true;
      setSignOutReason(window.sessionStorage, reason);
      clearActivity(window.localStorage);
      try {
        await sessionRepository.signOut('local');
      } catch {
        // supabase-js drops the session from this browser even when the server call fails.
      } finally {
        queryClient.clear();
        router.replace('/sign-in');
      }
    },
    [queryClient, router],
  );

  // Storage is the record: it outlives a closed tab, so a console reopened after an hour away is
  // signed out rather than counted from the moment it opened.
  const checkIdle = useCallback(() => {
    if (ending.current) return;
    const last = readLastActivity(window.localStorage) ?? lastActivity.current;
    if (isIdle(last, Date.now())) void endSession('idle');
  }, [endSession]);

  const checkSecondFactor = useCallback(async () => {
    if (ending.current || confirming.current) return;
    let at: Date | null;
    try {
      at = await sessionRepository.secondFactorAt();
    } catch {
      // A session that is gone is ConsoleShell's to handle.
      return;
    }
    if (at === null || ending.current || confirming.current) return;
    const now = Date.now();
    // Past the limit the backend refuses every staff call, and a question left open (or a laptop
    // woken after a night asleep) does not keep the console signed in.
    if (secondFactorExpired(at.getTime(), now)) {
      void endSession('secondFactor');
      return;
    }
    if (!asking.current && secondFactorStale(at.getTime(), now)) {
      asking.current = true;
      setCodeError(null);
      setAskCode(true);
    }
  }, [endSession]);

  useEffect(() => {
    const storage = window.localStorage;
    // An admin already signed in when this shipped has no record yet: count from now.
    const recorded = readLastActivity(storage);
    if (recorded === null) markActivity(storage, Date.now());
    else lastActivity.current = recorded;
    let written = 0;
    const onActivity = () => {
      const now = Date.now();
      lastActivity.current = now;
      if (now - written < ACTIVITY_WRITE_INTERVAL_MS) return;
      written = now;
      markActivity(storage, now);
    };
    const check = () => {
      checkIdle();
      void checkSecondFactor();
    };
    const onVisible = () => {
      if (document.visibilityState === 'visible') check();
    };

    check();
    const timer = window.setInterval(check, CHECK_INTERVAL_MS);
    for (const name of ACTIVITY_EVENTS) window.addEventListener(name, onActivity, { passive: true });
    window.addEventListener('focus', check);
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      window.clearInterval(timer);
      for (const name of ACTIVITY_EVENTS) window.removeEventListener(name, onActivity);
      window.removeEventListener('focus', check);
      document.removeEventListener('visibilitychange', onVisible);
    };
  }, [checkIdle, checkSecondFactor]);

  const confirmCode = async (code: string) => {
    confirming.current = true;
    try {
      // A verified code renews the `totp` entry of the session's token.
      await sessionRepository.reauth('session.second_factor', code);
    } catch (error) {
      if (isSessionError(error)) void endSession('secondFactor');
      else setCodeError(errorText(error));
      return;
    } finally {
      confirming.current = false;
    }
    asking.current = false;
    setAskCode(false);
    // Anything refused while the code was old is asked for again.
    void queryClient.invalidateQueries();
  };

  return (
    <ReauthModal
      open={askCode}
      onClose={() => void endSession('secondFactor')}
      onConfirm={(code) => void confirmCode(code)}
      title={dict.auth.secondFactor.title}
      body={dict.auth.secondFactor.body}
      codeLabel={dict.auth.mfaCodeLabel}
      confirmLabel={dict.auth.secondFactor.confirmCta}
      cancelLabel={dict.common.cancel}
      error={codeError ?? undefined}
    />
  );
}
