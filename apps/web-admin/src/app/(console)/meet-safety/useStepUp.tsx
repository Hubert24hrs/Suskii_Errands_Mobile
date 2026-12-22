'use client';

import { useCallback, useRef, useState, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { dict } from '@/lib/i18n';
import { isAppError, sessionRepository } from '@/lib/repositories';
import { ReauthModal } from '@/components/ReauthModal';
import { errorText, isSessionError } from '../_shared';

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
  const [open, setOpen] = useState(false);
  const [codeError, setCodeError] = useState<string | null>(null);
  const waiting = useRef<{ fn: () => Promise<void>; done: (r: StepResult) => void } | null>(null);

  const run = useCallback(
    async (fn: () => Promise<void>): Promise<StepResult> => {
      try {
        await fn();
        return { ok: true };
      } catch (error) {
        if (isAppError(error, 'ERR_REAUTH_REQUIRED')) {
          setCodeError(null);
          setOpen(true);
          return new Promise<StepResult>((done) => {
            waiting.current = { fn, done };
          });
        }
        if (isSessionError(error)) router.replace('/sign-in');
        return { ok: false, error };
      }
    },
    [router],
  );

  const cancel = useCallback(() => {
    setOpen(false);
    waiting.current?.done({ ok: false, error: null });
    waiting.current = null;
  }, []);

  const confirm = async (code: string) => {
    const pending = waiting.current;
    if (!pending) return;
    try {
      await sessionRepository.reauth(purpose, code);
    } catch (error) {
      if (isSessionError(error)) router.replace('/sign-in');
      else setCodeError(errorText(error));
      return;
    }
    setOpen(false);
    waiting.current = null;
    pending.done(await run(pending.fn));
  };

  return {
    run,
    codePrompt: (
      <ReauthModal
        open={open}
        onClose={cancel}
        onConfirm={(code) => void confirm(code)}
        title={dict.auth.reauth.title}
        body={dict.auth.reauth.body}
        codeLabel={dict.auth.mfaCodeLabel}
        confirmLabel={dict.auth.reauth.confirmCta}
        cancelLabel={dict.common.cancel}
        error={codeError ?? undefined}
      />
    ),
  };
}
