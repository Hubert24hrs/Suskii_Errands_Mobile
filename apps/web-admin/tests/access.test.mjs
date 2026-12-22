// Unit tests for the console's navigation model and scope badge. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  NAV_SECTIONS,
  codesInScope,
  countriesInScope,
  landingPage,
  scopeBadge,
  staffScopeProblem,
  visibleNav,
} from '../src/lib/access.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';

const hrefs = (roles) => visibleNav(roles, PERMISSIONS).flatMap((s) => s.items.map((i) => i.href));
const sections = (roles) => visibleNav(roles, PERMISSIONS).map((s) => s.id);

test('every page appears exactly once in the sidebar model', () => {
  const all = NAV_SECTIONS.flatMap((s) => s.items.map((i) => i.href));
  assert.equal(new Set(all).size, all.length);
  for (const href of [
    '/', '/onboarding', '/directory', '/verification', '/jobs', '/support', '/reports', '/disputes', '/sos',
    '/risk', '/payments', '/finance', '/promos', '/referrals', '/admin-users', '/config',
    '/services', '/ai-usage', '/analytics', '/audit', '/meet-verification', '/meet-safety',
  ]) {
    assert.ok(all.includes(href), href);
  }
});

test('a super admin sees every page, in section order', () => {
  assert.deepEqual(hrefs(['super_admin']), NAV_SECTIONS.flatMap((s) => s.items.map((i) => i.href)));
  assert.deepEqual(sections(['super_admin']), ['overview', 'people', 'operations', 'money', 'platform']);
});

test('a country admin sees onboarding, people, operations it serves and read-only money, no platform', () => {
  assert.deepEqual(hrefs(['country_admin']), [
    '/',
    '/onboarding',
    '/directory',
    '/verification',
    '/jobs',
    '/support',
    '/reports',
    '/sos',
    '/risk',
    '/promos',
    '/referrals',
  ]);
  assert.ok(!sections(['country_admin']).includes('platform'));
});

test('Meet reports are for super admins and Meet moderators only', () => {
  for (const role of ['country_admin', 'verification_officer', 'support_agent', 'finance_officer', 'dispute_officer']) {
    assert.ok(!hrefs([role]).includes('/meet-safety'), role);
  }
  assert.ok(hrefs(['super_admin']).includes('/meet-safety'));
});

test('errand and meet-up reports are for super admins, support and country admins only', () => {
  for (const role of ['super_admin', 'support_agent', 'country_admin']) {
    assert.ok(hrefs([role]).includes('/reports'), role);
  }
  for (const role of ['verification_officer', 'finance_officer', 'dispute_officer', 'meet_moderator']) {
    assert.ok(!hrefs([role]).includes('/reports'), role);
  }
});

test('onboarding is for super admins and country admins only', () => {
  for (const role of ['verification_officer', 'support_agent', 'finance_officer', 'dispute_officer', 'meet_moderator']) {
    assert.ok(!hrefs([role]).includes('/onboarding'), role);
  }
});

test('existing per-role visibility is unchanged', () => {
  assert.deepEqual(hrefs(['meet_moderator']), ['/meet-verification', '/meet-safety']);
  assert.deepEqual(hrefs(['finance_officer']), [
    '/', '/jobs', '/payments', '/finance', '/promos', '/referrals', '/config', '/ai-usage', '/analytics',
  ]);
  assert.deepEqual(hrefs(['dispute_officer']), ['/', '/jobs', '/disputes']);
  assert.ok(hrefs(['verification_officer']).includes('/meet-verification'));
  assert.ok(!hrefs(['support_agent']).includes('/admin-users'));
});

test('everybody starts on a page they may open', () => {
  assert.equal(landingPage(['super_admin'], PERMISSIONS), '/');
  assert.equal(landingPage(['support_agent'], PERMISSIONS), '/');
  // The overview refuses a Meet moderator, and signing in led there.
  assert.equal(landingPage(['meet_moderator'], PERMISSIONS), hrefs(['meet_moderator'])[0]);
  assert.notEqual(landingPage(['meet_moderator'], PERMISSIONS), '/');
  assert.equal(landingPage(['meet_moderator', 'finance_officer'], PERMISSIONS), '/');
});

test('several roles see the union, and empty sections are dropped', () => {
  const both = hrefs(['dispute_officer', 'finance_officer']);
  assert.ok(both.includes('/disputes') && both.includes('/payments'));
  assert.deepEqual(visibleNav([], PERMISSIONS), []);
});

const labels = {
  role: (r) => ({ super_admin: 'Super admin', country_admin: 'Country admin', support_agent: 'Support agent' })[r] ?? r,
  country: (c) => ({ NG: 'Nigeria', RW: 'Rwanda' })[c] ?? c,
  allCountries: 'All countries',
};

test('the badge names a super admin as unscoped, whatever the column holds', () => {
  assert.equal(scopeBadge({ role: 'super_admin', countryScope: ['NG'] }, labels), 'Super admin · All countries');
});

test('the badge lists a country admin\'s countries by name', () => {
  assert.equal(
    scopeBadge({ role: 'country_admin', countryScope: ['NG', 'RW'] }, labels),
    'Country admin · Nigeria, Rwanda',
  );
  assert.equal(
    scopeBadge({ role: 'support_agent', roles: ['support_agent', 'country_admin'], countryScope: ['XX'] }, labels),
    'Country admin · XX',
  );
  assert.equal(scopeBadge({ role: 'support_agent', countryScope: null }, labels), 'Support agent · All countries');
});

test('countries in scope: all for an unscoped admin, the intersection otherwise', () => {
  const list = [{ code: 'NG' }, { code: 'RW' }, { code: 'KE' }];
  assert.deepEqual(countriesInScope(list, null).map((c) => c.code), ['NG', 'RW', 'KE']);
  assert.deepEqual(countriesInScope(list, ['rw', 'GH']).map((c) => c.code), ['RW']);
  assert.deepEqual(countriesInScope(list, []), []);
  assert.deepEqual(codesInScope(['NG', 'RW'], undefined), ['NG', 'RW']);
  assert.deepEqual(codesInScope(['NG', 'RW'], ['RW', 'KE']), ['RW']);
});

test('a country admin needs at least one country; other roles do not', () => {
  assert.equal(staffScopeProblem('country_admin', []), 'countryRequired');
  assert.equal(staffScopeProblem('country_admin', ['NG']), null);
  assert.equal(staffScopeProblem('super_admin', []), null);
  assert.equal(staffScopeProblem('support_agent', []), null);
});
