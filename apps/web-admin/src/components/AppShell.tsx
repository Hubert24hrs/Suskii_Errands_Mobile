'use client';

import Link from 'next/link';
import { usePathname } from 'next/navigation';
import type { ReactNode } from 'react';
import Image from 'next/image';

export type NavItem = {
  href: string;
  label: string;
  group: string;
  /** How many wait on the page, when that is known and there are any. */
  waiting?: number;
};

export function AppShell({
  appName,
  navItems,
  waitingLabel,
  adminName,
  adminRoleLabel,
  superAdmin = false,
  signOutLabel,
  onSignOut,
  children,
}: {
  appName: string;
  navItems: NavItem[];
  /** What a count beside a page says to a screen reader, e.g. "{n} waiting". */
  waitingLabel: string;
  adminName: string;
  /** The role and its countries, e.g. "Country admin · Nigeria, Rwanda". */
  adminRoleLabel: string;
  /** Draws the badge in the brand colour: the owner's account, unscoped. */
  superAdmin?: boolean;
  signOutLabel: string;
  onSignOut: () => void;
  children: ReactNode;
}) {
  const pathname = usePathname();

  const groups: { group: string; items: NavItem[] }[] = [];
  for (const item of navItems) {
    const existing = groups.find((g) => g.group === item.group);
    if (existing) {
      existing.items.push(item);
    } else {
      groups.push({ group: item.group, items: [item] });
    }
  }

  const badgeClasses = `inline-flex items-center rounded-pill px-sm py-xs text-label-small ${
    superAdmin
      ? 'bg-brand-primary text-brand-on-primary'
      : 'border border-outline text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary'
  }`;

  const isActive = (href: string) =>
    href === '/' ? pathname === '/' : pathname.startsWith(href);

  return (
    <div className="flex min-h-screen">
      <aside className="flex w-60 shrink-0 flex-col border-r border-outline bg-surface-raised dark:border-outline-dark dark:bg-surface-dark-raised">
        <div className="flex h-16 items-center gap-sm border-b border-outline px-lg dark:border-outline-dark">
          <Image src="/brand/suskii_logo.webp" alt="" width={32} height={32} priority />
          <span className="text-title-large text-ink-primary dark:text-ink-dark-primary">
            {appName}
          </span>
        </div>
        <nav className="flex-1 overflow-y-auto px-md py-lg">
          {groups.map(({ group, items }) => (
            <div key={group} className="mb-lg">
              <p className="px-sm pb-xs text-label-small uppercase text-ink-secondary dark:text-ink-dark-secondary">
                {group}
              </p>
              <ul className="flex flex-col gap-xs">
                {items.map((item) => {
                  const active = isActive(item.href);
                  const count = item.waiting?.toLocaleString('en-GB');
                  return (
                    <li key={item.href} className="relative">
                      <Link
                        href={item.href}
                        aria-current={active ? 'page' : undefined}
                        className={`block rounded-md px-sm py-sm text-body-medium transition-colors duration-normal ease-standard ${
                          active
                            ? 'bg-brand-primary font-semibold text-brand-on-primary'
                            : 'text-ink-primary hover:bg-surface-muted dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
                        }`}
                      >
                        {item.label}
                      </Link>
                      {/* Beside the link, not in it: the link keeps the page's name. */}
                      {count ? (
                        <span className="pointer-events-none absolute inset-y-0 right-sm flex items-center">
                          <span className="rounded-pill border border-outline bg-surface-raised px-sm text-label-small text-ink-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary">
                            <span aria-hidden="true">{count}</span>
                            <span className="sr-only">{waitingLabel.replace('{n}', count)}</span>
                          </span>
                        </span>
                      ) : null}
                    </li>
                  );
                })}
              </ul>
            </div>
          ))}
        </nav>
        <div className="border-t border-outline px-lg py-md dark:border-outline-dark">
          <p className="truncate text-body-small text-ink-primary dark:text-ink-dark-primary">
            {adminName}
          </p>
          <span className={`mt-xs ${badgeClasses}`}>{adminRoleLabel}</span>
        </div>
      </aside>
      <div className="flex min-w-0 flex-1 flex-col">
        <header className="flex h-16 items-center justify-between border-b border-outline bg-surface-raised px-lg dark:border-outline-dark dark:bg-surface-dark-raised">
          <div className="flex items-center gap-sm">
            <span className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
              {adminName}
            </span>
            <span className={badgeClasses}>{adminRoleLabel}</span>
          </div>
          <button
            type="button"
            onClick={onSignOut}
            className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
          >
            {signOutLabel}
          </button>
        </header>
        <main className="min-w-0 flex-1 px-lg py-xxl">{children}</main>
      </div>
    </div>
  );
}
