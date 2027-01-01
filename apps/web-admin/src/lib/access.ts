// Who sees what in the console: the sidebar's sections and the scope badge in the header.
// Pure and import-free at runtime (type imports only), so `node --test` can load it; the
// permission matrix is passed in rather than imported for the same reason.
//
// Hiding a page is UX, not security: every function behind it re-checks the role and the
// country scope on the server.

import type { AdminAction } from '../mocks/repos/permissions';
import type { AdminRole } from '../mocks/types';
import type { Dictionary } from './i18n';

export type NavSectionId = 'overview' | 'people' | 'operations' | 'money' | 'platform';
export type NavLabelKey = Exclude<keyof Dictionary['nav'], 'groups' | 'scope' | 'waiting'>;

export interface NavEntry {
  href: string;
  labelKey: NavLabelKey;
  /** The read permission that makes the page useful. */
  action: AdminAction;
}

export interface NavSection {
  id: NavSectionId;
  items: NavEntry[];
}

/** Every page, in sidebar order. A page appears once, in the section that owns it. */
export const NAV_SECTIONS: readonly NavSection[] = [
  {
    id: 'overview',
    items: [{ href: '/', labelKey: 'dashboard', action: 'metrics.read' }],
  },
  {
    id: 'people',
    items: [
      { href: '/onboarding', labelKey: 'onboarding', action: 'onboarding.read' },
      { href: '/directory', labelKey: 'directory', action: 'directory.read' },
      { href: '/verification', labelKey: 'verification', action: 'verification.read' },
    ],
  },
  {
    id: 'operations',
    items: [
      { href: '/jobs', labelKey: 'jobs', action: 'jobs.read' },
      { href: '/support', labelKey: 'support', action: 'support.read' },
      { href: '/reports', labelKey: 'reports', action: 'reports.read' },
      { href: '/disputes', labelKey: 'disputes', action: 'disputes.read' },
      { href: '/sos', labelKey: 'sos', action: 'sos.read' },
      { href: '/risk', labelKey: 'risk', action: 'risk.read' },
    ],
  },
  {
    id: 'money',
    items: [
      { href: '/payments', labelKey: 'payments', action: 'payments.read' },
      { href: '/finance', labelKey: 'finance', action: 'payments.read' },
      { href: '/promos', labelKey: 'promos', action: 'promos.read' },
      { href: '/referrals', labelKey: 'referrals', action: 'referrals.read' },
    ],
  },
  {
    id: 'platform',
    items: [
      { href: '/admin-users', labelKey: 'adminUsers', action: 'adminUsers.read' },
      { href: '/config', labelKey: 'config', action: 'config.read' },
      { href: '/services', labelKey: 'services', action: 'services.read' },
      { href: '/ai-usage', labelKey: 'aiUsage', action: 'aiUsage.people' },
      { href: '/analytics', labelKey: 'analytics', action: 'analytics.read' },
      { href: '/audit', labelKey: 'auditLog', action: 'audit.read' },
      { href: '/meet-verification', labelKey: 'meetVerification', action: 'meetVerification.read' },
      { href: '/meet-safety', labelKey: 'meetSafety', action: 'meetSafety.read' },
    ],
  },
];

export type PermissionMatrix = Readonly<Record<AdminAction, readonly AdminRole[]>>;

export function canAny(
  roles: readonly AdminRole[],
  action: AdminAction,
  permissions: PermissionMatrix,
): boolean {
  return roles.some((r) => permissions[action].includes(r));
}

/** The sections and pages these roles may open; a section with nothing in it is dropped. */
export function visibleNav(
  roles: readonly AdminRole[],
  permissions: PermissionMatrix,
): NavSection[] {
  return NAV_SECTIONS.map((section) => ({
    id: section.id,
    items: section.items.filter((item) => canAny(roles, item.action, permissions)),
  })).filter((section) => section.items.length > 0);
}

/** Where these roles start: the first page they may open. A Meet moderator has no overview. */
export function landingPage(roles: readonly AdminRole[], permissions: PermissionMatrix): string {
  return visibleNav(roles, permissions)[0]?.items[0]?.href ?? '/';
}

export function isSuperAdmin(roles: readonly AdminRole[]): boolean {
  return roles.includes('super_admin');
}

/**
 * The header badge: "Super admin · All countries", "Country admin · Nigeria, Rwanda", or a
 * role label with its countries when the role is scoped. A super admin is never scoped.
 */
export function scopeBadge(
  admin: { role: AdminRole; roles?: readonly AdminRole[]; countryScope?: readonly string[] | null },
  labels: { role: (r: AdminRole) => string; country: (code: string) => string; allCountries: string },
): string {
  const roles = admin.roles && admin.roles.length > 0 ? admin.roles : [admin.role];
  if (isSuperAdmin(roles)) return `${labels.role('super_admin')} · ${labels.allCountries}`;
  const lead: AdminRole = roles.includes('country_admin') ? 'country_admin' : admin.role;
  const scope = admin.countryScope ?? null;
  if (scope === null || scope.length === 0) {
    return lead === 'country_admin'
      ? labels.role(lead)
      : `${labels.role(lead)} · ${labels.allCountries}`;
  }
  return `${labels.role(lead)} · ${scope.map(labels.country).join(', ')}`;
}

/**
 * The countries this admin may act in, from those on offer: all of them for an unscoped
 * admin, the intersection with the scope otherwise.
 */
export function countriesInScope<T extends { code: string }>(
  countries: readonly T[],
  scope: readonly string[] | null | undefined,
): T[] {
  if (scope === null || scope === undefined) return [...countries];
  const allowed = new Set(scope.map((c) => c.toUpperCase()));
  return countries.filter((c) => allowed.has(c.code.toUpperCase()));
}

/** The same for a page's own list of country codes. */
export function codesInScope(
  codes: readonly string[],
  scope: readonly string[] | null | undefined,
): string[] {
  return countriesInScope(codes.map((code) => ({ code })), scope).map(({ code }) => code);
}

/**
 * A staff role change is only sent when its scope makes sense: a country admin needs at least
 * one country (the database refuses otherwise), and a super admin is never scoped.
 */
export function staffScopeProblem(
  role: AdminRole,
  countryScope: readonly string[],
): 'countryRequired' | null {
  if (role === 'country_admin' && countryScope.length === 0) return 'countryRequired';
  return null;
}
