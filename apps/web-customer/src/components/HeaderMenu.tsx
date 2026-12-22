'use client';

// The header's links on a phone and in a narrow window, where the row does not fit. The row is
// there from 1024 pixels on.

import { useEffect, useId, useRef, useState } from 'react';
import Link from 'next/link';
import { usePathname } from 'next/navigation';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { ModeSwitchButton } from './ModeSwitch';

const item =
  'flex min-h-12 w-full items-center text-body-large text-ink-primary hover:text-brand-primary disabled:opacity-50 dark:text-ink-dark-primary dark:hover:text-brand-secondary';

export function HeaderMenu({
  locale,
  dict,
  links,
  canSwitchMode,
}: {
  locale: Locale;
  dict: Dictionary;
  links: readonly (readonly [label: string, href: string])[];
  canSwitchMode: boolean;
}) {
  const pathname = usePathname();
  // The page it was opened on, so that it never stays open over another one.
  const [openOn, setOpenOn] = useState<string>();
  const open = openOn === pathname;
  const root = useRef<HTMLDivElement>(null);
  const button = useRef<HTMLButtonElement>(null);
  const id = useId();

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setOpenOn(undefined);
    };
    document.addEventListener('keydown', onKeyDown);
    return () => {
      document.removeEventListener('keydown', onKeyDown);
      // Whatever had the focus went with the menu.
      if (document.activeElement === document.body) button.current?.focus();
    };
  }, [open]);

  return (
    <div
      ref={root}
      className="lg:hidden"
      // Tabbed out of it: the page underneath would have the focus and be covered.
      onBlur={(e) => {
        if (e.relatedTarget && !root.current?.contains(e.relatedTarget)) setOpenOn(undefined);
      }}
    >
      <button
        ref={button}
        type="button"
        data-testid="header-menu-button"
        aria-label={dict.header.menu}
        aria-expanded={open}
        aria-controls={open ? id : undefined}
        onClick={() => setOpenOn(open ? undefined : pathname)}
        className="relative z-10 flex h-12 w-12 items-center justify-center rounded-md text-ink-primary dark:text-ink-dark-primary"
      >
        <svg aria-hidden viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round">
          <path d={open ? 'M6 6l12 12M18 6L6 18' : 'M4 7h16M4 12h16M4 17h16'} />
        </svg>
      </button>
      {open ? (
        <>
          <div className="fixed inset-0" onClick={() => setOpenOn(undefined)} />
          <nav
            id={id}
            aria-label={dict.header.menu}
            data-testid="header-menu"
            className="absolute inset-x-0 top-full border-b border-outline bg-surface-raised shadow-lg dark:border-outline-dark dark:bg-surface-dark-raised"
          >
            <ul className="mx-auto w-full max-w-5xl px-md py-sm sm:px-lg">
              {links.map(([label, href]) => (
                <li key={href}>
                  <Link href={`/${locale}${href}`} onClick={() => setOpenOn(undefined)} className={item}>
                    {label}
                  </Link>
                </li>
              ))}
              {canSwitchMode ? (
                // From 640 pixels on the header has it.
                <li className="sm:hidden">
                  <ModeSwitchButton locale={locale} dict={dict} testId="mode-switch-menu" className={item} />
                </li>
              ) : null}
            </ul>
          </nav>
        </>
      ) : null}
    </div>
  );
}
