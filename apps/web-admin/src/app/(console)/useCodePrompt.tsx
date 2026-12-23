'use client';

import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { dict } from '@/lib/i18n';
import { sessionRepository } from '@/lib/repositories';
import { ReauthModal } from '@/components/ReauthModal';
import { errorText, isSessionError } from './_shared';

/**
 * The fresh authenticator code in front of a sensitive action (ERR_REAUTH_REQUIRED). `askForCode`
 * answers true once the server took a code, and false when the person closed the window instead,
 * also while their code was being checked: what somebody cancelled never goes through after all.
 */
export function useCodePrompt(): {
  askForCode: (purpose: string) => Promise<boolean>;
  codePrompt: ReactNode;
} {
  const router = useRouter();
  const [open, setOpen] = useState(false);
  const [error, setError] = useState<string>();
  const waiting = useRef<{ purpose: string; answer: (accepted: boolean) => void } | null>(null);

  const settle = useCallback((accepted: boolean) => {
    setOpen(false);
    waiting.current?.answer(accepted);
    waiting.current = null;
  }, []);

  // Leaving the page is a no as well.
  useEffect(() => () => settle(false), [settle]);

  const askForCode = useCallback(
    (purpose: string) => {
      settle(false);
      setError(undefined);
      setOpen(true);
      return new Promise<boolean>((answer) => {
        waiting.current = { purpose, answer };
      });
    },
    [settle],
  );

  const confirm = async (code: string) => {
    const asked = waiting.current;
    if (!asked) return;
    try {
      // The real backend verifies the authenticator code (a fresh TOTP challenge); the mock
      // accepts any code and records the purpose.
      await sessionRepository.reauth(asked.purpose, code);
    } catch (e) {
      if (isSessionError(e)) router.replace('/sign-in');
      else if (waiting.current === asked) setError(errorText(e));
      return;
    }
    // Not when it was cancelled meanwhile, or answered by an earlier press of Enter.
    if (waiting.current === asked) settle(true);
  };

  return {
    askForCode,
    codePrompt: (
      <ReauthModal
        open={open}
        onClose={() => settle(false)}
        onConfirm={(code) => void confirm(code)}
        title={dict.auth.reauth.title}
        body={dict.auth.reauth.body}
        codeLabel={dict.auth.mfaCodeLabel}
        confirmLabel={dict.auth.reauth.confirmCta}
        cancelLabel={dict.common.cancel}
        error={error}
      />
    ),
  };
}
