'use client';

import { useCallback, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { isAppError } from '@/lib/repositories';
import { isSessionError } from '../_shared';
import { useCodePrompt } from '../useCodePrompt';

/** `error` is null when the person closed the code prompt instead of answering it. */
export type StepResult = { ok: true } | { ok: false; error: unknown };

/**
 * Runs a decision, asking for a fresh authenticator code when it needs one and then running the
 * same thing again, so what it sends must keep its idempotency keys. Unlike useSensitiveAction it
 * answers with what became of it, the code prompt included: a suspension and the closing of its
 * report are two calls, and the page has to say which of them went through.
 */
export function useStepUp(purpose: string): {
  run: (fn: () => Promise<void>) => Promise<StepResult>;
  codePrompt: ReactNode;
} {
  const router = useRouter();
  const { askForCode, codePrompt } = useCodePrompt();

  const run = useCallback(
    async (fn: () => Promise<void>): Promise<StepResult> => {
      try {
        await fn();
        return { ok: true };
      } catch (error) {
        if (isAppError(error, 'ERR_REAUTH_REQUIRED')) {
          return (await askForCode(purpose)) ? run(fn) : { ok: false, error: null };
        }
        if (isSessionError(error)) router.replace('/sign-in');
        return { ok: false, error };
      }
    },
    [askForCode, purpose, router],
  );

  return { run, codePrompt };
}
