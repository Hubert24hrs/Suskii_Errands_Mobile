'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { authRepository } from '@/lib/repositories';
import { rememberThisPage } from '@/lib/signInReturn';
import { HeaderMenu } from './HeaderMenu';
import { ModeSwitchButton } from './ModeSwitch';
import type { AuthState } from '@/mocks/types';
import Image from 'next/image';
import { HolidayHat } from './HolidayHat';

export function AppHeader({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const router = useRouter();
  const [auth, setAuth] = useState<AuthState>({ status: 'unknown' });

  useEffect(() => authRepository.authStateChanges(setAuth), []);

  async function signOut() {
    await authRepository.signOut();
    router.push(`/${locale}`);
    router.refresh();
  }

  const links = [
    [dict.requests.listTitle, '/requests'],
    [dict.messages.title, '/messages'],
    [dict.meet.title, '/meet'],
    [dict.wallet.title, '/wallet'],
    [dict.disputes.title, '/disputes'],
    [dict.settings.title, '/settings'],
  ] as const;

  return (
    <header className="relative z-40 border-b border-outline bg-surface-raised dark:border-outline-dark dark:bg-surface-dark-raised">
      {/* Wider than the pages from 1280 pixels on, where the person's name joins the row. */}
      <div className="mx-auto flex h-16 w-full max-w-5xl items-center justify-between gap-sm px-md sm:px-lg xl:max-w-6xl">
        <Link
          href={`/${locale}`}
          className="flex shrink-0 items-center gap-sm text-title-large text-ink-primary dark:text-ink-dark-primary"
          aria-label={dict.header.appName}
        >
          <span className="relative inline-flex">
            <Image src="/brand/suskii_logo.webp" alt="" width={32} height={32} priority />
            <HolidayHat logoWidth={32} logoHeight={32} />
          </span>
          {/* The logo stands alone on a phone, and beside the links until there is room for both. */}
          <span className="hidden sm:inline lg:hidden xl:inline">{dict.header.appName}</span>
        </Link>
        <nav className="hidden items-center gap-lg lg:flex">
          {links.map(([label, href]) => (
            <Link
              key={href}
              href={`/${locale}${href}`}
              className="whitespace-nowrap text-label-large text-ink-secondary transition-colors duration-normal ease-standard hover:text-brand-primary dark:text-ink-dark-secondary dark:hover:text-brand-secondary"
            >
              {label}
            </Link>
          ))}
        </nav>
        <div className="flex min-w-0 items-center gap-sm sm:gap-md">
          {auth.status === 'signed_in' && auth.user ? (
            <>
              <ModeSwitchButton
                locale={locale}
                dict={dict}
                className="hidden whitespace-nowrap rounded-md px-sm py-sm text-label-large text-brand-primary hover:underline disabled:opacity-50 sm:inline dark:text-brand-secondary"
              />
              {/* The one thing in the row that gives way. */}
              <span className="hidden min-w-0 truncate text-body-small text-ink-secondary xl:inline dark:text-ink-dark-secondary">
                {auth.user.displayName || auth.user.phoneE164 || auth.user.email}
              </span>
              <button
                type="button"
                onClick={() => void signOut()}
                className="whitespace-nowrap rounded-md border border-outline px-md py-sm text-label-large sm:px-lg text-ink-secondary transition-colors duration-normal ease-standard hover:text-ink-primary dark:border-outline-dark dark:text-ink-dark-secondary dark:hover:text-ink-dark-primary"
              >
                {dict.auth.signOut}
              </button>
            </>
          ) : auth.status === 'unknown' ? null : (
            <Link
              href={`/${locale}/auth`}
              onClick={() => rememberThisPage(locale)}
              className="whitespace-nowrap rounded-md bg-brand-primary px-md py-sm text-label-large sm:px-lg text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
            >
              {dict.header.signIn}
            </Link>
          )}
          <HeaderMenu
            locale={locale}
            dict={dict}
            links={[...links, [dict.support.title, '/support']]}
            canSwitchMode={auth.status === 'signed_in'}
          />
        </div>
      </div>
    </header>
  );
}
