'use client';

// The site is open to visitors, but most pages are about somebody's own errands and money. A
// visitor who opens one is asked to sign in, rather than shown the server's refusal, and comes
// back to the same page afterwards.

import Link from 'next/link';
import { usePathname } from 'next/navigation';
import { useEffect, type ReactNode } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { supabaseGateway } from '@/lib/repositories';
import { forgetSignInReturn, isOpenPage, isSignInStep, rememberThisPage } from '@/lib/signInReturn';
import { useIsVisitor, useSession } from './Session';
import { StateBlock } from './StateBlock';

export function SignInGate({
  locale,
  dict,
  children,
}: {
  locale: Locale;
  dict: Dictionary;
  children: ReactNode;
}) {
  const t = dict.signInNeeded;
  const pathname = usePathname();
  const { status } = useSession();
  const visitor = useIsVisitor();

  // Signed in and past signing in's own pages: the page they came for, or another one they chose.
  useEffect(() => {
    if (status === 'signed_in' && !isSignInStep(pathname, locale)) forgetSignInReturn();
  }, [status, pathname, locale]);

  if (isOpenPage(pathname, locale)) return <>{children}</>;
  if (visitor) {
    return (
      <div
        data-testid="sign-in-needed"
        className="mx-auto my-xxl flex w-full max-w-sm flex-col gap-md rounded-lg border border-outline bg-surface-raised p-xl text-center dark:border-outline-dark dark:bg-surface-dark-raised"
      >
        <h1 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
        <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.body}</p>
        <Link
          href={`/${locale}/auth`}
          onClick={() => rememberThisPage(locale)}
          data-testid="sign-in-needed-action"
          className="mt-sm flex min-h-12 items-center justify-center rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
        >
          {t.action}
        </Link>
        <Link
          href={`/${locale}`}
          className="flex min-h-12 items-center justify-center rounded-md px-lg py-sm text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
        >
          {t.home}
        </Link>
      </div>
    );
  }
  // The browser's session is read a moment after the page opens. Until then a real backend's page
  // waits, so nobody sees a refusal first.
  if (status === 'unknown' && supabaseGateway !== null) {
    return (
      <div className="mx-auto w-full max-w-5xl px-lg py-xxxl">
        <StateBlock variant="loading" />
      </div>
    );
  }
  return <>{children}</>;
}
