'use client';

import { useEffect, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { PERMISSIONS, sessionRepository } from '@/lib/repositories';
import { isSuperAdmin, scopeBadge, visibleNav } from '@/lib/access';
import { AppShell, type NavItem } from '@/components/AppShell';
import { StateBlock } from '@/components/StateBlock';
import { clearActivity } from '@/lib/sessionLimits';
import { menuCounts, waitingCards } from '@/lib/waitingCounts';
import {
  adminRoles,
  can,
  countryName,
  errorText,
  isSessionError,
  roleLabel,
  useAdminSession,
  useOverview,
} from './_shared';
import { SessionGuard } from './SessionGuard';

/** How often the menu's count is read again. The dashboard, while it is open, does so more often. */
const MENU_REFRESH_MS = 5 * 60_000;

export function ConsoleShell({ children }: { children: ReactNode }) {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const session = sessionQuery.data;
  const roles = adminRoles(session) ?? [];
  // A Meet moderator has no overview, and starts on the list itself.
  const overview = useOverview(
    can(roles, 'metrics.read') && can(roles, 'meetVerification.review'),
    MENU_REFRESH_MS,
  );

  useEffect(() => {
    // No session (or an expired one destroyed server-side) → sign in again.
    if (session === null) router.replace('/sign-in');
  }, [session, router]);

  useEffect(() => {
    if (sessionQuery.error && isSessionError(sessionQuery.error)) {
      router.replace('/sign-in');
    }
  }, [sessionQuery.error, router]);

  if (sessionQuery.isPending) {
    return (
      <div className="mx-auto flex min-h-screen w-full max-w-md flex-col justify-center px-lg">
        <StateBlock variant="loading" />
      </div>
    );
  }

  if (sessionQuery.isError) {
    return (
      <div className="mx-auto flex min-h-screen w-full max-w-md flex-col justify-center px-lg">
        <StateBlock
          variant="error"
          errorMessage={errorText(sessionQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void sessionQuery.refetch()}
        />
      </div>
    );
  }

  if (!session) {
    // Signed out — the effect above redirects to /sign-in.
    return (
      <div className="mx-auto flex min-h-screen w-full max-w-md flex-col justify-center px-lg">
        <StateBlock variant="loading" />
      </div>
    );
  }

  const waiting = menuCounts(waitingCards(overview.data ?? [], roles, PERMISSIONS));
  const navItems: NavItem[] = visibleNav(roles, PERMISSIONS).flatMap((section) =>
    section.items.map((item) => ({
      href: item.href,
      label: dict.nav[item.labelKey],
      group: dict.nav.groups[section.id],
      waiting: waiting[item.href],
    })),
  );
  const badge = scopeBadge(session.admin, {
    role: roleLabel,
    country: countryName,
    allCountries: dict.nav.scope.allCountries,
  });

  const signOut = async () => {
    clearActivity(window.localStorage);
    try {
      await sessionRepository.signOut();
    } finally {
      queryClient.clear();
      router.replace('/sign-in');
    }
  };

  return (
    <>
      <SessionGuard />
      <AppShell
        appName={dict.meta.title}
        navItems={navItems}
        waitingLabel={dict.nav.waiting}
        adminName={session.admin.name}
        adminRoleLabel={badge}
        superAdmin={isSuperAdmin(roles)}
        signOutLabel={dict.auth.signOut}
        onSignOut={() => void signOut()}
      >
        {children}
      </AppShell>
    </>
  );
}
