'use client';

// Sensitive-action runner for the console: wraps a mutating call so that ERR_REAUTH_REQUIRED asks
// for a fresh authenticator code, then retries the SAME mutation with the SAME idempotency key.
// ERR_SESSION_EXPIRED / ERR_UNAUTHENTICATED redirect to /sign-in. All other errors are returned
// to the caller.

import { type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { isAppError } from '@/lib/repositories';
import { isSessionError } from '../_shared';
import { useCodePrompt } from '../useCodePrompt';

/** `error` is null when the person closed the code window instead of answering it. */
export type SensitiveResult = { ok: true } | { ok: false; error: unknown };

export function useSensitiveAction(): {
  runSensitive: (purpose: string, fn: () => Promise<unknown>) => Promise<SensitiveResult>;
  reauthModal: ReactNode;
} {
  const router = useRouter();
  const { askForCode, codePrompt } = useCodePrompt();

  const runSensitive = async (
    purpose: string,
    fn: () => Promise<unknown>,
  ): Promise<SensitiveResult> => {
    try {
      await fn();
      return { ok: true };
    } catch (error) {
      if (isAppError(error, 'ERR_REAUTH_REQUIRED')) {
        return (await askForCode(purpose)) ? runSensitive(purpose, fn) : { ok: false, error: null };
      }
      if (isSessionError(error)) router.replace('/sign-in');
      return { ok: false, error };
    }
  };

  return { runSensitive, reauthModal: codePrompt };
}
