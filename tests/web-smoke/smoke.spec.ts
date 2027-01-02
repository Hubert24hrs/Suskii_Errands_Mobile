import { expect, test, type BrowserContext, type Page } from '@playwright/test';

import { signIn as signInToConsole, SUPER_ADMIN } from './console';
import { apps } from './playwright.config';

/**
 * Answers every `next/image` request with its source file, which is what the deployed sites do:
 * on Cloudflare the OpenNext adapter has no IMAGES binding and returns the original file
 * (infra/web/README.md). `next start` runs its own optimiser instead, and during this suite it
 * sometimes stopped answering for one image size for the rest of the run (frontend-ci,
 * 2026-12-18 and 19). The admin routes draw their logo late, after the client sends them to
 * sign-in, so on the desktop viewport a route then waited out the timeout for a logo that never
 * came. The page still asks for `/_next/image`; only the answer comes from the file.
 */
async function serveImagesAsDeployed(context: BrowserContext) {
  await context.route(
    (url) => url.pathname === '/_next/image',
    (route) => {
      const requested = new URL(route.request().url());
      const source = new URL(requested.searchParams.get('url') ?? '', requested);
      return source.origin === requested.origin
        ? route.continue({ url: source.href })
        : route.continue();
    },
  );
}

// Signing in goes on to the home address step once per browser (2026-12-01). Every journey but
// the one that tests that step starts past it.
test.beforeEach(async ({ context }) => {
  await context.addInitScript(() => window.localStorage.setItem('suskii.addressPromptSeen', '1'));
  await serveImagesAsDeployed(context);
});

const routes: Record<keyof typeof apps, string[]> = {
  customer: [
    '/',
    '/en',
    '/en/auth',
    '/en/address',
    '/en/requests',
    '/en/requests/new',
    '/en/messages',
    '/en/concierge',
    '/en/wallet',
    '/en/referrals',
    '/en/promos',
    '/en/disputes',
    '/en/support',
    '/en/settings',
    '/en/verify',
    '/en/meet',
    '/en/meet/events',
    '/en/meet/events/meet-1',
    '/en/meet/events/new',
    '/en/meet/account',
    '/en/meet/meet-1',
    '/en/provider',
    '/en/provider/offers',
    '/en/provider/jobs',
    '/en/provider/jobs/job-p1',
    '/en/provider/jobs/job-p1/chat',
    '/en/provider/earnings',
    '/en/provider/tools',
    '/en/provider/business',
    '/en/provider/onboarding',
    '/en/provider/verification',
    '/en/trip',
  ],
  marketing: [
    '/',
    '/en',
    '/en/services',
    '/en/how-it-works',
    '/en/become-a-provider',
    '/en/businesses',
    '/en/safety',
    '/en/meet',
    '/en/referrals',
    '/en/faq',
    '/en/contact',
    '/en/cities/lagos',
    '/en/legal/terms',
    '/en/legal/privacy',
    '/en/legal/meet-guidelines',
    '/en/legal/child-safety',
    '/en/delete-account',
  ],
  admin: [
    '/sign-in',
    '/',
    '/jobs',
    '/disputes',
    '/support',
    '/reports',
    '/verification',
    '/payments',
    '/risk',
    '/sos',
    '/promos',
    '/referrals',
    '/config',
    '/directory',
    '/analytics',
    '/audit',
    '/admin-users',
    '/services',
    '/ai-usage',
    '/meet-verification',
    '/meet-safety',
  ],
};

/** Collects console errors and uncaught exceptions for one page. */
function watchErrors(page: Page): string[] {
  const errors: string[] = [];
  page.on('console', (m) => {
    if (m.type() === 'error') errors.push(m.text());
  });
  page.on('pageerror', (e) => errors.push(e.message));
  return errors;
}

/** A picture of one dot. The form of an ID shows what was taken, so here it has to be a real one. */
const ID_PHOTO = {
  name: 'id.png',
  mimeType: 'image/png',
  buffer: Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
    'base64',
  ),
};

/** Sets the switches of the mock backend on the page that is open (MockBehavior), and only these. */
const setBehavior = (page: Page, behavior: Record<string, unknown>) =>
  page.evaluate((b) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify(b)), behavior);

/** Where the browser is from now on. Left to itself it repeats its last answer for two minutes. */
const moveTo = (page: Page, latitude: number, longitude: number) =>
  page.evaluate(
    ([lat, lng]) => {
      navigator.geolocation.getCurrentPosition = (found) =>
        found({ coords: { latitude: lat, longitude: lng } } as GeolocationPosition);
    },
    [latitude, longitude],
  );

for (const [app, { port }] of Object.entries(apps)) {
  test.describe(app, () => {
    for (const route of routes[app as keyof typeof apps]) {
      test(`${route} renders cleanly`, async ({ page }) => {
        const errors = watchErrors(page);
        const response = await page.goto(`http://127.0.0.1:${port}${route}`, {
          waitUntil: 'networkidle',
        });
        expect(response, 'navigation response').not.toBeNull();
        expect(response!.status(), 'HTTP status').toBeLessThan(400);
        await expect(page.locator('body')).toBeVisible();
        await expect(page.locator('html')).toHaveAttribute('lang', /.+/);
        // A CSP violation or a hydration error shows up here first.
        expect(errors, 'console errors').toEqual([]);
      });
    }

    test('sends the security headers', async ({ request }) => {
      const response = await request.get(
        `http://127.0.0.1:${port}${routes[app as keyof typeof apps][0]}`,
      );
      const headers = response.headers();
      expect(headers['content-security-policy']).toContain("frame-ancestors 'none'");
      expect(headers['content-security-policy']).toContain("object-src 'none'");
      expect(headers['x-content-type-options']).toBe('nosniff');
      expect(headers['x-frame-options']).toBe('DENY');
      expect(headers['referrer-policy']).toBe('strict-origin-when-cross-origin');
      expect(headers['permissions-policy']).toBeTruthy();
      expect(headers['x-powered-by']).toBeUndefined();
    });

    test('lets a browser keep the picture of its tab', async ({ request }) => {
      const response = await request.get(`http://127.0.0.1:${port}/icon.png`);
      expect(response.status()).toBe(200);
      expect(response.headers()['cache-control']).toContain('max-age=31536000');
    });

    for (const scheme of ['dark', 'light'] as const) {
      test(`paints the ${scheme} token background`, async ({ browser }) => {
        const context = await browser.newContext({ colorScheme: scheme });
        // Its own context, which the beforeEach above does not reach.
        await serveImagesAsDeployed(context);
        const page = await context.newPage();
        await page.goto(`http://127.0.0.1:${port}${routes[app as keyof typeof apps][1]}`);
        // The page background is the body's, or the root's when the body is
        // transparent.
        const background = await page.evaluate(() => {
          const body = getComputedStyle(document.body).backgroundColor;
          return body === 'rgba(0, 0, 0, 0)'
            ? getComputedStyle(document.documentElement).backgroundColor
            : body;
        });
        const [r, g, b] = background.match(/\d+/g)!.map(Number);
        const luminance = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
        if (scheme === 'dark') expect(luminance).toBeLessThan(0.2);
        else expect(luminance).toBeGreaterThan(0.8);
        await context.close();
      });
    }
  });
}

// What a chat app shows under a link (ADR-0069).
for (const [app, origin] of [
  ['customer', 'https://app.suskiierrand.com'],
  ['marketing', 'https://suskiierrand.com'],
] as const) {
  test(`${app}: a shared link carries the logo`, async ({ page, request }) => {
    const base = `http://127.0.0.1:${apps[app].port}`;
    await page.goto(`${base}/en`);
    const address = await page.locator('meta[property="og:image"]').getAttribute('content');
    const picture = new URL(address ?? '');
    expect(picture.origin).toBe(origin);
    const answer = await request.get(`${base}${picture.pathname}`);
    expect(answer.status()).toBe(200);
    expect(answer.headers()['content-type']).toBe('image/jpeg');
  });
}

// 2026-12-01: English only. Nigerian Pidgin (/pcm) is retired, and its old links move permanently
// to the same page under /en, query string and all.
test.describe('retired /pcm locale', () => {
  const cases: Array<[keyof typeof apps, string, string]> = [
    ['customer', '/pcm', '/en'],
    ['customer', '/pcm/provider', '/en/provider'],
    ['marketing', '/pcm', '/en'],
    ['marketing', '/pcm/legal/child-safety', '/en/legal/child-safety'],
    ['marketing', '/pcm/delete-account?from=app', '/en/delete-account?from=app'],
  ];

  for (const [app, from, to] of cases) {
    test(`${app} ${from} redirects permanently to ${to}`, async ({ request, page }) => {
      const base = `http://127.0.0.1:${apps[app].port}`;
      const response = await request.get(`${base}${from}`, { maxRedirects: 0 });
      expect([301, 308]).toContain(response.status());
      const location = new URL(response.headers()['location'], base);
      expect(location.pathname + location.search).toBe(to);

      await page.goto(`${base}${from}`);
      const landed = new URL(page.url());
      expect(landed.pathname + landed.search).toBe(to);
      await expect(page.locator('html')).toHaveAttribute('lang', 'en');
    });
  }
});

// 2026-12-31 (ADR-0076): Next.js 16 keeps the pages of a tab in its history in another form than 15
// did, and cannot go back to one of the old form by itself: the address changed and the page stayed.
// A tab that was open while the sites moved over still has such pages (instrumentation-client.ts).
test.describe('Back in a tab that was open before Next.js 16', () => {
  const title = (page: Page, name: string) => page.getByRole('heading', { level: 1, name });

  const go = (page: Page, path: string) =>
    page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);

  /** Keeps the page that is open the way version 15 did: the router's list with nothing around it. */
  async function keepAsBefore(page: Page) {
    await page.waitForFunction(() => window.history.state?.__PRIVATE_NEXTJS_INTERNALS_TREE);
    await page.evaluate(() => {
      const { tree } = window.history.state.__PRIVATE_NEXTJS_INTERNALS_TREE;
      if (!Array.isArray(tree)) throw new Error('Next.js keeps the pages of a tab in a new form');
      window.history.replaceState({ __NA: true, __PRIVATE_NEXTJS_INTERNALS_TREE: tree }, '');
    });
  }

  const cases: Array<[keyof typeof apps, [string, string], [string, string]]> = [
    ['customer', ['/en/support', 'Help & support'], ['/en/settings', 'Settings']],
    ['marketing', ['/en/services', 'Services'], ['/en/faq', 'Frequently asked questions']],
  ];

  for (const [app, [from, first], [to, second]] of cases) {
    test(`${app}: shows the page before`, async ({ page }) => {
      const errors = watchErrors(page);
      const base = `http://127.0.0.1:${apps[app].port}`;
      await page.goto(`${base}${from}`);
      await expect(title(page, first)).toBeVisible();
      await keepAsBefore(page);
      await go(page, to);
      await expect(title(page, second)).toBeVisible();
      await page.goBack();
      await expect(title(page, first)).toBeVisible();
      expect(page.url()).toBe(`${base}${from}`);
      expect(errors).toEqual([]);
    });
  }

  // The demo of the console keeps its session in memory, so a page that is loaded again asks for it.
  test('admin: loads the page before again', async ({ page }) => {
    await signInToConsole(page, SUPER_ADMIN);
    await expect(title(page, 'Dashboard')).toBeVisible();
    await go(page, '/jobs');
    await expect(title(page, 'Jobs')).toBeVisible();
    await keepAsBefore(page);
    await go(page, '/disputes');
    await expect(title(page, 'Disputes')).toBeVisible();
    await page.goBack();
    await expect(title(page, 'Sign in to Suskii Admin')).toBeVisible();
  });
});

// 2026-12-31 (ADR-0076): Safari up to 14.0 puts a mark in front of the first text a TextDecoder with
// `ignoreBOM` reads, and the React of Next.js 16 reads every page with one. The page came, and a moment
// later it was "Something went wrong". Here the browser does what that Safari does. Only the public
// site is asked: the other two need a newer Safari in any case (instrumentation-client.ts).
test('marketing: a page stays readable in a Safari from before 14.1', async ({ page }) => {
  await page.addInitScript(() => {
    const { decode } = TextDecoder.prototype;
    const used = new WeakSet<TextDecoder>();
    TextDecoder.prototype.decode = function (...given) {
      const mark = this.ignoreBOM && !used.has(this) ? '\uFEFF' : '';
      used.add(this);
      return mark + decode.apply(this, given);
    };
  });
  const errors = watchErrors(page);
  await page.goto(`http://127.0.0.1:${apps.marketing.port}/en/legal/privacy`, { waitUntil: 'networkidle' });
  await expect(page.getByRole('heading', { level: 1, name: 'Privacy policy' })).toBeVisible();
  expect(errors).toEqual([]);
});

// 2026-12-31 (ADR-0076): what a link loads ahead comes in one answer, as with Next.js 15. Left to
// itself version 16 asks apart for the page and for what stands around it, and all the texts of the
// site are in both.
test('customer: a page loaded ahead comes in one piece', async ({ page }) => {
  const asked: string[] = [];
  page.on('request', (request) => {
    const part = request.headers()['next-router-segment-prefetch'];
    if (part && part !== '/_tree') asked.push(part);
  });
  await page.goto(`http://127.0.0.1:${apps.customer.port}/en`, { waitUntil: 'networkidle' });
  expect(asked.length).toBeGreaterThan(5);
  expect(asked.filter((part) => !part.endsWith('/__PAGE__'))).toEqual([]);
});

test.describe('marketing app-link files', () => {
  const base = `http://127.0.0.1:${apps.marketing.port}`;

  // Unconfigured (no fingerprints, no Team ID) they must still be well-formed: Android reads
  // an empty list as "no association", and iOS treats a 404 the same way.
  test('assetlinks.json is JSON at the well-known path', async ({ request }) => {
    const response = await request.get(`${base}/.well-known/assetlinks.json`);
    expect(response.status()).toBe(200);
    expect(response.headers()['content-type']).toContain('application/json');
    expect(Array.isArray(await response.json())).toBe(true);
  });

  test('apple-app-site-association answers without a redirect', async ({ request }) => {
    const response = await request.get(`${base}/.well-known/apple-app-site-association`, {
      maxRedirects: 0,
    });
    expect([200, 404]).toContain(response.status());
  });
});

// 2026-12-20: the app's invitation link lands on the public referrals page with the code in the
// query. A real code is shown; anything else in the link is ignored and never displayed. The
// store link is the Google Play listing, no longer a placeholder.
test.describe('marketing: referral invitation and the store link', () => {
  const base = `http://127.0.0.1:${apps.marketing.port}`;

  test('the page shows the code the link carries, and only a real one', async ({ page }) => {
    const errors = watchErrors(page);
    // Idle before the first page is left, too: Playwright looks at every request here, because it
    // answers the pictures itself (serveImagesAsDeployed). Now and then it does not hear that the
    // move has cut off a link's request, and then it waits in vain for the second page to be idle.
    // The second one has hydrated and had its chance to show the text.
    await page.goto(`${base}/en/referrals?code=k7mnp2qr`, { waitUntil: 'networkidle' });
    await expect(page.getByTestId('referral-invite-code')).toHaveText('K7MNP2QR');
    await expect(page.getByTestId('referral-rewards-note')).toContainText('Referral rewards are not paid');
    await page.goto(`${base}/en/referrals?code=Send+money+here`, { waitUntil: 'networkidle' });
    await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
    await expect(page.getByTestId('referral-invite')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('Get the app opens the Google Play listing', async ({ page }) => {
    await page.goto(`${base}/en`);
    await expect(page.locator('#download a')).toHaveAttribute(
      'href',
      'https://play.google.com/store/apps/details?id=com.suskiierrands.app',
    );
    await expect(page.locator('a[href="#"]')).toHaveCount(0);
  });
});

// 2026-10-24: Google/Apple sign-in, the renamed concierge card and Suskii Meet, on the mock
// backend (the build the smoke run serves has no Supabase env).
test.describe('customer: sign-in, home and Suskii Meet', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('Google signs the demo user in; home names the new services', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await expect(page.getByTestId('auth-apple')).toHaveCount(0);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
    await expect(page.getByText('Ask Suskii for any service')).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Suskii Meet' })).toBeVisible();
    // The home dropdown starts a request with the chosen service already selected.
    await page.getByLabel('All services available').selectOption('shopping');
    await page.waitForURL(`${base}/en/requests/new?service=shopping`);
    await expect(page.locator('#category')).toHaveValue('shopping');
    expect(errors).toEqual([]);
  });

  test('join a meet-up near here', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
    const errors = watchErrors(page);
    await page.goto(`${base}/en/meet`);
    await expect(page.getByTestId('meet-card-meet-1')).toContainText('km away');
    await page.getByTestId('meet-card-meet-1').click();
    await page.getByTestId('meet-join').click();
    await expect(page.getByTestId('meet-leave')).toBeVisible();
    await expect(page.getByText("Who's going")).toBeVisible();
    expect(errors).toEqual([]);
  });

  // Meet v5 (M1-PR11): the 1.4.0 address of a meet-up redirects to Events, and the account page
  // says plainly when Meet is not there for the account (the mock has it off).
  test('a legacy meet-up link opens it under Events; the Meet account page answers', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/meet/meet-1`);
    await page.waitForURL(`${base}/en/meet/events/meet-1`);
    await expect(page.getByTestId('meet-join')).toBeVisible();
    await page.goto(`${base}/en/meet/account`);
    await expect(page.getByTestId('meet-account-off')).toBeVisible();
    expect(errors).toEqual([]);
  });
});

// 2026-12-22 (M1, M2, M3, M5): a meet-up's venue is a place on the map, never where its host sits;
// anybody can report a meet-up and block its host; one our team took down says so.
test.describe('customer: Meet on the website', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  async function signIn(page: Page) {
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
  }

  async function go(page: Page, path: string) {
    await page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
    await page.waitForURL(`**${path}`);
  }

  test('host one at a venue found on the map', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/meet');
    await page.getByTestId('meet-create').click();
    await page.getByTestId('meet-title').fill('Sunday picnic');
    await page.getByTestId('meet-venue').fill('Muri Okunola Park');
    await expect(page.getByText('Pick somewhere public, never your home.')).toBeVisible();
    await expect(page.getByTestId('map-use-my-location')).toHaveCount(0);
    await page.getByTestId('meet-publish').click();
    await expect(page.getByText('Put the pin on the venue to publish.')).toBeVisible();
    await page.getByTestId('map-search').fill('Admiralty Way, Lekki');
    // Inside the form, which it must not send.
    await page.getByTestId('map-search').press('Enter');
    await expect(page.getByTestId('map-fallback')).toContainText('Venue pin set');
    await expect(page.getByText('Put the pin on the venue to publish.')).toHaveCount(0);
    await page.getByTestId('meet-publish').click();
    await expect(page.getByRole('heading', { name: 'Sunday picnic' })).toBeVisible();
    await expect(page.getByTestId('meet-cancel')).toBeVisible();
    // Nobody reports their own.
    await expect(page.getByTestId('meet-report')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('report a meet-up and stay friends with its host', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/meet/events/meet-1');
    await page.getByTestId('meet-report').click();
    const sheet = page.getByRole('dialog', { name: 'Report this meet-up' });
    await expect(sheet).toContainText('Saturday book club');
    await expect(sheet).toContainText("The host won't be told who reported them.");
    // The block is on to begin with, so what else it does stands beside it.
    await expect(sheet).toContainText("The block covers errands too, and you can't always undo it yet.");
    await expect(sheet.getByTestId('report-send')).toBeDisabled();
    await sheet.getByLabel('Fake meet-up or host').check();
    // Key by key: the dialog took the focus back at every letter, and only the first one arrived.
    await sheet.getByTestId('report-details').click();
    await page.keyboard.type('The venue is closed.');
    await expect(sheet.getByTestId('report-details')).toHaveValue('The venue is closed.');
    await sheet.getByLabel('Also block the host').uncheck();
    // Not sent, not said to be.
    await page.evaluate(() => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ offline: true })));
    await sheet.getByTestId('report-send').click();
    await expect(sheet.getByTestId('report-error')).toBeVisible();
    await expect(page.getByTestId('meet-reported')).toHaveCount(0);
    await page.evaluate(() => window.localStorage.removeItem('suskii.mock.behavior'));
    await sheet.getByTestId('report-send').click();
    await expect(page.getByTestId('meet-reported')).toHaveText('We got your report. Our team will check it.');
    await expect(sheet).toHaveCount(0);
    await expect(page.getByTestId('meet-join')).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('block a host, and their meet-ups are gone', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/meet/events');
    await expect(page.getByTestId('meet-card-meet-3')).toBeVisible();
    await page.getByTestId('meet-card-meet-1').click();
    await page.getByTestId('meet-block').click();
    const sheet = page.getByRole('dialog', { name: 'Block the host' });
    await expect(sheet).toContainText("The block covers errands too, and you can't always undo it yet.");
    await expect(sheet.getByTestId('report-block')).toHaveCount(0);
    await sheet.getByLabel('Harassment').check();
    await sheet.getByRole('button', { name: 'Block and report' }).click();
    await expect(page.getByTestId('meet-blocked')).toHaveText(
      'We got your report and blocked the host. Our team will check it.',
    );
    await expect(page.getByTestId('meet-join')).toHaveCount(0);
    await page.getByRole('link', { name: 'All meet-ups' }).click();
    await expect(page.getByTestId('meet-card-meet-2')).toBeVisible();
    await expect(page.getByTestId('meet-card-meet-1')).toHaveCount(0);
    await expect(page.getByTestId('meet-card-meet-3')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // 2026-12-22: with Meet on, hosting and joining need a date of birth. Looking does not.
  test('the date of birth is asked once, before hosting', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ meetOn: true, meetAgeGiven: false })),
    );
    await signIn(page);
    await go(page, '/en/meet/events');
    await expect(page.getByTestId('meet-card-meet-1')).toBeVisible();
    await page.getByTestId('meet-create').click();
    const ask = page.getByRole('dialog', { name: 'Your date of birth' });
    await expect(ask).toContainText(
      'Only people of 18 and over can host or join a meet-up. We never show the date.',
    );
    await expect(ask).toContainText(
      'By continuing you agree to the Suskii Meet terms and community guidelines.',
    );
    await expect(ask.getByRole('link', { name: 'Suskii Meet terms and community guidelines' })).toHaveAttribute(
      'href',
      'https://suskiierrand.com/en/legal/meet-guidelines',
    );
    await expect(ask.getByRole('checkbox')).toHaveCount(0);
    await expect(ask.getByTestId('meet-age-continue')).toBeDisabled();
    await expect(page.getByTestId('meet-title')).toHaveCount(0);
    await ask.getByLabel('Date of birth').fill('1995-05-17');
    await expect(ask.getByTestId('meet-age-is')).toHaveText(/^You are \d\d$/);
    await ask.getByTestId('meet-age-continue').click();
    await expect(page.getByTestId('meet-title')).toBeVisible();
    await expect(ask).toHaveCount(0);
    // Closed and opened again: not a second time.
    await page.getByTestId('meet-create').click();
    await expect(page.getByTestId('meet-title')).toHaveCount(0);
    await page.getByTestId('meet-create').click();
    await expect(page.getByTestId('meet-title')).toBeVisible();
    await expect(page.getByRole('dialog')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('somebody who goes back has not joined, and goes through once they answer', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ meetOn: true, meetAgeGiven: false })),
    );
    await signIn(page);
    await go(page, '/en/meet/events/meet-1');
    await page.getByTestId('meet-join').click();
    const ask = page.getByRole('dialog', { name: 'Your date of birth' });
    await expect(ask).toBeVisible();
    await page.keyboard.press('Escape');
    await expect(ask).toHaveCount(0);
    await expect(page.getByTestId('meet-join')).toBeEnabled();
    await page.getByTestId('meet-join').click();
    await ask.getByLabel('Date of birth').fill('1995-05-17');
    await ask.getByTestId('meet-age-continue').click();
    await expect(page.getByTestId('meet-leave')).toBeVisible();
    await expect(page.getByText('7 going')).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('somebody under 18 gets a gentle no, also where the meet-ups were', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ meetOn: true, meetAgeGiven: false })),
    );
    await signIn(page);
    await go(page, '/en/meet/events/meet-1');
    await page.getByTestId('meet-join').click();
    await page.getByTestId('meet-age-date').fill(`${new Date().getFullYear() - 15}-01-01`);
    await page.getByTestId('meet-age-continue').click();
    const no = page.getByRole('dialog', { name: "You're not 18 yet" });
    await expect(no).toContainText('Meet-ups are only for people aged 18 and over.');
    await expect(no).not.toContainText(/errand|ban/i);
    await expect(no.getByRole('link', { name: 'Contact support' })).toHaveAttribute('href', '/en/support');
    await no.getByRole('button', { name: 'Go back' }).click();
    await expect(no).toHaveCount(0);
    // The server shows them no meet-up of somebody else any more, and a retry would not change that.
    const instead = page.getByTestId('meet-turned-away');
    await expect(instead).toContainText("You're not 18 yet");
    await expect(page.getByTestId('meet-join')).toHaveCount(0);
    await page.getByRole('link', { name: 'All meet-ups' }).click();
    await page.waitForURL(`${base}/en/meet/events`);
    await expect(instead).toContainText('Meet-ups are only for people aged 18 and over.');
    await expect(page.getByTestId('meet-card-meet-3')).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Retry' })).toHaveCount(0);
    // Not asked again: the answer stands.
    await page.getByTestId('meet-create').click();
    await expect(no).toBeVisible();
    await page.keyboard.press('Escape');
    expect(errors).toEqual([]);
  });

  test('one our team took down reads as cancelled to the people going', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/meet/events');
    await page.getByRole('tab', { name: 'My meet-ups' }).click();
    const card = page.getByTestId('meet-card-meet-4');
    await expect(card).toContainText('Cancelled');
    await expect(card).not.toContainText('Hosted by');
    await expect(card).not.toContainText('going');
    await card.click();
    await expect(page.getByTestId('meet-cancelled')).toContainText("It is not taking place, so there's no need to go.");
    await expect(page.getByText('Hosted by')).toHaveCount(0);
    await expect(page.getByText("Who's going")).toHaveCount(0);
    await expect(page.getByTestId('meet-leave')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('deleting says what is erased, and that a paid plan goes on', async ({ page, context }) => {
    await context.addInitScript(() =>
      window.localStorage.setItem(
        'suskii.mock.behavior',
        JSON.stringify({ meetOn: true, meetPlanStore: 'play_store' }),
      ),
    );
    const plan = 'This does not cancel your paid Meet plan. Cancel it in Google Play.';
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/meet');
    await page.getByTestId('meet-account-link').click();
    await expect(page.getByText('Hide your profile until you come back. Your matches and chats stay.')).toBeVisible();
    await expect(page.getByText(/a copy is kept for 30 days, then deleted for both of you/)).toBeVisible();
    await expect(page.getByTestId('meet-plan-note')).toHaveText(plan);
    await go(page, '/en/settings');
    await page.getByRole('button', { name: 'Delete account' }).click();
    await expect(page.getByRole('dialog').getByTestId('meet-plan-note')).toHaveText(plan);
    expect(errors).toEqual([]);
  });

  // The server closes their own profile to both, and the whole page waited for it: neither could
  // undo a block or delete the profile, which the privacy policy promises at any time.
  for (const { who, refusal, says } of [
    { who: 'somebody suspended', refusal: 'ERR_MEET_SUSPENDED', says: 'Your Meet access is paused for now.' },
    {
      who: 'somebody not yet on the changed guidelines',
      refusal: 'ERR_MEET_GUIDELINES_OUTDATED',
      says: 'To go on using Meet, read and accept them in the Android app.',
    },
  ]) {
    test(`${who} can still undo a block and delete their Meet profile`, async ({ page, context }) => {
      await context.addInitScript(
        (meetRefusal) =>
          window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ meetOn: true, meetRefusal })),
        refusal,
      );
      const errors = watchErrors(page);
      await page.goto(`${base}/en/meet/account`);
      const note = page.getByTestId('meet-account-refused');
      await expect(note).toContainText(says);
      await expect(note).toContainText('Here you can still unblock people and delete your Meet profile.');
      await expect(page.getByRole('switch')).toHaveCount(0);
      await page.getByRole('button', { name: 'Unblock' }).click();
      await expect(page.getByTestId('meet-unblock-meet-p-femi')).toHaveCount(0);
      // Hosts without a Meet profile are not in this list, so it does not say that nobody is blocked.
      await expect(page.getByText("You haven't blocked any Meet profiles.")).toBeVisible();
      await page.getByTestId('meet-delete').click();
      await page.getByTestId('meet-delete-confirm').click();
      await expect(page.getByText('Your Meet profile was deleted.')).toBeVisible();
      await expect(page.getByTestId('meet-delete')).toHaveCount(0);
      await expect(note).not.toContainText('delete your Meet profile');
      expect(errors).toEqual([]);
    });
  }

  // Their phone is one of a banned account, for instance. The server still lets them delete.
  test('somebody whose account cannot use Meet can still delete their Meet profile', async ({ page, context }) => {
    await context.addInitScript(() =>
      window.localStorage.setItem(
        'suskii.mock.behavior',
        JSON.stringify({ meetOn: true, meetRefusal: 'ERR_MEET_UNAVAILABLE' }),
      ),
    );
    const errors = watchErrors(page);
    await page.goto(`${base}/en/meet/account`);
    await expect(page.getByTestId('meet-account-refused')).toHaveText("Suskii Meet isn't available on this account.");
    await expect(page.getByRole('switch')).toHaveCount(0);
    // The server refuses them their blocked list, so the page does not say that it is empty.
    await expect(page.getByRole('heading', { name: 'Blocked' })).toHaveCount(0);
    await page.getByTestId('meet-delete').click();
    await page.getByTestId('meet-delete-confirm').click();
    await expect(page.getByText('Your Meet profile was deleted.')).toBeVisible();
    await expect(page.getByTestId('meet-delete')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // 2026-12-30: a member who left the sign-up after the photo read that it was being checked, and
  // nothing asked for the area that was missing.
  test('a Meet sign-up that was left is not called "in review"', async ({ page, context }) => {
    await context.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ meetOn: true, meetSignUpLeft: true })),
    );
    const errors = watchErrors(page);
    await page.goto(`${base}/en/meet/account`);
    await expect(page.getByTestId('meet-account-profile')).toContainText('Not finished');
    expect(errors).toEqual([]);
  });

  // 2026-12-23: a blocked list that could not be read was shown as an empty one, and a page that could
  // not ask said that Meet was off.
  test('what the Meet account page could not read is said, and read again', async ({ page, context }) => {
    await context.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ meetOn: true, offline: true })),
    );
    await page.clock.install();
    const errors = watchErrors(page);
    await page.goto(`${base}/en/meet/account`);
    const failed = page.getByText('No connection. Check your network and try again.');
    const retry = page.getByRole('button', { name: 'Retry' });
    await expect(failed).toBeVisible();
    await setBehavior(page, { meetOn: true, meetBlocksUnread: true });
    await retry.click();
    await expect(page.getByTestId('meet-account-profile')).toBeVisible();
    // Past the last time it is asked for by itself.
    await page.clock.runFor(30_000);
    await expect(failed).toBeVisible();
    await expect(page.getByText("You haven't blocked any Meet profiles.")).toHaveCount(0);
    await expect(page.getByTestId('meet-delete')).toBeVisible();
    await setBehavior(page, { meetOn: true });
    await retry.click();
    await expect(page.getByTestId('meet-unblock-meet-p-femi')).toBeVisible();
    expect(errors).toEqual([]);
  });
});

// 2026-12-20: the invitation link is the one the app shares, the public site's referrals page
// with the code in the query (referralShareLink in packages/suskii_core). It used to name a
// domain that is not Suskii's.
test.describe('customer: referral link', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('the share link opens the public referrals page with the code', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
    await page.evaluate(() => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/referrals'));
    await expect(
      page.getByText('https://suskiierrand.com/en/referrals?code=ADAK7M2Q', { exact: true }),
    ).toBeVisible();
    expect(errors).toEqual([]);
  });
});

// OD-90 (2026-12-22): a visitor in a country that is not open signed up as a Nigerian without a
// word, and nothing on the website said which country an account was for.
test.describe('customer: the country of a new account', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const question = (page: Page) => page.getByTestId('auth-country-question');
  const signUp = async (page: Page) => {
    await page.getByTestId('auth-email').fill('bisi@example.com');
    await page.getByTestId('auth-password').fill('errands2026');
    await page.getByTestId('auth-password-again').fill('errands2026');
    await page.getByTestId('auth-submit').click();
    await page.getByTestId('auth-code').fill('123456');
    await page.getByTestId('auth-submit').click();
  };

  test.beforeEach(async ({ context }) => {
    await context.addInitScript(() =>
      window.localStorage.setItem(
        'suskii.mock.behavior',
        JSON.stringify({ visitorsSignIn: true, currentUserId: 'user-bisi' }),
      ),
    );
  });

  test.describe('from a country that is not open', () => {
    test.use({ timezoneId: 'Africa/Nairobi', locale: 'en-KE' });

    test('the form says so first, and goes on in an open one', async ({ page }) => {
      const errors = watchErrors(page);
      // The website itself stays open to visitors.
      await page.goto(`${base}/en`);
      await expect(page.getByTestId('home-services')).toBeVisible();
      await page.goto(`${base}/en/auth`);
      await page.getByTestId('auth-to-create').click();
      await expect(question(page)).toContainText("Suskii isn't open in Kenya yet");
      await expect(question(page)).toContainText("We'll open there soon. Suskii works in Nigeria and Rwanda today.");
      await expect(page.getByTestId('auth-email')).toHaveCount(0);
      await page.getByRole('button', { name: 'Go on in Rwanda' }).click();
      await expect(page.getByTestId('auth-country')).toHaveText('Country: Rwanda');
      await expect(page.getByTestId('auth-country')).toBeFocused();
      // Remembered while this tab is open.
      await page.reload();
      await page.getByTestId('auth-to-create').click();
      await expect(page.getByTestId('auth-country')).toHaveText('Country: Rwanda');
      await signUp(page);
      // Their number is from home: beside +250 it was saved as somebody else's in Rwanda.
      await expect(page.getByTestId('contact-phone-code')).toHaveValue('KE');
      await page.getByTestId('contact-phone-number').fill('0712 345 678');
      await page.getByTestId('contact-phone-save').click();
      await expect(page.getByTestId('contact-phone')).toHaveCount(0);
      await page.evaluate(() => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/settings'));
      await expect(page.getByTestId('settings-phone-number-value')).toHaveText('+254•••••5678');
      // The account is Rwanda's.
      await page.getByTestId('settings-phone-change').click();
      await expect(page.getByTestId('contact-phone-code')).toHaveValue('RW');
      expect(errors).toEqual([]);
    });

    test('signing in is never held up, and Google asks first', async ({ page }) => {
      const errors = watchErrors(page);
      await page.goto(`${base}/en/auth`);
      await expect(question(page)).toHaveCount(0);
      await page.getByTestId('auth-google').click();
      await expect(question(page)).toContainText("Suskii isn't open in Kenya yet");
      await expect(question(page)).toContainText('If you already have an account, it keeps the country it has.');
      await expect(page.getByTestId('auth-email')).toBeVisible();
      await page.getByRole('button', { name: 'Go on in Nigeria' }).click();
      await expect(page.getByTestId('contact-phone')).toBeVisible();
      expect(errors).toEqual([]);
    });
  });

  test.describe('from a country Suskii does not know', () => {
    test.use({ timezoneId: 'Europe/London', locale: 'en-GB' });

    test('the form asks, and the answer can be changed', async ({ page }) => {
      const errors = watchErrors(page);
      await page.goto(`${base}/en/auth`);
      await page.getByTestId('auth-to-create').click();
      await expect(question(page)).toContainText('Where will you use Suskii?');
      await expect(question(page)).not.toContainText("isn't open");
      await page.getByRole('button', { name: 'Nigeria', exact: true }).click();
      await expect(page.getByTestId('auth-country')).toHaveText('Country: Nigeria');
      await page.getByTestId('auth-email').fill('bisi@example.com');
      await page.getByTestId('auth-country-change').click();
      await page.getByRole('button', { name: 'Rwanda', exact: true }).click();
      await expect(page.getByTestId('auth-country')).toHaveText('Country: Rwanda');
      await expect(page.getByTestId('auth-email')).toHaveValue('bisi@example.com');
      await signUp(page);
      await expect(page.getByTestId('contact-phone-code')).toHaveValue('RW');
      expect(errors).toEqual([]);
    });
  });

  test.describe('from an open country', () => {
    test.use({ timezoneId: 'Africa/Kigali', locale: 'en-US' });

    test('the form shows which, and asks nothing', async ({ page }) => {
      const errors = watchErrors(page);
      await page.goto(`${base}/en/auth`);
      await page.getByTestId('auth-to-create').click();
      await expect(page.getByTestId('auth-country')).toHaveText('Country: Rwanda');
      await expect(question(page)).toHaveCount(0);
      expect(errors).toEqual([]);
    });
  });
});

// Owner, 2026-12-22: "I didn't see where the customer should input the referral code of someone
// who referred them and also his own referral links/codes".
test.describe("customer: a friend's referral code", () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  // A browser that names no open country is asked for one first (below).
  test.use({ timezoneId: 'Africa/Lagos' });
  const as = (context: BrowserContext, behavior: Record<string, unknown>) =>
    context.addInitScript(
      (b) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify(b)),
      behavior,
    );

  test('comes with the invitation, through sign up, and a wrong one holds nobody up', async ({ page, context }) => {
    await as(context, { visitorsSignIn: true, currentUserId: 'user-bisi' });
    const errors = watchErrors(page);
    await page.goto(`${base}/en?code=ADAK7M2Q`);
    await page.getByRole('banner').getByRole('link', { name: 'Sign in' }).click();
    await page.getByTestId('auth-to-create').click();
    await page.getByTestId('auth-email').fill('bisi@example.com');
    await page.getByTestId('auth-password').fill('errands2026');
    await page.getByTestId('auth-password-again').fill('errands2026');
    await page.getByTestId('auth-submit').click();
    await page.getByTestId('auth-code').fill('123456');
    await page.getByTestId('auth-submit').click();

    const question = page.getByTestId('contact-phone');
    const code = page.getByTestId('contact-phone-friend-code');
    await expect(code).toHaveValue('ADAK7M2Q');
    await code.fill('ZZZZ9999');
    await page.getByTestId('contact-phone-number').fill('0803 000 0003');
    await page.getByTestId('contact-phone-save').click();
    await expect(page.getByTestId('contact-phone-friend-code-error')).toHaveText("That referral code doesn't exist.");
    await page.getByTestId('contact-phone-no-friend-code').click();
    await expect(question).toHaveCount(0);

    // Left out at sign up, it can still be added on the page about it, once.
    await page.evaluate(() => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/referrals'));
    await page.getByTestId('referral-friend-code').fill('https://suskiierrand.com/en/referrals?code=adak7m2q');
    await page.getByTestId('referral-friend-add').click();
    await expect(page.getByText('Code added', { exact: true })).toBeVisible();
    await expect(page.getByTestId('referral-friend')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('the page shares my own, and says nothing of money while there is none', async ({ page, context }) => {
    await as(context, { currentUserId: 'user-keza' });
    await context.addInitScript(() => {
      navigator.share = async (data) => {
        (window as unknown as { shared?: string }).shared = data?.text;
      };
    });
    const errors = watchErrors(page);
    await page.goto(`${base}/en/referrals`);
    const mine = await page.getByTestId('referral-code').innerText();
    await page.getByTestId('referral-share').click();
    expect(await page.evaluate(() => (window as unknown as { shared?: string }).shared)).toBe(
      `Join me on Suskii. Use my code ${mine} when you sign up: https://suskiierrand.com/en/referrals?code=${mine}`,
    );
    await expect(page.getByText('Nobody has joined with your code yet.')).toBeVisible();
    await expect(page.getByRole('main')).not.toContainText(/earn|reward|withdraw/i);
    await page.getByTestId('referral-friend-code').fill(mine);
    await page.getByTestId('referral-friend-add').click();
    await expect(page.getByTestId('referral-friend-code-error')).toHaveText("You can't use your own referral code.");
    expect(errors).toEqual([]);
  });
});

// 2026-12-20: the Promos page, the promo code box on the pay page and the Referrals page are
// behind switches the server turns on (`feature_flags` in the bootstrap), and both are off at
// launch. The mock sends both on, so every other journey here still sees those pages. The
// second test leaves them out of the bootstrap, as a backend that has not turned them on does.
// The Promos page and its home card are drawn on the mock backend only (a real backend has no
// promo list for an account yet), which is the backend this suite runs on.
test.describe('customer: promos and referrals behind their switches', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const push = (page: Page, path: string) =>
    page.evaluate(
      (to) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(to),
      path,
    );
  const card = (page: Page, name: string) => page.getByRole('heading', { name, exact: true });
  // What only each page has. The route crawl above cannot tell a page that rendered from one
  // that sent the visitor home, so a page is checked by its own content.
  const own = {
    '/en/promos': (page: Page) => page.getByLabel('Have a code?', { exact: true }),
    '/en/referrals': (page: Page) => page.getByTestId('referrals-intro'),
  } as const;

  test('on: both home cards, both pages and the code box on the pay page', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en`);
    await expect(card(page, 'Promos')).toBeVisible();
    await expect(card(page, 'Invite friends')).toBeVisible();
    await expect(card(page, 'Ask Suskii for any service')).toBeVisible();
    await push(page, '/en/promos');
    await expect(own['/en/promos'](page)).toBeVisible();
    // Referrals comes between the Promos page and the pay page: the Promos page has a field
    // with the same placeholder as the code box, and must be gone before the box is looked for.
    await push(page, '/en/referrals');
    await expect(own['/en/referrals'](page)).toBeVisible();
    await push(page, '/en/requests/req-7/pay');
    await expect(page.getByPlaceholder('Enter promo code')).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('off: no pages, no home cards and no code box', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.switchesOff', 'promos,referrals'),
    );
    // An address typed or bookmarked goes to the home page once the bootstrap has answered.
    for (const path of ['/en/promos', '/en/referrals']) {
      await page.goto(`${base}${path}`);
      await page.waitForURL(`${base}/en`);
    }
    // The bootstrap is in by now, so a card that is missing is missing because of its switch.
    await expect(card(page, 'My requests')).toBeVisible();
    await expect(card(page, 'Promos')).toHaveCount(0);
    await expect(card(page, 'Invite friends')).toHaveCount(0);
    await push(page, '/en/requests/req-7/pay');
    // The ways to pay are drawn from the same bootstrap, so the box had its chance to show.
    await expect(page.locator('[data-testid^="pay-method-"]').first()).toBeVisible();
    await expect(page.getByPlaceholder('Enter promo code')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // C8 (2026-12-22): a new backend starts with Ask Suskii off, and the home still led there, to
  // "This feature is not available yet."
  test('Ask Suskii off: no card on the home, and its page goes home', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.switchesOff', 'concierge.text'),
    );
    await page.goto(`${base}/en/concierge`);
    await page.waitForURL(`${base}/en`);
    await expect(card(page, 'Promos')).toBeVisible();
    await expect(card(page, 'Ask Suskii for any service')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // One switch off at a time. The two tests above turn both on or both off, so neither would
  // notice a page or a card that answers to the other one's switch.
  for (const [off, gone, kept] of [
    ['promos', { path: '/en/promos', card: 'Promos' }, { path: '/en/referrals', card: 'Invite friends' }],
    ['referrals', { path: '/en/referrals', card: 'Invite friends' }, { path: '/en/promos', card: 'Promos' }],
  ] as const) {
    test(`${off} off alone: its page and card go, the other page and card stay`, async ({ page }) => {
      const errors = watchErrors(page);
      await page.addInitScript(
        (name) => window.localStorage.setItem('suskii.mock.switchesOff', name),
        off,
      );
      await page.goto(`${base}${gone.path}`);
      await page.waitForURL(`${base}/en`);
      // The other card is drawn from the same bootstrap, so the missing one had its chance.
      await expect(card(page, kept.card)).toBeVisible();
      await expect(card(page, gone.card)).toHaveCount(0);
      await push(page, kept.path);
      await expect(own[kept.path](page)).toBeVisible();
      expect(errors).toEqual([]);
    });
  }
});

// 2026-12-20: Share live trip on the tracking page is behind the `trip_share` switch. The mock
// sends it on and makes a link to this site's own /en/trip, where the token follows the #.
// req-8 is paid and held, a state in which the tracking page draws its plot and this button;
// req-2 is under way, so its link has something to show.
test.describe('customer: Share live trip behind its switch', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const shareButton = (page: Page) => page.getByRole('button', { name: 'Share live trip' });

  test('on: the button makes a link to copy', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-8/track`);
    await expect(page.getByText(/^Anyone who has the link can follow this errand/)).toBeVisible();
    await shareButton(page).click();
    await expect(page.getByText(`${base}/en/trip#mock-trip-req-8`)).toBeVisible();
    await expect(page.getByRole('button', { name: 'Copy link' })).toBeVisible();
    await page.getByRole('button', { name: 'Stop sharing' }).click();
    await expect(page.getByText('Stopped. The link no longer works.')).toBeVisible();
    await expect(page.getByRole('button', { name: 'Copy link' })).toHaveCount(0);
    // A new press is a new link.
    await shareButton(page).click();
    await expect(page.getByRole('button', { name: 'Copy link' })).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('the link opens without an account and shows where the provider is', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/trip#${'mock-trip-req-2'.padEnd(40, '-')}`);
    await expect(page.getByRole('heading', { level: 1, name: 'Live trip' })).toBeVisible();
    await expect(page.getByText('The provider is working on the errand.')).toBeVisible();
    await expect(page.getByText(/^Position from \d\d:\d\d \(just now\)\.$/)).toBeVisible();
    await expect(page.getByRole('link', { name: 'Open in Google Maps' })).toHaveAttribute(
      'href',
      /^https:\/\/www\.google\.com\/maps\/search\/\?api=1&query=[\d.-]+,[\d.-]+$/,
    );
    await expect(page.getByText(/^This link works until \d\d:\d\d/)).toBeVisible();
    await expect(page.getByRole('link', { name: 'Sign in' })).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('a link that shows nothing says why that can be', async ({ page }) => {
    await page.goto(`${base}/en/trip#${'0'.repeat(64)}`);
    await expect(page.getByText('Nothing to show right now')).toBeVisible();
    await page.goto(`${base}/en/trip`);
    await expect(page.getByText('Nothing to show right now')).toBeVisible();
    await expect(page.getByText(/In an emergency, call your local emergency number\.$/)).toBeVisible();
  });

  test('an errand whose work is done offers no new link', async ({ page }) => {
    const errors = watchErrors(page);
    // The switches are in once this card shows; see the test below.
    await page.goto(`${base}/en`);
    await expect(page.getByRole('heading', { name: 'Invite friends', exact: true })).toBeVisible();
    await page.evaluate(() =>
      (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(
        '/en/requests/req-11/track',
      ),
    );
    await expect(page.getByText('The work is done, so the map no longer follows the provider.')).toBeVisible();
    await expect(shareButton(page)).toHaveCount(0);
    await expect(page.getByText(/^Anyone who has the link can follow this errand/)).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('off: the tracking page has no share button', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.switchesOff', 'trip_share'),
    );
    await page.goto(`${base}/en`);
    // The Invite friends card is drawn from the bootstrap, so once it shows the switches are in,
    // and the page opened next reads them from the same answer.
    await expect(page.getByRole('heading', { name: 'Invite friends', exact: true })).toBeVisible();
    await page.evaluate(() =>
      (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(
        '/en/requests/req-8/track',
      ),
    );
    // The plot is drawn in the same block as the button, so the button had its chance to show.
    await expect(page.getByRole('img', { name: "Map with the provider's position" })).toBeVisible();
    await expect(shareButton(page)).toHaveCount(0);
    expect(errors).toEqual([]);
  });
});

// 2026-10-24: the map pickup, providers near you and closest-first offers (ADR-0022). The smoke
// build has no Maps key, so the location fallback stands in for the map.
test.describe('customer: nearest providers', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('the pickup point comes from the device and the nearby count follows', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
    await page.goto(`${base}/en/requests/new`);
    await expect(page.getByTestId('map-fallback')).toBeVisible();
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByText('Pickup point set')).toBeVisible();
    await expect(page.getByTestId('create-nearby')).toContainText('providers near you');
    expect(errors).toEqual([]);
  });

  test('offers are closest first, each saying how far', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
    await page.goto(`${base}/en/requests/req-1`);
    await expect(page.getByTestId('offers-sort-closest')).toHaveAttribute('aria-selected', 'true');
    const distances = await page.locator('[data-testid^="offer-distance-"]').allTextContents();
    expect(distances.length).toBeGreaterThan(0);
    const km = distances.map((t) => Number.parseFloat(t.replace(/[^0-9.]/g, '')));
    expect([...km].sort((a, b) => a - b)).toEqual(km);
    await page.getByTestId('offers-sort-best').click();
    await expect(page.getByText('Ranked by price and reputation together')).toBeVisible();
    // 2026-12-22: the level was the server's own word, and somebody without jobs had 0.00 stars.
    await expect(page.getByTestId('offer-record-offer-1a')).toHaveText('★ 4.7 · 89 ratings · 312 jobs done');
    await expect(page.getByTestId('offer-record-offer-1c')).toHaveText('New on Suskii, no jobs yet');
    // 2026-12-30: "Verified" stands beside the name of somebody whose ID staff have approved, and says
    // on a tap what it means. Nobody else gets a word about it.
    const verified = page.getByTestId('offer-provider-offer-1a');
    await verified.getByRole('button', { name: "Verified. Suskii has checked this provider's ID." }).click();
    await expect(verified.getByTestId('verified-badge-meaning')).toHaveText("Suskii has checked this provider's ID.");
    await expect(page.getByTestId('offer-provider-offer-1c')).toHaveText('Tunde Bakare');
    expect(errors).toEqual([]);
  });
});

// 2026-10-24 (part 4): provider mode on the website, the same screens as the app's provider side.
// The mock keeps its session in memory, so in-app navigation is client-side (router.push).
test.describe('provider mode', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  async function signIn(page: Page) {
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
  }

  async function go(page: Page, path: string) {
    await page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
    await page.waitForURL(`**${path}`);
  }

  test('switch to provider, go online and make an offer', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await page.getByTestId('dashboard-provider').click();
    await page.waitForURL(`${base}/en/provider`);
    await page.getByTestId('provider-online-toggle').click();
    await expect(page.getByTestId('provider-online-state')).toHaveText("You're online");
    await page.getByTestId('feed-req-feed-1').click();
    await page.getByTestId('offer-send').click();
    await expect(page.getByText('Offer sent.')).toBeVisible();
    await expect(page.getByTestId('feed-my-offer')).toBeVisible();
    expect(errors).toEqual([]);
  });

  // 2026-12-22: the line for the area was empty, as the server names no place before the payment,
  // and nothing said when an errand was wanted.
  test('an open request says about where it is and when, before an offer', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider');
    const area = 'https://www.google.com/maps/search/?api=1&query=6.450000,3.470000';
    const request = page.getByRole('listitem').filter({ has: page.getByTestId('feed-req-feed-2') });
    await expect(request).toContainText('Scheduled for');
    await expect(request).not.toContainText('Lekki');
    await expect(request.getByRole('link', { name: 'See the area on a map' })).toHaveAttribute('href', area);
    await page.getByTestId('feed-req-feed-2').click();
    const sheet = page.getByTestId('feed-request-modal');
    await expect(sheet.getByRole('link', { name: /^Pickup.*: See the area on a map$/ })).toHaveAttribute('href', area);
    await expect(sheet).toContainText('Scheduled for');
    await expect(sheet).toContainText(
      'About one kilometre around the pickup. You get the exact address once the customer has paid.',
    );
    await expect(sheet).toContainText(
      'Goods to buy: up to ₦25,000.00. You pay for them first and get that money back once the receipt is approved.',
    );
    await expect(sheet.getByTestId('request-photo-0')).toHaveText('list.jpg');
    expect(errors).toEqual([]);
  });

  test('a paid job shows the way there, the photos and who to ask for', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/jobs/job-p1');
    const directions = 'https://www.google.com/maps/dir/?api=1&destination=';
    await expect(page.getByRole('link', { name: 'Pickup: Open in Google Maps' })).toHaveAttribute(
      'href',
      `${directions}6.453100,3.395800`,
    );
    await expect(page.getByRole('link', { name: 'Destination: Open in Google Maps' })).toHaveAttribute(
      'href',
      `${directions}6.430200,3.418700`,
    );
    await expect(page.getByTestId('request-photo-0')).toHaveText('envelope.jpg');
    await expect(page.getByText(/^Ask for Mrs Okafor/)).toBeVisible();
    await expect(page.getByRole('link', { name: 'Call +2347012345678' })).toHaveAttribute('href', 'tel:+2347012345678');
    await expect(page.getByText('PO-1182')).toBeVisible();
    await expect(page.getByText('Cost centre')).toBeVisible();

    // An errand nobody placed for a business has none of those lines.
    await go(page, '/en/provider/jobs/job-p2');
    await expect(page.getByRole('link', { name: 'Pickup: Open in Google Maps' })).toBeVisible();
    await expect(page.getByRole('link', { name: 'Destination: Open in Google Maps' })).toHaveCount(0);
    await expect(page.getByText('On site contact')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('answer a counter-offer, then run a job to completion', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.4531, longitude: 3.3958 });
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/offers');
    // The customer's counter is its own row: the card names its amount, and the
    // provider's answered 6,500 row is history, not a second card.
    await expect(page.getByTestId('offer-countered-offer-p1')).toContainText('5,500');
    await expect(page.getByTestId('my-offer-offer-p1-r1')).toHaveCount(0);
    await page.getByTestId('offer-accept-offer-p1').click();
    await expect(page.getByText('Accepted. The customer pays next.')).toBeVisible();

    await go(page, '/en/provider/jobs/job-p1');
    // The customer follows from setting off until the work is done, and the provider reads so.
    const sharing = page.getByTestId('job-sharing');
    const shared = 'Sharing your live location with the customer while this page is open.';
    await expect(page.getByTestId('job-start')).toBeVisible();
    await expect(sharing).toHaveCount(0);
    await page.getByTestId('job-start').click();
    await expect(sharing).toHaveText(shared);
    await page.getByTestId('job-arrived').click();
    await page.getByTestId('pin-input-pickup').fill('111111');
    await expect(sharing).toHaveText(shared);
    await page.getByTestId('pin-verify-pickup').click();
    await expect(page.getByText('Wrong PIN. 4 tries left.')).toBeVisible();
    await page.getByTestId('pin-input-pickup').fill('428135');
    await page.getByTestId('pin-verify-pickup').click();
    await expect(page.getByTestId('job-proofs')).toBeVisible();
    await expect(sharing).toHaveText(shared);

    // The page says which proof is missing, and afterwards that only the delivery's PIN is.
    await expect(page.getByTestId('proof-missing')).toHaveText('Still needed: 1 photo.');
    await page.getByTestId('job-complete').click();
    await expect(page.getByText('Add the required proof before marking the job complete.')).toBeVisible();
    await page
      .locator('[data-testid^="proof-input-"]')
      .first()
      .setInputFiles({ name: 'proof.jpg', mimeType: 'image/jpeg', buffer: Buffer.from([0xff, 0xd8, 0xff, 0xd9]) });
    await expect(page.getByText('Proof added.')).toBeVisible();
    await expect(page.getByTestId('proof-missing')).toHaveCount(0);
    await page.getByTestId('job-complete').click();
    await expect(page.getByText('Verify the delivery PIN before you mark the job complete.')).toBeVisible();
    await page.getByTestId('pin-input-delivery').fill('428135');
    await page.getByTestId('pin-verify-delivery').click();
    await expect(page.getByTestId('pin-delivery').getByText('PIN verified.')).toBeVisible();
    await expect(page.getByText('Verify the delivery PIN before you mark the job complete.')).toHaveCount(0);
    await page.getByTestId('job-complete').click();
    await expect(page.getByText('Waiting for the customer to confirm the job is done.')).toBeVisible();
    await expect(sharing).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // 2026-12-23, on staging: 444 metres from the pickup the page said that it had no location, and
  // "My location is not working" stood ready as the reason a dispute would have read.
  test('arrival without a match asks for a reason that can be true', async ({ page, context }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/jobs/job-p1');
    await page.getByTestId('job-start').click();

    // No position at all.
    await page.getByTestId('job-arrived').click();
    const noPosition = page.getByRole('dialog', { name: 'Mark arrival without your location?' });
    await expect(noPosition.getByLabel('My location is not working')).toBeChecked();
    await noPosition.getByRole('button', { name: 'Close' }).click();
    await expect(noPosition).toHaveCount(0);

    // A position, and it is somewhere else.
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.4571, longitude: 3.3958 });
    await page.getByTestId('job-arrived').click();
    const tooFar = page.getByRole('dialog', { name: 'Are you at the pickup?' });
    await expect(tooFar).toContainText('Your location is not at the pickup point.');
    await expect(tooFar.getByText('My location is not working')).toHaveCount(0);
    await expect(tooFar.getByTestId('job-arrived-manual')).toBeDisabled();
    await tooFar.getByLabel('I am at the pickup, but my location is not exact').check();
    await tooFar.getByTestId('job-arrived-manual').click();
    await expect(page.getByTestId('pin-input-pickup')).toBeVisible();
    expect(errors).toEqual([]);
  });

  // C10 (2026-12-22): the jobs somebody did for others stood in their own list of errands, with the
  // customer's buttons, and their conversations opened the customer's page.
  test('a job done for somebody else is not among my errands, and its messages open the job', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests`);
    await expect(page.getByText('Pick up my order from Chicken Republic', { exact: false })).toBeVisible();
    await expect(page.locator('a[href*="/en/requests/job-p"]')).toHaveCount(0);

    await go(page, '/en/messages');
    await expect(page.getByTestId('thread-req-2')).toHaveAttribute('href', '/en/requests/req-2/chat');
    await expect(page.getByTestId('thread-job-p1')).toHaveAttribute('href', '/en/provider/jobs/job-p1/chat');

    // An old link to the customer's page of that job goes to the page that is mine.
    await page.evaluate(() =>
      (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/requests/job-p1'),
    );
    await page.waitForURL(`${base}/en/provider/jobs/job-p1`);
    await expect(page.getByTestId('job-start')).toBeVisible();
    expect(errors).toEqual([]);
  });

  // V4 (2026-12-22): a job a business handed to its worker reached no page of the worker's.
  test('a worker finds the job a business gave them, and whose money it is', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'provider-musa' })),
    );
    await page.goto(`${base}/en/provider/jobs`);
    const job = page.getByTestId('provider-job-job-w1');
    await expect(job).toContainText('Take three boxes of samples to a shop in Balogun Market.');
    await expect(job).not.toContainText('₦');
    await job.click();
    await page.waitForURL(`${base}/en/provider/jobs/job-w1`);
    await expect(page.getByTestId('job-given')).toHaveText(
      'Your business gave you this job. The payment goes to the business.',
    );
    await expect(page.getByText('₦', { exact: false })).toHaveCount(0);
    await page.getByTestId('job-start').click();
    await expect(page.getByTestId('job-arrived')).toBeVisible();
    expect(errors).toEqual([]);
  });

  // V4 (2026-12-22): the server pays the goods back to the business, and the page told its worker
  // that the money was theirs. It must not say so either while it does not know who reads it.
  test('a worker is never told that the money for the goods is theirs', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem(
        'suskii.mock.behavior',
        JSON.stringify({ currentUserId: 'provider-musa', profileUnread: true }),
      ),
    );
    await page.goto(`${base}/en/provider/jobs/job-w2`);
    const goods = page.getByTestId('float-receipt');
    await expect(page.getByTestId('job-complete')).toBeVisible();
    await expect(goods).toHaveCount(0);
    // Their profile can be read again, and the page asks for it as they come back to it.
    await page.evaluate(() => {
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'provider-musa' }));
      window.dispatchEvent(new Event('visibilitychange'));
    });
    await expect(goods).toContainText('That money goes to your business, not to you');
    await expect(goods).not.toContainText(/you are paid back|your earnings/i);
    await expect(goods.getByTestId('float-receipt-form')).toBeVisible();
    expect(errors).toEqual([]);
  });

  // V11, B18 (2026-12-22): a refused withdrawal said "Failed" and nothing else.
  test('money that did not reach its account says why, and that it is back', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'provider-musa' })),
    );
    await page.goto(`${base}/en/provider/earnings`);
    const refused = page.getByTestId('wallet-line-txn-m1');
    await expect(refused).toContainText('Withdrawal');
    await expect(refused).toContainText('Failed');
    await expect(refused).toContainText(
      'We did not send it, because the name on the payout account does not match your name. The money is back in your balance.',
    );
    await expect(refused).not.toContainText('-₦');
    await expect(page.getByTestId('wallet-line-txn-m2')).toContainText(
      'The payment did not go through. Check your payout account before you try again. The money is back in your balance.',
    );
    const paid = page.getByTestId('wallet-line-txn-m3');
    await expect(paid).toContainText('Job earnings');
    await expect(paid).not.toContainText('The money is back');
    expect(errors).toEqual([]);
  });

  // Live 2026-12-01: Accept, Counter and Decline acted on the provider's own
  // answered row and always failed with ERR_OFFER_NOT_YOUR_TURN.
  test('counter the customer back, then wait on them', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/offers');
    await page.getByTestId('offer-counter-offer-p1').click();
    await page.getByLabel('Your new price').fill('6000');
    await page.getByTestId('offer-counter-send-offer-p1').click();
    // Round 3 is the provider's row: they wait, and may only withdraw it.
    await expect(page.getByTestId('offer-withdraw-offer-p1-r3')).toBeVisible();
    await expect(page.getByTestId('my-offer-offer-p1-r3')).toContainText('Waiting for the customer');
    await expect(page.getByTestId('offer-accept-offer-p1-r3')).toHaveCount(0);
    await expect(page.getByTestId('my-offer-offer-p1')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // 2026-12-22: the offers were read once, so a customer's answer showed only when the page was
  // opened again. The mock has no customer who answers meanwhile: here the answer is the offers of
  // another person.
  test("a customer's answer shows while the page is open", async ({ page, context }) => {
    const startAs = (id: string) =>
      context.addInitScript(
        (user) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: user })),
        id,
      );
    await startAs('user-chidi');
    await page.clock.install();
    const errors = watchErrors(page);
    await page.goto(`${base}/en/provider/offers`);
    await expect(page.getByText('You have not made any offers yet.')).toBeVisible();
    await setBehavior(page, { currentUserId: 'user-ada' });
    await page.clock.runFor(16_000);
    const offer = page.getByTestId('my-offer-offer-p1');
    await expect(offer).toContainText('The customer countered with ₦5,500.00.');
    await page.clock.runFor(30_000);
    await expect(offer).toContainText('Deliver a birthday cake to Ikeja GRA before 4pm.');

    // And in the window of the open request.
    await startAs('provider-musa');
    await page.goto(`${base}/en/provider`);
    await page.getByTestId('feed-req-feed-3').click();
    await expect(page.getByTestId('offer-send')).toBeVisible();
    await setBehavior(page, { currentUserId: 'user-ada' });
    await page.clock.runFor(16_000);
    await expect(page.getByTestId('feed-my-offer')).toContainText('The customer countered with ₦5,500.00.');
    // An accepted offer stays, and nothing more is asked for.
    await page.getByTestId('offer-accept-offer-p1').click();
    await expect(page.getByTestId('feed-my-offer')).toContainText('Accepted. The customer pays next.');
    await expect(page.getByTestId('offer-send')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('tools and the business invitation', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/tools');
    await page.getByTestId('tools-goal').getByRole('button', { name: 'Save goal' }).click();
    await expect(page.getByText('Goal saved.')).toBeVisible();
    // Every withdrawal is instant (ADR-0042): no separate Instant payout card.
    await expect(page.getByTestId('tools-instant-payout')).toHaveCount(0);
    await go(page, '/en/provider/business');
    await page.getByTestId('invitation-accept-org-swift').click();
    await expect(page.getByTestId('business-summary')).toContainText('SwiftErrands Ltd');
    // A worker is not offered what the server lets only the owner or a dispatcher do.
    await expect(page.getByTestId('business-members')).toContainText('Adaeze Obi');
    await expect(page.getByTestId('business-vehicles')).toContainText('Musa Bello');
    await expect(page.getByTestId('invite-email')).toHaveCount(0);
    await expect(page.getByTestId('business-members').getByRole('button')).toHaveCount(0);
    await expect(page.getByTestId('business-vehicles').getByRole('button')).toHaveCount(0);
    await expect(page.getByTestId('business-dispatch')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // V14 (2026-12-22): the page kept only the first of several saved states, so saving anything took
  // the others away, and an approved provider was sent to verify themselves again.
  test('an approved provider opens their set-up with everything saved, and keeps it', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/onboarding');
    const states = page.getByTestId('onboarding-states');
    await expect(states).toHaveText('You serve Lagos, Ogun. Choosing another area replaces them.');
    await expect(page.getByTestId('onboarding-service-shopping')).toBeChecked();
    // The server refuses another vehicle once somebody is approved.
    await expect(page.getByTestId('onboarding-vehicle-fixed')).toContainText('Motorcycle');
    await page.getByTestId('onboarding-save').click();
    await expect(page.getByText('Saved', { exact: true })).toBeVisible();

    await go(page, '/en/provider/tools');
    await go(page, '/en/provider/onboarding');
    await expect(states).toBeVisible();
    await page.getByTestId('onboarding-state').selectOption('kano');
    await expect(states).toHaveCount(0);
    await page.getByTestId('onboarding-save').click();
    await expect(page.getByText('Saved', { exact: true })).toBeVisible();
    await go(page, '/en/provider/tools');
    await go(page, '/en/provider/onboarding');
    await expect(page.getByTestId('onboarding-state')).toHaveValue('kano');
    await expect(states).toHaveCount(0);

    // The name customers read, changed and then put back without leaving the page.
    const name = page.getByTestId('onboarding-name');
    const before = await name.inputValue();
    expect(before).not.toBe('');
    const nameInSettings = page.getByTestId('settings-name');
    await name.fill('Somebody Else');
    await page.getByTestId('onboarding-save').click();
    await expect(page.getByText('Saved', { exact: true })).toBeVisible();
    await expect(page.getByTestId('onboarding-save')).toBeEnabled();
    await name.fill(before);
    await page.getByTestId('onboarding-save').click();
    await expect(page.getByTestId('onboarding-save')).toBeDisabled();
    await expect(page.getByTestId('onboarding-save')).toBeEnabled();
    await go(page, '/en/settings');
    await expect(nameInSettings).toHaveValue(before);
    expect(errors).toEqual([]);
  });

  test('a new provider sets up once: the home then asks for the documents', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'user-chidi' })),
    );
    await page.goto(`${base}/en`);
    const reminder = page.getByTestId('home-provider-reminder').getByRole('link', { name: 'Continue' });
    await expect(reminder).toHaveAttribute('href', '/en/provider/onboarding');
    await go(page, '/en/provider/onboarding');
    await page.getByTestId('onboarding-service-shopping').check();
    await page.getByTestId('onboarding-state').selectOption('kano');
    await page.getByTestId('onboarding-save').click();
    // From onboarding the documents open with their first run "Skip for now" (2026-12-01).
    await page.waitForURL('**/en/provider/verification?firstRun=1');
    await expect(page.getByTestId('kyc-steps')).toBeVisible();
    await go(page, '/en');
    await expect(reminder).toHaveAttribute('href', '/en/provider/verification');
    expect(errors).toEqual([]);
  });

  const startAs = (page: Page, currentUserId: string) =>
    page.addInitScript(
      (behavior) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify(behavior)),
      { currentUserId },
    );
  const NO_CONNECTION = 'No connection. Check your network and try again.';

  // 2026-12-30: a provider typed the number of their ID, read that it was in review and left. Nobody can
  // check a number without the photo, so the two are one form and one tap.
  test('an ID goes out in one form and with one tap', async ({ page }) => {
    const errors = watchErrors(page);
    await startAs(page, 'user-chidi');
    await page.goto(`${base}/en/provider/verification`);
    const id = page.getByTestId('kyc-id');
    await expect(id).toContainText('Not started');
    const next = page.getByTestId('kyc-next');
    await expect(next).toHaveText('Add your ID');
    await next.click();
    // The kind comes first, and the rest speaks of it.
    await expect(page.getByTestId('id-number')).toHaveCount(0);
    await page.getByTestId('id-kind').selectOption({ label: 'National Identification Number (NIN)' });
    await expect(page.getByTestId('id-photo-hint')).toHaveText(
      'Take a clear photo of your National ID card or NIN slip.',
    );
    await page.getByTestId('id-number').fill('12345');
    await page.getByTestId('id-send').click();
    await expect(page.getByTestId('id-problem')).toHaveText([
      'A NIN has exactly 11 digits. Check the number and try again.',
      'Add a photo of your ID.',
    ]);
    await expect(page.getByTestId('id-number')).toBeFocused();

    await page.getByTestId('id-number').fill('12345678901');
    await page.getByTestId('id-photo-file').setInputFiles(ID_PHOTO);
    await expect(id.getByRole('img', { name: 'The photo you took' })).toBeVisible();
    await expect(page.getByTestId('id-photo')).toHaveText('Take it again');
    await expect(page.getByTestId('id-problem')).toHaveCount(0);
    await page.getByTestId('id-send').click();
    await expect(page.getByTestId('kyc-id-body')).toHaveText(
      'We have your ID. We tell you here and in the app when somebody has looked at it.',
    );
    await expect(id).toContainText('Pending');
    // That was all: there is nothing more to press.
    await expect(page.getByTestId('id-form')).toHaveCount(0);
    await expect(next).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('somebody whose photo is missing reads that, and sends just the photo', async ({ page }) => {
    const errors = watchErrors(page);
    await startAs(page, 'user-ife');
    await page.goto(`${base}/en`);
    await expect(page.getByTestId('home-provider-reminder')).toContainText(
      'We have your number. Only the photo of your ID is missing.',
    );
    await go(page, '/en/provider');
    const standing = page.getByTestId('provider-standing');
    await expect(standing).toContainText('Your photo is missing');
    await standing.getByRole('link', { name: 'Add your photo' }).click();
    await page.waitForURL(`${base}/en/provider/verification`);
    await page.getByTestId('kyc-next').click();
    await expect(page.getByTestId('id-kind-on-file')).toHaveText('National Identification Number (NIN)');
    await expect(page.getByTestId('id-number')).toHaveCount(0);
    await page.getByTestId('id-photo-file').setInputFiles(ID_PHOTO);
    await page.getByTestId('id-send').click();
    await expect(page.getByTestId('kyc-id')).toContainText('Pending');
    await go(page, '/en');
    await expect(page.getByTestId('home-provider-reminder')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // A person who is not told why sends the same photo again.
  test('a refused photo of an ID says why, and the number stays', async ({ page }) => {
    const errors = watchErrors(page);
    await startAs(page, 'user-keza');
    await page.goto(`${base}/en/provider/verification`);
    const id = page.getByTestId('kyc-id');
    await expect(id).toContainText('Rejected');
    await expect(page.getByTestId('kyc-id-body')).toHaveText('We could not read your document. Upload a clearer photo.');
    await expect(page.getByTestId('kyc-next')).toHaveText('Send again');
    await page.getByTestId('kyc-next').click();
    await expect(id).toContainText('Only your photo was not accepted. We keep the number you sent.');
    await expect(page.getByTestId('id-number')).toHaveCount(0);
    await page.getByTestId('id-photo-file').setInputFiles(ID_PHOTO);
    await page.getByTestId('id-send').click();
    await expect(id).toContainText('Pending');
    await expect(id).not.toContainText('We could not read your document');
    expect(errors).toEqual([]);
  });

  // On a weak connection the second press sent a second copy, and the server refused that for good
  // although it had the first. And a first form that came late took the place of a corrected one.
  test('an ID whose answer got lost is corrected and sent again', async ({ page }) => {
    const errors = watchErrors(page);
    await startAs(page, 'user-chidi');
    await page.goto(`${base}/en/provider/verification`);
    await page.getByTestId('kyc-next').click();
    await page.getByTestId('id-kind').selectOption('passport');
    // A passport of another country.
    await expect(page.getByTestId('id-issued-by')).toHaveText('Issued by: Nigeria');
    await page.getByTestId('id-country-change').click();
    await page.getByTestId('id-country-search').fill('ghana');
    await page.getByTestId('id-countries').getByRole('button', { name: 'Ghana' }).click();
    await expect(page.getByTestId('id-issued-by')).toHaveText('Issued by: Ghana');
    await page.getByTestId('id-number').fill('B12345678');
    await page.getByTestId('id-photo-file').setInputFiles(ID_PHOTO);
    await expect(page.getByTestId('id-picture')).toBeVisible();

    await setBehavior(page, { currentUserId: 'user-chidi', answersLost: true });
    await page.getByTestId('id-send').click();
    await expect(page.getByTestId('id-failure')).toHaveText(NO_CONNECTION);
    // Nothing that was typed or taken is gone.
    await expect(page.getByTestId('id-number')).toHaveValue('B12345678');
    await expect(page.getByTestId('id-picture')).toBeVisible();
    await setBehavior(page, { currentUserId: 'user-chidi' });
    await page.getByTestId('id-number').fill('B12345679');
    await page.getByTestId('id-send').click();
    await expect(page.getByTestId('kyc-id')).toContainText('Pending');
    await expect(page.getByTestId('id-form')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // 2026-12-23, on staging: customers read "You're negotiating with ." A sign-up with an email never
  // asks for a name, and an offer stood on the board without one.
  test('somebody who works on their own sets up with the name customers see', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'user-chidi' })),
    );
    await page.goto(`${base}/en/provider/onboarding`);
    const name = page.getByTestId('onboarding-name');
    // A business is known by its own name.
    await page.getByRole('radio', { name: 'As a business' }).check();
    await expect(name).toHaveCount(0);
    await page.getByRole('radio', { name: 'On my own' }).check();
    await expect(name).toHaveValue('Chidi Eze');
    await page.getByTestId('onboarding-service-shopping').check();
    await page.getByTestId('onboarding-state').selectOption('kano');
    await name.fill('  ');
    await expect(page.getByTestId('onboarding-save')).toBeDisabled();
    await name.fill('Chidi Emeka Eze');
    await page.getByTestId('onboarding-save').click();
    await page.waitForURL('**/en/provider/verification?firstRun=1');
    await go(page, '/en/settings');
    await expect(page.getByTestId('settings-name')).toHaveValue('Chidi Emeka Eze');
    expect(errors).toEqual([]);
  });

  // V9 (2026-12-22): without a position the server looks for jobs around the centre of the first
  // area somebody chose, and nothing said so.
  test('a provider without a position reads where their jobs are looked for', async ({ page, context }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider');
    const note = page.getByTestId('provider-location-note');
    const state = page.getByTestId('provider-online-state');
    const toggle = page.getByTestId('provider-online-toggle');
    if ((await state.textContent()) === "You're online") {
      await toggle.click();
    }
    await expect(state).toHaveText("You're offline");
    await expect(note).toHaveText(
      'We keep no location while you are offline, so you only hear about jobs near the centre of Lagos.',
    );
    // Nobody has allowed this browser to say where it is.
    await toggle.click();
    await expect(note).toHaveText(
      'Location is off, so you only hear about jobs near the centre of Lagos. Allow location for this site in your browser settings.',
    );
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.4531, longitude: 3.3958 });
    await toggle.click();
    await toggle.click();
    await expect(state).toHaveText("You're online");
    await expect(note).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // V15 (2026-12-22): both sides were sent to support, which cannot give out a PIN.
  test('after five wrong PINs the provider reads the way out', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/jobs/job-p2');
    const form = page.getByTestId('pin-pickup');
    for (const [pin, answer] of [
      ['111111', 'Wrong PIN. 4 tries left.'],
      ['222222', 'Wrong PIN. 3 tries left.'],
      ['333333', 'Wrong PIN. 2 tries left.'],
      ['444444', 'Wrong PIN. 1 try left.'],
      ['555555', 'Too many wrong tries. Ask the customer to open this job and show you a new PIN. Then you can try again.'],
    ] as const) {
      await page.getByTestId('pin-input-pickup').fill(pin);
      await page.getByTestId('pin-verify-pickup').click();
      await expect(form.getByText(answer)).toBeVisible();
    }
    expect(errors).toEqual([]);
  });

  // C16 (2026-12-22): an invitation by phone was matched to a number nobody signs in with, so it
  // never arrived, and the owner read "Invitation sent."
  test('a business owner invites somebody by email, and can take it back', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/business');
    for (const [field, value] of [
      ['legalName', 'Obi Errands Ltd'],
      ['registrationNumber', 'RC 445566'],
      ['addressLine', '12 Admiralty Way'],
      ['city', 'Lekki'],
      ['stateRegion', 'Lagos'],
      ['contactEmail', 'office@example.com'],
      ['contactPhone', '+2348000000001'],
    ]) {
      await page.getByTestId(`business-register-${field}`).fill(value);
    }
    await page.getByTestId('business-register-businessType').selectOption({ index: 1 });
    await page.getByTestId('business-register-submit').click();
    await expect(page.getByTestId('business-summary')).toContainText('Obi Errands Ltd');

    const team = page.getByTestId('business-members');
    await expect(page.getByTestId('invite-send')).toBeDisabled();
    await page.getByTestId('invite-email').fill('chidi@example.com');
    await page.getByTestId('invite-send').click();
    await expect(team).toContainText('Invitation saved. Let them know, so they can accept it.');
    await expect(team).toContainText("We don't send an email.");
    await expect(team.getByRole('listitem').filter({ hasText: 'c***@e***.com' })).toContainText('Invited');
    await expect(page.getByTestId('invite-email')).toHaveValue('');
    await team.getByRole('button', { name: 'Take back' }).click();
    await expect(page.getByRole('dialog')).toContainText('They can no longer use it to join the business.');
    await page.getByTestId('member-remove-confirm').click();
    await expect(team).toContainText('Invitation taken back.');
    await expect(team).not.toContainText('c***@e***.com');
    expect(errors).toEqual([]);
  });

  // 2026-10-24 (part 6): the account header the owner asked for, after the sportsbook panels.
  test('the dashboard header hides the balance until asked, then pays out', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider');
    await expect(page.getByTestId('dashboard-account-label')).toHaveText('80*******8');
    await expect(page.getByTestId('dashboard-tier')).toHaveText('Trust tier: III · Trusted');
    await expect(page.getByTestId('dashboard-balance')).toHaveText('NGN *****');
    await page.getByTestId('dashboard-toggle-balance').click();
    await expect(page.getByTestId('dashboard-balance')).toHaveText(/^₦[\d,]+\.\d{2}$/);
    await page.getByTestId('dashboard-withdraw').click();
    await expect(page.getByRole('dialog')).toContainText('Withdraw funds');
    await page.keyboard.press('Escape');
    // One way out (ADR-0042): Withdraw is instant, so there is no separate Instant payout.
    await expect(page.getByTestId('dashboard-instant-payout')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // 2026-12-22: a withdrawal on its way could be made again, by changing the amount or by closing
  // the sheet, which forgot what it had sent.
  test('a withdrawal on its way keeps its amount', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider');
    await page.getByTestId('dashboard-withdraw').click();
    const sheet = page.getByRole('dialog');
    await setBehavior(page, { latencyMs: 1500 });
    await sheet.getByRole('textbox').pressSequentially('5000');
    await sheet.getByRole('button', { name: 'Request withdrawal' }).click();
    await expect(sheet.getByRole('textbox')).toBeDisabled();
    await expect(sheet.getByRole('button', { name: 'Loading…' })).toBeDisabled();
    await expect(sheet).toContainText('Withdrawal requested.', { timeout: 15_000 });
    expect(errors).toEqual([]);
  });

  test('a withdrawal is still that one when the sheet is closed and opened again', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider');
    const withdraw = page.getByTestId('dashboard-withdraw');
    const sheet = page.getByRole('dialog');
    await withdraw.click();
    await setBehavior(page, { latencyMs: 4000 });
    await sheet.getByRole('textbox').pressSequentially('5000');
    // Closed in the moment it is sent, before the page is drawn again, and once more after that.
    await sheet.getByRole('button', { name: 'Request withdrawal' }).evaluate((button: HTMLButtonElement) => {
      button.click();
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
    });
    await expect(sheet).toHaveCount(0);
    await withdraw.click();
    await expect(sheet.getByRole('textbox')).toHaveValue('5000.00');
    await expect(sheet.getByRole('button', { name: 'Loading…' })).toBeDisabled();
    await page.keyboard.press('Escape');
    await expect(sheet).toHaveCount(0);
    await withdraw.click();
    await expect(sheet.getByRole('textbox')).toHaveValue('5000.00');
    await expect(sheet).toContainText('Withdrawal requested.', { timeout: 15_000 });
    // Told once: the next one starts from nothing.
    await page.keyboard.press('Escape');
    await withdraw.click();
    await expect(sheet.getByRole('textbox')).toHaveValue('');
    await page.keyboard.press('Escape');
    await setBehavior(page, {});
    await go(page, '/en/wallet');
    await expect(page.getByText('Withdrawal', { exact: true })).toHaveCount(1);
    expect(errors).toEqual([]);
  });

  test('a withdrawal whose answer never came is not made twice', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider');
    const withdraw = page.getByTestId('dashboard-withdraw');
    const sheet = page.getByRole('dialog');
    const request = async () => {
      await withdraw.click();
      await sheet.getByRole('textbox').pressSequentially('5000');
      await sheet.getByRole('button', { name: 'Request withdrawal' }).click();
    };
    await setBehavior(page, { answersLost: true });
    await request();
    await expect(sheet.getByRole('alert')).toHaveText('No connection. Check your network and try again.');
    await sheet.getByRole('button', { name: 'Cancel' }).click();
    await setBehavior(page, {});
    await request();
    await expect(sheet).toContainText('Withdrawal requested.');
    await page.keyboard.press('Escape');
    await go(page, '/en/wallet');
    await expect(page.getByText('Withdrawal', { exact: true })).toHaveCount(1);
    expect(errors).toEqual([]);
  });

  // 2026-12-23: the first one was forgotten when the page was left, and nothing showed that it had
  // been made.
  test('a withdrawal whose answer never came shows, and stays that one on another page', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/wallet');
    const sheet = page.getByRole('dialog');
    const made = page.getByText('Withdrawal', { exact: true });
    const request = async () => {
      await sheet.getByRole('textbox').pressSequentially('5000');
      await sheet.getByRole('button', { name: 'Request withdrawal' }).click();
    };
    await page.getByRole('main').getByRole('button', { name: 'Withdraw', exact: true }).click();
    await setBehavior(page, { answersLost: true });
    await request();
    await expect(sheet.getByRole('alert')).toHaveText('No connection. Check your network and try again.');
    await setBehavior(page, {});
    await sheet.getByRole('button', { name: 'Cancel' }).click();
    await expect(made).toHaveCount(1);
    await go(page, '/en/provider');
    await page.getByTestId('dashboard-withdraw').click();
    await request();
    await expect(sheet).toContainText('Withdrawal requested.');
    await page.keyboard.press('Escape');
    await go(page, '/en/wallet');
    await expect(made).toHaveCount(1);
    expect(errors).toEqual([]);
  });

  // The server ties the first one to the account it went to, and refuses the same key for another.
  test('after a new payout account the same amount is refused once, then sent', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/wallet');
    const sheet = page.getByRole('dialog');
    const withdraw = page.getByRole('main').getByRole('button', { name: 'Withdraw', exact: true });
    const send = sheet.getByRole('button', { name: 'Request withdrawal' });
    await withdraw.click();
    await sheet.getByRole('textbox').pressSequentially('5000');
    await setBehavior(page, { answersLost: true });
    await send.click();
    await expect(sheet.getByRole('alert')).toHaveText('No connection. Check your network and try again.');
    await setBehavior(page, {});
    await sheet.getByRole('button', { name: 'Cancel' }).click();
    await go(page, '/en/wallet/payout-accounts');
    await page.getByTestId('payout-add').click();
    await page.getByLabel('Account number').fill('0123456780');
    await page.getByLabel('Name on the account').fill('Adaeze Obi');
    await page.getByTestId('payout-save').click();
    // The first bank of the list used to be saved for whoever overlooked the box.
    await expect(page.locator('form').getByText('Choose your bank').last()).toBeVisible();
    await expect(page.getByText("Account added. We're checking it now.")).toHaveCount(0);
    await page.getByTestId('payout-institution').selectOption({ label: 'GTBank' });
    await page.getByTestId('payout-save').click();
    await expect(page.getByText("Account added. We're checking it now.")).toBeVisible();
    // The mock checks a new account in three seconds.
    await page.waitForTimeout(3500);
    await go(page, '/en/wallet');
    await withdraw.click();
    await sheet.getByRole('textbox').pressSequentially('5000');
    await send.click();
    await expect(sheet.getByRole('alert')).toHaveText('Something changed. Please check and try again.');
    await send.click();
    await expect(sheet).toContainText('Withdrawal requested.');
    expect(errors).toEqual([]);
  });

  // 2026-12-08: withdrawals go to the default account, and adding an account makes the new,
  // unchecked one the default. The sheet warned only when no account at all was verified, so it
  // stayed silent here and the server refused. The mock checks a new account in three seconds.
  test('a new default payout account is checked before a withdrawal can use it', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/wallet/payout-accounts');
    await page.getByTestId('payout-add').click();
    await page.getByTestId('payout-institution').selectOption({ label: 'GTBank' });
    await page.getByLabel('Account number').fill('0123456780');
    await page.getByLabel('Name on the account').fill('Adaeze Obi');
    await page.getByTestId('payout-save').click();
    await expect(page.getByText("Account added. We're checking it now.")).toBeVisible();
    await go(page, '/en/provider');
    await page.getByTestId('dashboard-withdraw').click();
    await expect(page.getByRole('dialog')).toContainText(
      "Withdrawals go to your default payout account, and it isn't verified yet.",
    );
    await expect(page.getByTestId('withdraw-payout-accounts')).toBeVisible();
    expect(errors).toEqual([]);
  });

  // D4 (2026-12-15): goods are paid for in the app only. A shopping job's provider says what the
  // goods cost, with the receipt photo, before the job can be marked complete; job-p2 carries a
  // N15,000 item float.
  test('a shopping job files its goods receipt before it is marked complete', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/jobs/job-p2');
    await page.getByTestId('pin-input-pickup').fill('428135');
    await page.getByTestId('pin-verify-pickup').click();
    await expect(page.getByTestId('float-receipt-form')).toBeVisible();
    await page.getByTestId('job-complete').click();
    await expect(
      page.getByRole('alert').filter({ hasText: 'Send the receipt for the goods before you mark the job complete.' }),
    ).toBeVisible();
    await page.getByLabel('Amount spent on goods').fill('12000');
    await page.getByTestId('float-receipt-submit').click();
    await expect(page.getByText('Add a photo of the receipt.')).toBeVisible();
    await page
      .getByTestId('float-receipt-photo-input')
      .setInputFiles({ name: 'receipt.jpg', mimeType: 'image/jpeg', buffer: Buffer.from([0xff, 0xd8, 0xff, 0xd9]) });
    await page.getByTestId('float-receipt-submit').click();
    await expect(page.getByText('Receipt sent. The customer is asked to approve it.')).toBeVisible();
    await expect(page.getByText('Receipt sent: ₦12,000.00. Waiting for the customer to approve it.')).toBeVisible();
    await expect(page.getByText('Send the receipt for the goods before you mark the job complete.')).toHaveCount(0);
    await page.getByTestId('job-complete').click();
    await expect(page.getByText('Waiting for the customer to confirm the job is done.')).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('goods that cost more than the float ask the customer for the difference', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/jobs/job-p2');
    await page.getByTestId('pin-input-pickup').fill('428135');
    await page.getByTestId('pin-verify-pickup').click();
    await page.getByLabel('Amount spent on goods').fill('18000');
    await page
      .getByTestId('float-receipt-photo-input')
      .setInputFiles({ name: 'receipt.jpg', mimeType: 'image/jpeg', buffer: Buffer.from([0xff, 0xd8, 0xff, 0xd9]) });
    await expect(page.getByTestId('float-receipt-submit')).toHaveCount(0);
    await page.getByTestId('float-topup-request').click();
    await expect(page.getByText('Request sent. The customer is asked to approve the extra.')).toBeVisible();
    await expect(page.getByTestId('float-receipt-status')).toContainText('You asked the customer for ₦3,000.00 more.');
    await expect(page.getByTestId('float-receipt-form')).toHaveCount(0);
    await page.getByTestId('job-complete').click();
    await expect(page.getByText('Waiting for the customer to confirm the job is done.')).toBeVisible();
    expect(errors).toEqual([]);
  });

  /** Another person at the same browser. The mock keeps its data until the page is loaded again. */
  async function signInAs(page: Page, currentUserId: string, behavior: object = {}) {
    // The mock's errand pages follow the new person at once, and lead them to their own side of it.
    await go(page, '/en');
    await page.evaluate(
      (value) => window.localStorage.setItem('suskii.mock.behavior', value),
      JSON.stringify({ currentUserId, ...behavior }),
    );
    await page.getByRole('banner').getByRole('button', { name: 'Sign out' }).click();
    await expect(page.getByRole('banner').getByRole('link', { name: 'Sign in' })).toBeVisible();
    await go(page, '/en/auth');
    await page.getByTestId('auth-google').click();
    await page.waitForURL((url) => !url.pathname.endsWith('/auth'));
  }

  // 2026-12-22: nothing led a provider to a dispute, so their 48 hours to answer passed unseen.
  test('a dispute is on the job, says until when to answer, and opens', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    // The mock decides a dispute after five seconds unless told to wait.
    await signInAs(page, 'user-chidi', { disputeResolveDelayMs: 600_000 });
    await go(page, '/en/requests/job-p2');
    await page.getByRole('button', { name: 'Open a dispute' }).click();
    await page.getByRole('button', { name: 'Submit dispute' }).click();
    await page.waitForURL(/\/en\/disputes\/disp-/);

    await signInAs(page, 'user-ada');
    await go(page, '/en/provider/jobs/job-p2');
    const dispute = page.getByTestId('request-dispute-card');
    await expect(dispute).toContainText('This job is in dispute. Payment waits for the decision.');
    await expect(dispute).toContainText('You can add evidence until');
    await dispute.click();
    await page.waitForURL(/\/en\/disputes\/disp-/);
    await expect(page.getByText('Opened by the other side')).toBeVisible();
    await expect(page.getByRole('button', { name: 'Add a photo' })).toBeVisible();
    expect(errors).toEqual([]);
  });

  // 2026-12-22: the server closes an errand to its provider until the customer has paid, so an
  // accepted offer led to a page that loaded for ever. And no offer said what it was for.
  test('an accepted offer says what it is for, and that the customer pays next', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/offers');
    const offer = page.getByTestId('my-offer-offer-p1');
    await expect(offer).toContainText('Deliver a birthday cake to Ikeja GRA before 4pm.');
    await expect(offer).toContainText('Urgency: Standard');
    await page.getByTestId('offer-accept-offer-p1').click();
    const waits = 'Accepted. The customer pays next. You see the address as soon as they have paid.';
    await expect(offer).toContainText(waits);
    await expect(page.getByTestId('my-offers').getByText('birthday cake')).toHaveCount(1);
    await offer.getByRole('link', { name: 'Open job' }).click();
    await page.waitForURL(`${base}/en/provider/jobs/req-feed-3`);
    const job = page.getByTestId('job-unpaid');
    await expect(job).toContainText(waits);
    await expect(job).toContainText('₦5,500.00');
    await expect(page.getByText('Ikoyi')).toHaveCount(0);
    await go(page, '/en/provider/jobs');
    await expect(page.getByTestId('provider-job-req-feed-3')).toContainText(waits);

    await signInAs(page, 'user-chidi');
    await go(page, '/en/requests/req-feed-3');
    await page.getByRole('button', { name: 'Cancel request' }).click();
    await page.getByRole('dialog').getByRole('button', { name: 'Yes, cancel it' }).click();
    await expect(page.getByRole('dialog')).toHaveCount(0);

    await signInAs(page, 'user-ada');
    await go(page, '/en/provider/jobs');
    await expect(page.getByTestId('provider-job-job-p1')).toBeVisible();
    await expect(page.getByTestId('provider-job-req-feed-3')).toHaveCount(0);
    await go(page, '/en/provider/jobs/req-feed-3');
    await expect(job).toContainText('This errand is not going ahead, so there is nothing left for you to do.');
    expect(errors).toEqual([]);
  });

  test('a provider can dispute goods the customer would not pay for, once the job is done', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/jobs/job-p2');
    await page.getByTestId('pin-input-pickup').fill('428135');
    await page.getByTestId('pin-verify-pickup').click();
    await page.getByLabel('Amount spent on goods').fill('18000');
    await page
      .getByTestId('float-receipt-photo-input')
      .setInputFiles({ name: 'receipt.jpg', mimeType: 'image/jpeg', buffer: Buffer.from([0xff, 0xd8, 0xff, 0xd9]) });
    await page.getByTestId('float-topup-request').click();
    await expect(page.getByText('Request sent. The customer is asked to approve the extra.')).toBeVisible();
    await page.getByTestId('job-complete').click();
    await expect(page.getByText('Waiting for the customer to confirm the job is done.')).toBeVisible();
    // Nothing to argue about while the customer may still pay.
    await expect(page.getByRole('button', { name: 'Open a dispute' })).toHaveCount(0);

    await signInAs(page, 'user-chidi');
    await go(page, '/en/requests/job-p2');
    await page.getByTestId('float-topup-decline').click();
    await page.getByTestId('float-topup-decline-confirm').click();
    await expect(page.getByTestId('float-topup-status')).toContainText('You declined the extra ₦3,000.00.');

    await signInAs(page, 'user-ada');
    await go(page, '/en/provider/jobs/job-p2');
    await expect(page.getByTestId('float-receipt-status').first()).toContainText(
      'the rest can only be recovered through a dispute',
    );
    await page.getByRole('button', { name: 'Open a dispute' }).click();
    await page.getByRole('dialog').getByLabel('Something else').check();
    await page.getByRole('button', { name: 'Submit dispute' }).click();
    await page.waitForURL(/\/en\/disputes\/disp-/);
    await expect(page.getByText('Opened by you')).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('a top-up above the limit is explained before anything is sent', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/provider/jobs/job-p2');
    await page.getByTestId('pin-input-pickup').fill('428135');
    await page.getByTestId('pin-verify-pickup').click();
    // N15,000 float, and the mock's float_top_up_max_bps is 100%: N16,000 more is too much.
    await page.getByLabel('Amount spent on goods').fill('31000');
    await expect(page.getByTestId('float-topup-hint')).toContainText(
      'That is ₦16,000.00 more than the item float, and a top-up can cover at most ₦15,000.00.',
    );
    await expect(page.getByTestId('float-topup-request')).toBeDisabled();
    await page.getByLabel('Amount spent on goods').fill('30000');
    await expect(page.getByTestId('float-topup-request')).toBeEnabled();
    expect(errors).toEqual([]);
  });
});

// D4 (2026-12-15): the customer approves the goods receipt, and approves and pays (or declines) a
// request for more when the goods cost more than the float. req-9 has a receipt of N17,500
// against a N20,000 float; req-10 asks for N2,500 above a N10,000 float.
test.describe('customer: goods money', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  async function signIn(page: Page) {
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
  }

  async function push(page: Page, path: string) {
    await page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
    await page.waitForURL(`**${path}`);
  }

  test('approve the goods receipt, and the unspent float comes back', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await push(page, '/en/requests/req-9');
    const card = page.getByTestId('float-card');
    await expect(card.getByTestId('float-line-spent')).toContainText('₦17,500.00');
    await expect(card.getByTestId('float-line-unused')).toContainText('₦2,500.00');
    await card.getByTestId('float-receipt-approve').click();
    await card.getByTestId('float-receipt-approve-confirm').click();
    await expect(card.getByTestId('float-receipt-approved')).toHaveText(
      'Receipt approved: ₦17,500.00 went to the provider for the goods, and ₦2,500.00 is refunded to you.',
    );
    await expect(card.getByTestId('float-receipt-approve')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('approve the extra for goods and pay it on the payment page', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await push(page, '/en/requests/req-10');
    const card = page.getByTestId('float-card');
    await expect(card).toContainText(
      'The receipt comes to ₦12,500.00, which is ₦2,500.00 more than the ₦10,000.00 item float.',
    );
    await card.getByTestId('float-topup-approve').click();
    await card.getByTestId('float-topup-pay').click();
    await page.waitForURL(`${base}/en/requests/req-10/pay`);
    // The mock gateway confirms the payment a few seconds after it is created.
    await expect(page.getByTestId('pay-topup-paid')).toBeVisible({ timeout: 15_000 });
    await expect(page.getByTestId('pay-topup-line-total')).toContainText('₦2,500.00');
    expect(errors).toEqual([]);
  });

  test('decline the extra for goods', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await push(page, '/en/requests/req-10');
    const card = page.getByTestId('float-card');
    await card.getByTestId('float-topup-decline').click();
    await card.getByTestId('float-topup-decline-confirm').click();
    await expect(card.getByTestId('float-topup-status')).toHaveText(
      'You declined the extra ₦2,500.00. The provider is paid back the item float and may open a dispute for the rest.',
    );
    // The receipt now stands at the float, for the customer to approve.
    await expect(card.getByTestId('float-line-spent')).toContainText('₦10,000.00');
    await expect(card.getByTestId('float-receipt-approve')).toBeVisible();
    expect(errors).toEqual([]);
  });
});

// C14 (2026-12-22): the page asked for the money to be released and showed nothing of what the
// provider had added as proof. The mock has no storage, so each proof is its label and time.
test.describe("customer: the provider's proof", () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('is on the page, above the button that releases the money, and stays after it', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-11`);
    const proof = page.getByTestId('request-proofs');
    await expect(proof.getByRole('listitem')).toHaveText([
      /^Photo.*Photo · received \d+ .+/,
      /^Receipt.*Receipt · received \d+ .+/,
    ]);
    const confirm = page.getByRole('button', { name: 'Confirm completion' });
    const [shown, button] = [await proof.boundingBox(), await confirm.boundingBox()];
    expect(shown!.y + shown!.height).toBeLessThanOrEqual(button!.y);
    await confirm.click();
    await page.getByRole('button', { name: 'Yes, the job is done' }).click();
    await expect(page.locator('#rate-job')).toBeVisible();
    await expect(proof.getByRole('listitem')).toHaveCount(2);
    expect(errors).toEqual([]);
  });

  test('says so when there is none, and when it could not be loaded', async ({ page }) => {
    await page.goto(`${base}/en/requests/req-4`);
    await expect(page.getByTestId('request-proofs')).toContainText(
      "The provider didn't add any photos to this job.",
    );

    const errors = watchErrors(page);
    await page.clock.install();
    const set = (behavior: Record<string, unknown>) =>
      page.evaluate((b) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify(b)), behavior);
    await set({ latencyMs: 20_000 });
    await page.goto(`${base}/en/requests/req-11`);
    const proof = page.getByTestId('request-proofs');
    // The connection goes while the proof is being asked for.
    await expect(proof).toContainText('Loading…');
    await set({ latencyMs: 0, offline: true });
    await expect(async () => {
      await page.clock.fastForward(20_000);
      await expect(proof.getByRole('alert')).toContainText("We couldn't load the proof.", { timeout: 500 });
    }).toPass();
    await set({ latencyMs: 0 });
    await proof.getByRole('button', { name: 'Retry' }).click();
    await expect(proof.getByRole('listitem')).toHaveCount(2);
    expect(errors).toEqual([]);
  });
});

// C13 (2026-12-22): alerts go only to the Android app, offers last 10 to 30 minutes, and the
// website said neither. It also had Email and SMS switches, and nothing sends either.
test.describe('customer: what reaches somebody with only the website', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('a posted request says that offers show there and last only minutes', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'user-chidi' })),
    );
    await page.goto(`${base}/en/requests/req-feed-1`);
    await expect(page.getByText('No offers yet')).toBeVisible();
    const note = page.getByTestId('offers-stay');
    await expect(note).toContainText('Offers show here and last only minutes, so keep this page open.');
    await expect(note.getByRole('link', { name: 'Get the app' })).toHaveAttribute(
      'href',
      /^https:\/\/play\.google\.com\/store\/apps\/details\?id=/,
    );
    expect(errors).toEqual([]);
  });

  test('settings offer no Email or SMS switch, and a list that did not load can be asked for again', async ({ page }) => {
    const errors = watchErrors(page);
    await page.clock.install();
    const set = (behavior: Record<string, unknown>) =>
      page.evaluate((b) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify(b)), behavior);
    await page.goto(`${base}/en`);
    await set({ latencyMs: 0, offline: true });
    await page.goto(`${base}/en/settings`);
    const section = page.locator('section', { has: page.getByRole('heading', { name: 'Notifications', exact: true }) });
    await expect(async () => {
      await page.clock.fastForward(10_000);
      await expect(section).toContainText('No connection. Check your network and try again.', { timeout: 500 });
    }).toPass();
    await set({ latencyMs: 0 });
    await section.getByRole('button', { name: 'Retry' }).click();
    await expect(section.getByRole('switch', { name: 'Push notifications' })).toBeVisible();
    await expect(section.getByRole('switch', { name: 'Offers and news' })).toBeVisible();
    await expect(section.getByRole('switch', { name: /email|sms/i })).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // 2026-12-22: an emptied time was kept as midnight.
  test('quiet hours are kept with both times, or not at all', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/settings`);
    const section = page.locator('section', { has: page.getByRole('heading', { name: 'Notifications', exact: true }) });
    const save = section.getByRole('button', { name: 'Save' });
    const from = section.getByLabel('From', { exact: true });
    await section.getByRole('switch', { name: 'Quiet hours' }).check();
    await expect(from).toHaveValue('22:00');
    await from.fill('');
    await expect(section.getByText('Choose both times, or turn quiet hours off.')).toBeVisible();
    await expect(save).toBeDisabled();
    await expect(section.getByLabel('To', { exact: true })).toHaveValue('07:00');
    await from.fill('21:30');
    await save.click();
    await expect(save).toBeEnabled();
    const push = (path: string) =>
      page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
    await push('/en/support');
    await page.waitForURL(`${base}/en/support`);
    await push('/en/settings');
    await expect(from).toHaveValue('21:30');
    expect(errors).toEqual([]);
  });
});

// 2026-12-22: a tick for an invoice, a week of working hours and a voice button. Nothing read the
// first two, and the third could only say "not available yet".
test('customer: nothing asks for what Suskii does not act on', async ({ page }) => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const errors = watchErrors(page);
  await page.addInitScript(() =>
    window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'user-chidi' })),
  );
  await page.goto(`${base}/en/requests/new`);
  await page.getByTestId('new-request-account-business').click();
  const business = page.getByTestId('new-request-business');
  await expect(business.getByTestId('new-request-business-org')).toContainText('Marina Supplies Ltd');
  await expect(business.getByTestId('new-request-business-po')).toBeVisible();
  await expect(business).not.toContainText(/invoice/i);

  await page.goto(`${base}/en/provider/tools`);
  await expect(page.getByTestId('tools-goal')).toBeVisible();
  await expect(page.getByText('Your hours')).toHaveCount(0);

  await page.goto(`${base}/en/concierge`);
  await expect(page.getByRole('button', { name: 'Send' })).toBeVisible();
  await expect(page.getByRole('button', { name: /voice/i })).toHaveCount(0);
  expect(errors).toEqual([]);
});

// C18 (2026-12-22): the server gives out a handover PIN from the assignment to the end of the work.
// The card stood on the page before and after that, where it could only answer with an error.
test('customer: the handover PIN is offered only while there is one', async ({ page }) => {
  const errors = watchErrors(page);
  const reveal = page.getByRole('button', { name: 'Show PIN' });
  // Agreed, paid but nobody assigned yet, and marked done.
  for (const id of ['req-7', 'req-8', 'req-11']) {
    await page.goto(`http://127.0.0.1:${apps.customer.port}/en/requests/${id}`);
    await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
    await expect(reveal).toHaveCount(0);
  }
  await page.goto(`http://127.0.0.1:${apps.customer.port}/en/requests/req-2`);
  // Under way: the pickup PIN has done its work, the delivery one is still to come. V15: asking
  // again gives another PIN, which is the way out after too many wrong tries.
  await expect(page.getByTestId('handover-pin-pickup')).toHaveCount(0);
  await reveal.click();
  const delivery = page.getByTestId('handover-pin-delivery');
  await expect(delivery).toContainText('428135');
  await delivery.getByRole('button', { name: 'New PIN' }).click();
  await expect(delivery).not.toContainText('428135');
  await expect(delivery).toContainText(/\d{6}/);

  // The server replaces the PIN before it answers. With the answer lost, the page must not go on
  // showing one that no longer works.
  await page.evaluate(() => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ offline: true })));
  await delivery.getByRole('button', { name: 'New PIN' }).click();
  await expect(page.getByText('The PIN you had may no longer work.')).toBeVisible();
  await expect(delivery).not.toContainText(/\d{6}/);
  await page.evaluate(() => window.localStorage.removeItem('suskii.mock.behavior'));
  await delivery.getByRole('button', { name: 'Show PIN' }).click();
  await expect(delivery).toContainText(/\d{6}/);
  await expect(page.getByText('The PIN you had may no longer work.')).toHaveCount(0);
  expect(errors).toEqual([]);
});

// B16 (2026-12-22): of two messages in a row the second did not show until the page was loaded
// again, so it was sent twice, and a closed ticket still had a box to answer in.
test.describe('customer: a support ticket', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('shows each message as it is sent, and takes none once closed', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ supportTriageDelayMs: 3_600_000 })),
    );
    await page.goto(`${base}/en/support/ticket-1`);
    const box = page.getByLabel('Write a reply');
    for (const text of ['One more thing.', 'It was on Monday.']) {
      await box.fill(text);
      await page.getByRole('button', { name: 'Send', exact: true }).click();
      await expect(page.getByText(text, { exact: true })).toBeVisible();
      await expect(box).toHaveValue('');
    }

    await page.goto(`${base}/en/support/ticket-2`);
    await expect(page.getByTestId('ticket-closed')).toHaveText(
      'This support ticket is closed. Open a new one if you still need help.',
    );
    await expect(box).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // C1: the subject is sent as it is typed, and the server takes 120 characters of it.
  test('takes a subject of 120 characters and no more', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/support`);
    await page.getByRole('button', { name: 'New ticket' }).click();
    const subject = page.getByLabel('Subject');
    await subject.click();
    await page.keyboard.insertText('n'.repeat(121));
    await expect(subject).toHaveValue('n'.repeat(120));
    await page.getByLabel('Tell us what happened').fill('They waited at the back gate.');
    await page.getByRole('button', { name: 'Create ticket' }).click();
    await expect(page.getByRole('heading', { name: 'n'.repeat(120) })).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('is there as soon as it is opened', async ({ page }) => {
    const errors = watchErrors(page);
    await page.clock.install();
    await page.goto(`${base}/en/support`);
    await page.getByRole('button', { name: 'New ticket' }).click();
    await page.getByLabel('Subject').fill('The provider went to the wrong gate');
    await page.getByLabel('Tell us what happened').fill('They waited at the back gate.');
    // The page's next look at the list takes a minute, so only the answer can have shown this.
    await page.evaluate(() =>
      window.localStorage.setItem(
        'suskii.mock.behavior',
        JSON.stringify({ latencyMs: 60_000, supportTriageDelayMs: 3_600_000 }),
      ),
    );
    await page.getByRole('button', { name: 'Create ticket' }).click();
    await page.clock.fastForward(60_000);
    await expect(page).toHaveURL(/\/en\/support\/ticket-\d+$/);
    await expect(page.getByRole('heading', { name: 'The provider went to the wrong gate' })).toBeVisible();
    await expect(page.getByText('They waited at the back gate.', { exact: true })).toBeVisible();
    expect(errors).toEqual([]);
  });
});

// S1 (2026-12-22): a real backend refuses a visitor everything that is somebody's own, and the
// website showed that refusal as it came. The mock refuses nobody, so `visitorsSignIn` turns the
// real backend's rule on.
test.describe('customer: a visitor', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const go = async (page: Page, path: string) => {
    await page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
    await page.waitForURL(`**${path}`);
  };
  const signIn = async (page: Page) => {
    await page.waitForURL(`${base}/en/auth`);
    await page.getByTestId('auth-email').fill('ada@example.com');
    await page.getByTestId('auth-password').fill('errands2026');
    await page.getByTestId('auth-submit').click();
  };

  test.beforeEach(async ({ context }) => {
    await context.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ visitorsSignIn: true })),
    );
  });

  test('home is open, and every page about somebody asks for sign in', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en`);
    await expect(page.getByTestId('home-services')).toBeVisible();
    for (const path of [
      '/en/requests',
      '/en/requests/req-1',
      '/en/requests/req-1/pay',
      '/en/messages',
      '/en/wallet',
      '/en/support',
      '/en/concierge',
      '/en/meet',
      '/en/settings',
      '/en/address',
      '/en/provider',
      '/en/provider/onboarding',
    ]) {
      await go(page, path);
      await expect(page.getByTestId('sign-in-needed')).toBeVisible();
      await expect(page.getByRole('heading', { level: 1 })).toHaveText('Sign in to continue');
    }
    await page.getByRole('link', { name: 'Back to home' }).click();
    await page.waitForURL(`${base}/en`);
    // The provider card did nothing at all for a visitor.
    await page.getByTestId('dashboard-provider').click();
    await page.waitForURL(`${base}/en/auth`);
    expect(errors).toEqual([]);
  });

  test('signing in, with the address step on the way, ends on the page they came for', async ({ page, context }) => {
    // After the file-wide script: this browser has not been asked for an address yet.
    await context.addInitScript(() => window.localStorage.removeItem('suskii.addressPromptSeen'));
    const errors = watchErrors(page);
    await page.goto(`${base}/en/wallet`);
    await page.getByRole('link', { name: 'Sign in or create an account' }).click();
    await signIn(page);
    await page.waitForURL(`${base}/en/address`);
    await page.getByTestId('address-skip').click();
    await page.waitForURL(`${base}/en/wallet`);
    await expect(page.getByRole('heading', { name: 'Wallet', level: 1 })).toBeVisible();
    // Once back, it is over: the address step opened later from Settings leads home again.
    await go(page, '/en/address');
    await page.getByTestId('address-skip').click();
    await page.waitForURL(`${base}/en`);
    expect(errors).toEqual([]);
  });

  test("the header's Sign in comes back too, to the very same address", async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-1?from=email`);
    await expect(page.getByTestId('sign-in-needed')).toBeVisible();
    await page.getByRole('banner').getByRole('link', { name: 'Sign in' }).click();
    await signIn(page);
    await page.waitForURL(`${base}/en/requests/req-1?from=email`);
    await expect(page.getByTestId('sign-in-needed')).toHaveCount(0);
    await expect(page.getByRole('banner').getByRole('button', { name: 'Sign out' })).toBeVisible();
    expect(errors).toEqual([]);
  });

  // C5: a visitor could fill in the whole form, was then refused with the wrong reason, and found
  // the form empty after signing in.
  test('a request filled in before signing in is still there to post', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
    const errors = watchErrors(page);
    const form = '/en/requests/new?service=errands_delivery';
    await page.goto(`${base}${form}`);
    await expect(page.getByTestId('new-request-visitor')).toContainText('Sign in to post this request.');
    await expect(page.getByRole('button', { name: 'Publish request' })).toHaveCount(0);
    await page.getByLabel('What do you need done?').fill('Collect a parcel from the post office.');
    // The address search spends the allowance of an account, so it asks for one.
    await page.getByTestId('map-search').fill('Marina, Lagos');
    await page.getByTestId('map-search').press('Enter');
    await expect(page.getByTestId('map-search-note')).toHaveText('Sign in first to search for an address.');
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByTestId('map-fallback')).toContainText('Pickup point set');
    // So does the address of a pin: whether the two agree is for the visitor to say.
    await page.getByLabel('Pickup / service location').fill('Post office, Marina');
    await expect(page.getByTestId('pin-notice')).toHaveText(
      'The provider goes to the pin on the map. Check that it is at the address you typed.',
    );
    await page.getByLabel('Landmark notes (optional)').fill('Opposite the bus stop');
    await page.getByLabel('Destination (optional)').fill('12 Broad Street');
    await page.getByRole('button', { name: 'Urgent', exact: true }).click();
    await page.getByLabel('Preferred price (optional)').pressSequentially('1500');

    const expectForm = async () => {
      await expect(page.getByLabel('What do you need done?')).toHaveValue('Collect a parcel from the post office.');
      await expect(page.getByTestId('map-fallback')).toContainText('Pickup point set');
      await expect(page.getByLabel('Pickup / service location')).toHaveValue('Post office, Marina');
      await expect(page.getByLabel('Landmark notes (optional)')).toHaveValue('Opposite the bus stop');
      await expect(page.getByLabel('Destination (optional)')).toHaveValue('12 Broad Street');
      await expect(page.getByRole('button', { name: 'Urgent', exact: true })).toHaveAttribute('aria-pressed', 'true');
      await expect(page.getByLabel('Preferred price (optional)')).toHaveValue('1500.00');
    };
    await page.getByTestId('new-request-sign-in').click();
    await page.waitForURL(`${base}/en/auth`);
    // Back again without signing in loses nothing either.
    await page.goBack();
    await page.waitForURL(`${base}${form}`);
    await expectForm();
    await page.getByTestId('new-request-sign-in').click();
    await signIn(page);
    await page.waitForURL(`${base}${form}`);
    await expectForm();
    await expect(page.getByTestId('new-request-visitor')).toHaveCount(0);
    await page.getByRole('button', { name: 'Publish request' }).click();
    await page.waitForURL(/\/en\/requests\/(?!new)[^/]+$/);
    await expect(page.getByText('₦1,500.00', { exact: true })).toBeVisible();
    // Posted, so the next one starts empty.
    await go(page, form);
    await expect(page.getByLabel('What do you need done?')).toHaveValue('');
    expect(errors).toEqual([]);
  });

  // The address step on the way saves a home, which the form then has from the start. The pin that was
  // kept was said to be there. What its address is, nobody has looked up.
  test('a home saved while signing up is not where the kept pin is', async ({ page, context }) => {
    await context.addInitScript(() => window.localStorage.removeItem('suskii.addressPromptSeen'));
    const errors = watchErrors(page);
    const form = '/en/requests/new?service=errands_delivery';
    const pickup = page.getByLabel('Pickup / service location');
    await page.goto(`${base}${form}`);
    await moveTo(page, 6.455, 3.394);
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByTestId('map-fallback')).toContainText('Pickup point set');
    await pickup.fill('Post office, Marina');
    await page.getByTestId('new-request-sign-in').click();
    await signIn(page);
    await page.waitForURL(`${base}/en/address`);
    await moveTo(page, 6.4459, 3.475);
    await page.getByTestId('map-use-my-location').click();
    await page.getByTestId('address-label').fill('Plot 5, Home Street, Lekki');
    await page.getByTestId('address-save').click();
    await page.waitForURL(`${base}${form}`);
    await expect(pickup).toHaveValue('Post office, Marina');
    await expect(page.getByTestId('map-fallback')).toContainText('Pickup point set');
    await expect(page.getByTestId('pin-notice')).toHaveText(
      'The provider goes to the pin on the map. Check that it is at the address you typed.',
    );
    expect(errors).toEqual([]);
  });

  // 2026-12-22: back on the form, the amounts wait for the currency of the account. Nothing said so,
  // and the errand could be posted without them; when the currency never came, they were lost.
  const fillWithPrice = async (page: Page) => {
    await page.goto(`${base}/en/requests/new?service=errands_delivery`);
    await page.getByLabel('What do you need done?').fill('Collect a parcel from the post office.');
    await moveTo(page, 6.455, 3.394);
    await page.getByTestId('map-use-my-location').click();
    await page.getByLabel('Pickup / service location').fill('Post office, Marina');
    await page.getByLabel('Preferred price (optional)').pressSequentially('1500');
    await page.getByTestId('new-request-sign-in').click();
  };

  test('nothing is posted before the amounts are back', async ({ page }) => {
    const errors = watchErrors(page);
    await fillWithPrice(page);
    await setBehavior(page, { visitorsSignIn: true, latencyMs: 2000 });
    await signIn(page);
    const publish = page.getByRole('button', { name: 'Publish request' });
    await expect(page.getByTestId('new-request-amounts-note')).toHaveText('Putting back the amounts you typed…');
    await expect(page.getByRole('button', { name: 'Save draft' })).toBeDisabled();
    // Pressed the moment it can be.
    await publish.click();
    await page.waitForURL(/\/en\/requests\/(?!new)[^/]+$/);
    await expect(page.getByText('₦1,500.00', { exact: true })).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('amounts that could not be put back are said to be missing, and come back', async ({ page }) => {
    const errors = watchErrors(page);
    await page.clock.install();
    await fillWithPrice(page);
    await setBehavior(page, { visitorsSignIn: true, latencyMs: 2000 });
    await signIn(page);
    const note = page.getByTestId('new-request-amounts-note');
    await expect(note).toHaveText('Putting back the amounts you typed…');
    await setBehavior(page, { visitorsSignIn: true, offline: true });
    // Past the last retry.
    await page.clock.runFor(30_000);
    await expect(note).toContainText("We couldn't put back the amounts you typed.");
    await expect(page.getByLabel('Preferred price (optional)')).toHaveValue('');
    await expect(page.getByRole('button', { name: 'Publish request' })).toBeDisabled();
    await setBehavior(page, { visitorsSignIn: true });
    await note.getByRole('button', { name: 'Retry' }).click();
    await expect(page.getByLabel('Preferred price (optional)')).toHaveValue('1500.00');
    await expect(note).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Publish request' })).toBeEnabled();
    expect(errors).toEqual([]);
  });

  // 2026-12-23: with no amounts to put back nothing waited, and 1500 typed in the visitor's naira
  // was posted from an account in francs.
  test('nothing is posted in the currency a visitor was shown', async ({ page }) => {
    const errors = watchErrors(page);
    await page.clock.install();
    await page.goto(`${base}/en/requests/new?service=errands_delivery`);
    await page.getByLabel('What do you need done?').fill('Collect a parcel from the post office.');
    await moveTo(page, -1.95, 30.06);
    await page.getByTestId('map-use-my-location').click();
    await page.getByLabel('Pickup / service location').fill('Post office, Kigali');
    await page.getByTestId('new-request-sign-in').click();
    await page.waitForURL(`${base}/en/auth`);
    const keza = { visitorsSignIn: true, currentUserId: 'user-keza' };
    await setBehavior(page, { ...keza, latencyMs: 2000 });
    await signIn(page);
    const note = page.getByTestId('new-request-amounts-note');
    const price = page.getByLabel('Preferred price (optional)');
    const publish = page.getByRole('button', { name: 'Publish request' });
    await expect(note).toHaveText('Loading…');
    await setBehavior(page, { ...keza, offline: true });
    // Past the last retry.
    await page.clock.runFor(30_000);
    await expect(note).toContainText('No connection. Check your network and try again.');
    await price.pressSequentially('1500');
    await expect(publish).toBeDisabled();
    await expect(page.getByRole('button', { name: 'Save draft' })).toBeDisabled();
    await setBehavior(page, keza);
    await note.getByRole('button', { name: 'Retry' }).click();
    await expect(price.locator('..')).toContainText('RWF');
    await expect(price).toHaveValue('1500');
    await expect(note).toHaveCount(0);
    await publish.click();
    await page.waitForURL(/\/en\/requests\/(?!new)[^/]+$/);
    await expect(page.getByText('RWF 1,500', { exact: true })).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('the typed address goes before a saved home, and an amount in another currency is dropped', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/new`);
    await page.getByLabel('Pickup / service location').fill('Shop 4, Computer Village');
    const price = page.getByLabel('Preferred price (optional)');
    await price.pressSequentially('1500');
    await expect(price.locator('..')).toContainText('NGN');
    await page.getByRole('banner').getByRole('link', { name: 'Sign in' }).click();
    // The account they sign in to is Keza's, who has a home in Kigali and pays in francs.
    await page.evaluate(() =>
      window.localStorage.setItem(
        'suskii.mock.behavior',
        JSON.stringify({ visitorsSignIn: true, currentUserId: 'user-keza' }),
      ),
    );
    await signIn(page);
    await page.waitForURL(`${base}/en/requests/new`);
    await expect(price.locator('..')).toContainText('RWF');
    // Long enough for the saved home to have arrived too.
    await page.waitForTimeout(1000);
    await expect(price).toHaveValue('');
    await expect(page.getByTestId('new-request-amounts-note')).toHaveText(
      'The amounts you typed were in NGN. This account uses RWF, so type them again.',
    );
    await expect(page.getByLabel('Pickup / service location')).toHaveValue('Shop 4, Computer Village');
    // Its pin is for the customer to set: at Keza's home it would send the provider there.
    await expect(page.getByTestId('map-fallback')).toContainText('Set your pickup point');
    expect(errors).toEqual([]);
  });

  // S2: signing out cleared nothing, so on a shared computer the next person's new errand could
  // start from the last person's home address, pin and all.
  test('the next person on this browser finds nothing of the last one', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.4459, longitude: 3.475 });
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await signIn(page);
    await page.waitForURL(`${base}/en`);
    await go(page, '/en/address');
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByTestId('address-label')).toHaveValue('12 Admiralty Way, Lekki Phase 1, Lagos');
    await page.getByTestId('address-save').click();
    await page.waitForURL(`${base}/en`);
    await go(page, '/en/requests/new');
    const pickup = page.getByLabel('Pickup / service location');
    const description = page.getByLabel('What do you need done?');
    await expect(pickup).toHaveValue('12 Admiralty Way, Lekki Phase 1, Lagos');
    await description.fill('Water the plants at my place.');
    await page.getByRole('banner').getByRole('button', { name: 'Sign out' }).click();
    await page.waitForURL(`${base}/en`);

    await go(page, '/en/requests/new');
    await expect(page.getByTestId('new-request-visitor')).toBeVisible();
    await expect(description).toHaveValue('');
    await expect(pickup).toHaveValue('');
    await page.evaluate(() =>
      window.localStorage.setItem(
        'suskii.mock.behavior',
        JSON.stringify({ visitorsSignIn: true, currentUserId: 'user-keza' }),
      ),
    );
    await page.getByTestId('new-request-sign-in').click();
    await signIn(page);
    await page.waitForURL(`${base}/en/requests/new`);
    await expect(pickup).toHaveValue('14 KN 3 Avenue, Kigali');
    await expect(page.getByLabel('Preferred price (optional)').locator('..')).toContainText('RWF');
    await expect(description).toHaveValue('');
    expect(errors).toEqual([]);
  });

  test('an account that is left takes its deletion notice along', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await signIn(page);
    await page.waitForURL(`${base}/en`);
    await go(page, '/en/settings');
    await page.getByRole('button', { name: 'Delete account' }).click();
    await page.getByRole('button', { name: 'Delete my account' }).click();
    const notice = page.getByTestId('deletion-pending');
    await notice.getByRole('button', { name: 'Continue with deletion' }).click();
    await page.waitForURL(`${base}/en`);
    await expect(page.getByRole('banner').getByRole('link', { name: 'Sign in' })).toBeVisible();
    await expect(page.getByTestId('home-services')).toBeVisible();
    await expect(notice).toHaveCount(0);
    expect(errors).toEqual([]);
  });
});

// C2 (2026-12-22): the box rebuilt its text from the parsed number after every key, so in naira
// "1", "5", "0", "0" ended as something else. Typed one key at a time, as a person types; `fill`
// sets the whole text at once and never saw it.
test.describe('customer: typing an amount', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  for (const [person, currency, shown] of [
    ['user-ada', 'NGN', '₦1,500.00'],
    ['user-keza', 'RWF', 'RWF 1,500'],
  ] as const) {
    test(`${currency}: each key shows what was typed, and the request keeps the amount`, async ({ page, context }) => {
      await context.grantPermissions(['geolocation']);
      await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
      await context.addInitScript(
        (id) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: id })),
        person,
      );
      const errors = watchErrors(page);
      await page.goto(`${base}/en/requests/new`);
      const price = page.getByLabel('Preferred price (optional)');
      await expect(price).toBeVisible();
      await expect(price.locator('..')).toContainText(currency);
      for (const [key, text] of [['1', '1'], ['5', '15'], ['0', '150'], ['0', '1500']]) {
        await price.press(key);
        await expect(price).toHaveValue(text);
      }
      for (const text of ['150', '15', '1', '']) {
        await price.press('Backspace');
        await expect(price).toHaveValue(text);
      }
      await price.pressSequentially('1500');
      // Nought is no goods money at all, not a float of nothing.
      await page.getByLabel('Item float (optional)').pressSequentially('0');

      await page.getByRole('combobox', { name: 'All services available' }).selectOption({ label: 'Errands & delivery' });
      await page.getByLabel('What do you need done?').fill('Collect a parcel from the post office.');
      await page.getByTestId('map-use-my-location').click();
      await expect(page.getByText('Pickup point set')).toBeVisible();
      await page.getByLabel('Pickup / service location').fill('Post office, Marina');
      await page.getByRole('button', { name: 'Save draft' }).click();
      await page.waitForURL(/\/en\/requests\/(?!new$)[^/]+$/);
      await expect(page.getByText(shown, { exact: true })).toBeVisible();
      await expect(page.getByText('Preferred price', { exact: true })).toBeVisible();
      await expect(page.getByText('Item float', { exact: true })).toHaveCount(0);
      expect(errors).toEqual([]);
    });
  }

  test('kobo, a point typed on the way, and a pasted grouping comma', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/new`);
    const price = page.getByLabel('Preferred price (optional)');
    await price.pressSequentially('12.5');
    await expect(price).toHaveValue('12.5');
    // Naira has two decimals; a third is not taken.
    await price.pressSequentially('05');
    await expect(price).toHaveValue('12.50');
    await price.fill('₦1,500');
    await expect(price).toHaveValue('1500');
    expect(errors).toEqual([]);
  });
});

// The form sent each photo's file name as its path, so a request never had a photo anybody could
// open. Each photo now uploads when it is picked, and the stored path is what the request keeps.
test.describe('customer: request photos', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('a photo uploads when picked, and the draft keeps the stored photo', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
    await page.goto(`${base}/en/requests/new`);
    await page.getByRole('combobox', { name: 'All services available' }).selectOption({ label: 'Errands & delivery' });
    await page.getByLabel('What do you need done?').fill('Collect a parcel from the post office.');
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByText('Pickup point set')).toBeVisible();
    await page.getByLabel('Pickup / service location').fill('Post office, Marina');
    await page
      .getByTestId('new-request-photo-input')
      .setInputFiles({ name: 'parcel.jpg', mimeType: 'image/jpeg', buffer: Buffer.from([0xff, 0xd8, 0xff, 0xd9]) });
    await expect(page.getByTestId('new-request-photo-uploaded')).toContainText('parcel.jpg');
    await page.getByRole('button', { name: 'Save draft' }).click();
    await page.waitForURL(/\/en\/requests\/(?!new$)[^/]+$/);
    // A file in the customer's own folder, not the name the photo had on the device.
    await expect(page.getByTestId('request-photo-0')).toHaveText(/^file-/);
    expect(errors).toEqual([]);
  });
});

// The gateway sends the customer back to /pay/return. The pay page remembers, in this tab, which
// job it sent there; the mock gateway has no hosted page, so the test remembers it instead.
test.describe('customer: back from the payment page', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  async function push(page: Page, path: string) {
    await page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
  }

  test('a remembered payment returns to its job; one the server cannot find says so', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
    await page.evaluate(() =>
      window.sessionStorage.setItem('suskii.payReturn', JSON.stringify({ paymentId: 'pay-2', jobId: 'req-2' })),
    );
    await push(page, '/en/pay/return');
    await page.waitForURL(`${base}/en/requests/req-2/pay`);
    await expect(page.getByText('Payment received', { exact: true })).toBeVisible();
    await page.evaluate(() => window.sessionStorage.removeItem('suskii.payReturn'));
    await push(page, '/en/pay/return');
    await expect(
      page.getByText('We could not find that payment. Open your request to see where it stands.'),
    ).toBeVisible();
    await expect(page.getByRole('link', { name: 'Go to my requests' })).toBeVisible();
    expect(errors).toEqual([]);
  });
});

// B19 (2026-12-22): the number went to the server as it was typed, and the server takes only a full
// international one, so a number written the local way was refused. The example was always Nigerian.
test.describe("customer: somebody else's phone number, written the local way", () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  for (const { person, country, example, short, typed, saved } of [
    { person: 'user-ada', country: 'NG', example: 'e.g. 0801 234 5678', short: '0801 234 567', typed: '0801 234 5678', saved: '+2348012345678' },
    { person: 'user-keza', country: 'RW', example: 'e.g. 078 123 4567', short: '078 123 456', typed: '078 123 4567', saved: '+250781234567' },
  ]) {
    test(`a trusted contact in ${country}`, async ({ page, context }) => {
      await context.addInitScript(
        (id) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: id })),
        person,
      );
      const errors = watchErrors(page);
      await page.goto(`${base}/en/settings`);
      const contacts = page.locator('section', { has: page.getByTestId('trusted-contacts-note') });
      const number = contacts.getByLabel('Phone number');
      await expect(contacts.getByTestId('trusted-contact-phone-code')).toHaveValue(country);
      await expect(number).toHaveAttribute('placeholder', example);
      await contacts.getByLabel('Name').fill('Sister');
      await number.fill(short);
      await contacts.getByRole('button', { name: 'Add contact' }).click();
      await expect(contacts.getByRole('alert')).toHaveText('Enter a valid mobile number.');
      await number.fill(typed);
      await expect(contacts.getByRole('alert')).toHaveCount(0);
      await contacts.getByRole('button', { name: 'Add contact' }).click();
      await expect(contacts.getByRole('listitem').filter({ hasText: 'Sister' })).toContainText(saved);
      await expect(number).toHaveValue('');
      expect(errors).toEqual([]);
    });
  }

  test("a provider's guarantor", async ({ page, context }) => {
    await context.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'user-chidi' })),
    );
    const errors = watchErrors(page);
    await page.goto(`${base}/en/provider/verification`);
    await page.getByTestId('kyc-open-guarantor').click();
    const form = page.getByTestId('kyc-form-guarantor');
    await form.getByLabel("Guarantor's full name").fill('Bola Adeyemi');
    await form.getByLabel('Relationship').fill('Aunt');
    await form.getByLabel("Guarantor's phone").fill('0801 234');
    await page.getByTestId('kyc-save-guarantor').click();
    await expect(page.getByTestId('kyc-guarantor-phone-error')).toHaveText('Enter a valid mobile number.');
    await form.getByLabel("Guarantor's phone").fill('0801 234 5678');
    await page.getByTestId('kyc-save-guarantor').click();
    await expect(form).toHaveCount(0);
    await expect(page.getByTestId('kyc-step-guarantor')).toContainText('Pending');
    expect(errors).toEqual([]);
  });
});

// C3 (2026-12-22): the schedule box took a time that had passed, and the server's refusal said only
// "Check the details you entered". Left empty, it posted the errand for as soon as possible.
test('customer: an errand for later is sent only with a time that is still ahead', async ({ page, context }) => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  await context.grantPermissions(['geolocation']);
  await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
  const errors = watchErrors(page);
  await page.clock.install({ time: new Date('2026-12-22T09:30:00') });
  await page.goto(`${base}/en/requests/new`);
  await page.getByRole('combobox', { name: 'All services available' }).selectOption({ label: 'Errands & delivery' });
  await page.getByLabel('What do you need done?').fill('Collect a parcel from the post office.');
  await page.getByTestId('map-use-my-location').click();
  await expect(page.getByText('Pickup point set')).toBeVisible();
  await page.getByLabel('Pickup / service location').fill('Post office, Marina');

  await page.getByRole('button', { name: 'Pick date and time' }).click();
  const time = page.getByTestId('new-request-schedule');
  const draft = page.getByRole('button', { name: 'Save draft' });
  const refusal = page.locator('#schedule-error');
  await draft.click();
  await expect(refusal).toHaveText('Pick a date and time, or choose As soon as possible.');
  await expect(time).toBeFocused();
  await time.fill('2026-12-21T10:00');
  await expect(refusal).toHaveCount(0);
  await draft.click();
  await expect(refusal).toHaveText('That time has already passed. Pick a later one.');
  // Ahead when it was picked, and passed by the time the button is pressed.
  await time.fill('2026-12-22T10:00');
  await page.clock.fastForward('45:00');
  await draft.click();
  await expect(refusal).toHaveText('That time has already passed. Pick a later one.');
  await expect(page).toHaveURL(`${base}/en/requests/new`);

  await time.fill('2026-12-23T10:00');
  await draft.click();
  await page.waitForURL(/\/en\/requests\/(?!new$)[^/]+$/);
  await expect(page.getByText('23 Dec 2026, 10:00')).toBeVisible();
  expect(errors).toEqual([]);
});

// C12 (2026-12-22): every failed payment read "Your payment was declined. No money left your
// account", also to somebody whose bank transfer had left when the window closed on it.
test.describe('customer: a payment that did not go through', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  async function pay(page: Page, behavior: Record<string, unknown>, method?: string) {
    await page.addInitScript(
      (set) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify(set)),
      behavior,
    );
    await page.goto(`${base}/en/requests/req-7/pay`);
    if (method) await page.getByTestId(`pay-method-${method}`).click();
    await page.getByTestId('pay-submit').click();
  }

  // 2026-12-25: whoever chose a bank transfer and then could not make it waited half an hour for
  // another way to pay. The gateway's page can offer others, but none worth a promise beside a card.
  for (const [method, offered] of [['bank_transfer', true], ['ussd', true], ['card', false]] as const) {
    test(`open, by ${method}: ${offered ? 'it says how to pay another way' : 'it promises no other way'}`, async ({
      page,
    }) => {
      const errors = watchErrors(page);
      await pay(page, { paymentConfirmDelayMs: 24 * 3_600_000 }, method);
      await expect(page.getByTestId('pay-open-checkout')).toBeVisible();
      await expect(page.getByTestId('pay-change-method')).toHaveText(
        offered
          ? [
              'Want to pay another way? Open the checkout and tap “Change payment method”. If you have already sent the money, do not pay again.',
            ]
          : [],
      );
      expect(errors).toEqual([]);
    });
  }

  test('the window closed: it says so, and that nobody whose money has left pays twice', async ({ page }) => {
    const errors = watchErrors(page);
    await page.clock.install();
    await pay(page, { paymentConfirmDelayMs: 24 * 3_600_000 });
    await expect(page.getByText('Complete within')).toBeVisible();
    await page.clock.fastForward('16:00');
    const failed = page.getByTestId('pay-failed');
    await expect(failed.getByRole('heading')).toHaveText('The payment window has closed');
    await expect(failed).toContainText('If your bank shows the money has left, do not pay again.');
    await expect(failed.getByRole('link', { name: 'Contact support' })).toHaveAttribute('href', '/en/support');
    await expect(failed).not.toContainText(/declined|no money left/i);
    // And a new attempt is still theirs to make.
    await expect(page.getByTestId('pay-submit')).toHaveText(/^Try again/);
    expect(errors).toEqual([]);
  });

  // The gateway's page offers several ways to pay, so a card can be declined while a transfer from the
  // same page is on its way (ADR-0068).
  test('declined: it says that, and when not to pay again', async ({ page }) => {
    const errors = watchErrors(page);
    await pay(page, { failNextPayment: true, paymentConfirmDelayMs: 500 });
    const failed = page.getByTestId('pay-failed');
    await expect(failed.getByRole('heading')).toHaveText('Payment failed');
    await expect(failed).toContainText('Your payment was declined. You can try another method.');
    await expect(failed).toContainText('If your bank shows the money has left, do not pay again.');
    await expect(failed.getByRole('link', { name: 'Contact support' })).toHaveAttribute('href', '/en/support');
    await expect(failed).not.toContainText(/no money left/i);
    expect(errors).toEqual([]);
  });

  // 2027-01-01: the server sends back whole what arrives for a provider who may not work any more,
  // and takes no new payment for them.
  test('the provider may not work any more: the money is said to go back', async ({ page }) => {
    const errors = watchErrors(page);
    await pay(page, { paymentConfirmDelayMs: 4000 });
    await expect(page.getByText('Complete within')).toBeVisible();
    // Read at every use, so it counts for the payment that is open.
    await page.evaluate(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ providerMayNotWork: true })),
    );
    const back = page.getByTestId('pay-goes-back');
    await expect(back.getByRole('heading')).toHaveText('Your money is on its way back');
    await expect(back).toContainText('your payment goes back to you in full');
    await expect(back).toContainText('It goes back the way you paid.');
    await expect(back.getByRole('link', { name: 'Contact support' })).toHaveAttribute('href', '/en/support');
    await expect(page.getByTestId('pay-failed')).toHaveCount(0);
    await expect(page.getByText('You can cancel the errand at no cost and post it again.')).toBeVisible();
    await expect(page.getByTestId('pay-submit')).toBeDisabled();
    expect(errors).toEqual([]);
  });
});

// C4 (2026-12-22): the server starts a conversation with its first message, so on Supabase an
// empty chat had nothing to watch. tests/chatRepository.test.mjs holds that half; this is the page.
test.describe('customer: an empty chat', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('the first message shows at once, in the chat and under Messages', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-9/chat`);
    await expect(page.getByText('No messages yet. Say hello.')).toBeVisible();
    await page.getByLabel('Type a message').fill('Which gate will you use?');
    await page.getByRole('button', { name: 'Send' }).click();
    await expect(page.getByText('Which gate will you use?')).toBeVisible();
    await expect(page.getByText('No messages yet. Say hello.')).toHaveCount(0);
    await expect(page.getByLabel('Type a message')).toHaveValue('');
    await page.evaluate(() =>
      (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/messages'),
    );
    await page.waitForURL(`${base}/en/messages`);
    await expect(page.getByText('Which gate will you use?')).toBeVisible();
    expect(errors).toEqual([]);
  });
});

// 2026-12-22: below 1024 pixels the header had no links at all, so on a phone Messages could be
// reached only from inside an errand, and Disputes from nowhere.
test.describe('customer: the links in the header', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  async function signIn(page: Page) {
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
  }

  test('a phone has them in a menu', async ({ page }) => {
    const errors = watchErrors(page);
    await page.setViewportSize({ width: 360, height: 740 });
    await signIn(page);
    const button = page.getByRole('button', { name: 'Menu' });
    const menu = page.getByRole('navigation', { name: 'Menu' });
    await button.press('Enter');
    await expect(button).toHaveAttribute('aria-expanded', 'true');
    await expect(menu.getByRole('link')).toHaveText([
      'My requests',
      'Messages',
      'Suskii Meet',
      'Wallet',
      'Disputes',
      'Settings',
      'Help & support',
    ]);
    await page.keyboard.press('Tab');
    await expect(menu.getByRole('link', { name: 'My requests' })).toBeFocused();
    await page.keyboard.press('Escape');
    await expect(menu).toHaveCount(0);
    await expect(button).toBeFocused();

    await button.click();
    await page.mouse.click(180, 700);
    await expect(menu).toHaveCount(0);
    await expect(button).toBeFocused();
    await expect(page).toHaveURL(`${base}/en`);

    await button.click();
    await menu.getByRole('link', { name: 'Disputes' }).click();
    await page.waitForURL(`${base}/en/disputes`);
    await expect(page.getByRole('heading', { name: 'Disputes', level: 1 })).toBeVisible();
    await expect(menu).toHaveCount(0);
    await expect(button).toBeFocused();

    await button.click();
    await page.getByTestId('mode-switch-menu').click();
    await page.waitForURL(`${base}/en/provider`);
    await expect(menu).toHaveCount(0);
    await button.click();
    await expect(menu.getByRole('link', { name: 'Disputes' })).toBeVisible();
    await expect(page.getByTestId('mode-switch-menu')).toHaveText('Back to customer mode');
    expect(errors).toEqual([]);
  });

  test('a computer has them in a row that fits, and no menu button', async ({ page }) => {
    await signIn(page);
    const header = page.getByRole('banner');
    const signOut = header.getByRole('button', { name: 'Sign out' });
    const fits = async () => {
      for (const width of [1024, 1280]) {
        await page.setViewportSize({ width, height: 800 });
        await expect(header.getByRole('link', { name: 'Disputes' })).toBeVisible();
        await expect(header.getByTestId('mode-switch')).toBeVisible();
        await expect(header.getByRole('button', { name: 'Menu' })).toBeHidden();
        const over = await signOut.evaluate((last) => {
          const row = last.closest('header')!.firstElementChild!;
          const end = row.getBoundingClientRect().right - parseFloat(getComputedStyle(row).paddingRight);
          return last.getBoundingClientRect().right - end;
        });
        expect(over, `${width} pixels wide`).toBeLessThanOrEqual(0.5);
      }
    };
    await fits();
    // The other mode's words are longer, and so is many a name.
    await header.getByTestId('mode-switch').click();
    await page.waitForURL(`${base}/en/provider`);
    await expect(header.getByTestId('mode-switch')).toHaveText('Back to customer mode');
    await header.getByText('Adaeze Obi').evaluate((e) => {
      e.textContent = 'Oluwaseun Adebayo-Williams Olanrewaju';
    });
    await fits();
  });
});

// B15 (2026-12-22): somebody on an errand can tell staff about the other one and block them. It
// stops the messages, not the errand.
test.describe('customer: report or block on an errand', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const as = (context: BrowserContext, currentUserId: string) =>
    context.addInitScript(
      (id) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: id })),
      currentUserId,
    );
  async function go(page: Page, path: string) {
    await page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
    await page.waitForURL(`**${path}`);
  }

  test('the customer blocks the provider, and can undo it', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-2`);
    await page.getByRole('button', { name: 'Report or block' }).click();
    const sheet = page.getByRole('dialog', { name: 'Report or block' });
    await expect(sheet.getByLabel('Block this person')).toBeChecked();
    await expect(sheet).toContainText("You can't message each other any more, and you won't be matched again.");
    await expect(sheet).toContainText("They won't be told who reported them.");
    await expect(sheet).toContainText('You can still finish this errand and use Help & support.');
    await sheet.getByLabel('Threats or violence').check();
    await sheet.getByRole('button', { name: 'Send report' }).click();
    await expect(page.getByTestId('report-sent')).toHaveText(
      'We got your report and blocked this person. Our team will check it.',
    );
    await go(page, '/en/requests/req-2/chat');
    await expect(page.getByTestId('report-blocked')).toContainText(
      "You blocked this person, so you can't message each other.",
    );
    await expect(page.getByLabel('Type a message')).toHaveCount(0);
    await page.getByRole('button', { name: 'Unblock' }).click();
    await page.getByLabel('Type a message').fill('Are you still on the way?');
    await page.getByRole('button', { name: 'Send', exact: true }).click();
    await expect(page.getByText('Are you still on the way?')).toBeVisible();
    await expect(page.getByTestId('report-blocked')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  test('the provider reports the customer from the chat, without a block', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/provider/jobs/job-p1`);
    await expect(page.getByRole('button', { name: 'Report or block' })).toBeVisible();
    await go(page, '/en/provider/jobs/job-p1/chat');
    await page.getByRole('button', { name: 'Report or block' }).click();
    const sheet = page.getByRole('dialog', { name: 'Report or block' });
    await sheet.getByLabel('Scam, or asked for money outside Suskii').check();
    await sheet.getByLabel('Block this person').uncheck();
    await sheet.getByRole('button', { name: 'Send report' }).click();
    await expect(page.getByTestId('report-sent')).toHaveText('We got your report. Our team will check it.');
    await expect(page.getByLabel('Type a message')).toBeVisible();
    expect(errors).toEqual([]);
  });

  test("a business's worker: the customer blocks both, the worker can only report", async ({ browser }) => {
    const customer = await browser.newContext();
    await as(customer, 'user-chidi');
    const page = await customer.newPage();
    await page.goto(`${base}/en/requests/job-w1`);
    await page.getByRole('button', { name: 'Report or block' }).click();
    await expect(page.getByRole('dialog')).toContainText('This blocks the business that sent them too.');
    await customer.close();

    const worker = await browser.newContext();
    await as(worker, 'provider-musa');
    const job = await worker.newPage();
    await job.goto(`${base}/en/provider/jobs/job-w1`);
    await job.getByRole('button', { name: 'Report this customer' }).click();
    await expect(job.getByRole('dialog').getByTestId('report-send')).toBeVisible();
    await expect(job.getByLabel('Block this person')).toHaveCount(0);
    await worker.close();
  });

  // The page goes by the business, which was blocked first: when the call for the worker failed, the
  // switch was gone, sending again blocked nobody, and the page said they were blocked.
  test("a worker's block that stops half way is still offered, and is done when sent again", async ({ page, context }) => {
    await as(context, 'user-chidi');
    await page.clock.install();
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/job-w1`);
    await page.getByRole('button', { name: 'Report or block' }).click();
    const sheet = page.getByRole('dialog', { name: 'Report or block' });
    const chidi = (behavior: object) => setBehavior(page, { currentUserId: 'user-chidi', ...behavior });
    await sheet.getByLabel('Threats or violence').check();
    // The report arrives and so does the first block. The connection is gone for the second.
    await chidi({ latencyMs: 60_000 });
    await sheet.getByRole('button', { name: 'Send report' }).click();
    await page.clock.runFor(60_000);
    await page.clock.runFor(60_000);
    await chidi({ latencyMs: 60_000, offline: true });
    await page.clock.runFor(60_000);
    await expect(sheet.getByRole('alert')).toBeVisible();
    await chidi({});
    await page.clock.runFor(60_000);
    await expect(sheet.getByLabel('Block this person')).toBeChecked();
    await sheet.getByRole('button', { name: 'Send report' }).click();
    await expect(page.getByTestId('report-sent')).toHaveText(
      'We got your report and blocked this person. Our team will check it.',
    );

    // Unblocking that stops half way leaves the business blocked and the worker not, as when the
    // business sent somebody after it was blocked. The worker can still be blocked.
    await chidi({ latencyMs: 60_000 });
    await page.getByRole('button', { name: 'Unblock' }).click();
    await page.clock.runFor(60_000);
    await chidi({ latencyMs: 60_000, offline: true });
    await page.clock.runFor(60_000);
    await expect(page.getByTestId('report-blocked').getByRole('alert')).toBeVisible();
    await chidi({});
    await page.clock.runFor(60_000);
    await page.getByRole('button', { name: 'Report or block' }).click();
    await expect(sheet.getByLabel('Block this person')).toBeChecked();
    expect(errors).toEqual([]);
  });
});

// 2026-12-22: support may read an errand's chat only when a ticket names the errand, so the ticket is
// opened from there. The server has always taken an SOS from the provider too.
test.describe('help and SOS from the errand', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('the customer asks for help with one errand', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-2`);
    await page.getByTestId('job-help').click();
    const sheet = page.getByRole('dialog', { name: 'Get help with this errand' });
    await expect(sheet).toContainText('Our support team will see which errand this is about, and can read its chat.');
    const subject = sheet.getByLabel('Subject');
    await expect(subject).toHaveValue(/^Errand: \S/);
    const words = await subject.inputValue();
    await sheet.getByLabel('Tell us what happened').fill('The provider has not come.');
    await sheet.getByRole('button', { name: 'Create ticket' }).click();
    await page.waitForURL('**/en/support/ticket-*');
    await expect(page.getByText('The provider has not come.')).toBeVisible();
    await expect(page.getByText(words)).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('the provider has the same help, and SOS while the job runs', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/provider/jobs/job-p1`);
    await page.getByTestId('sos-button').click();
    await page.getByTestId('sos-send').click();
    await expect(page.getByTestId('sos-sheet')).toContainText("Suskii's safety team has been alerted.");
    await page.keyboard.press('Escape');
    await page.getByTestId('job-help').click();
    await expect(page.getByRole('dialog', { name: 'Get help with this errand' })).toBeVisible();
    expect(errors).toEqual([]);
  });

  // 2026-12-23: a dispute can be opened while the two are together, and SOS and the way to the chat
  // went from the page with it.
  test('an errand in dispute keeps SOS and the chat', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-3/track`);
    await expect(page.getByTestId('sos-button')).toBeVisible();
    await page.goto(`${base}/en/requests/req-3`);
    await expect(page.getByRole('link', { name: 'Chat', exact: true })).toBeVisible();
    await page.getByTestId('sos-button').click();
    await page.getByTestId('sos-send').click();
    // It waits five seconds at most for a position.
    await expect(page.getByTestId('sos-sheet')).toContainText("Suskii's safety team has been alerted.", {
      timeout: 12_000,
    });
    expect(errors).toEqual([]);
  });

  // As in the app, and as the provider's page had it.
  test('the customer has SOS from the agreed price on', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-7`);
    await expect(page.getByTestId('sos-button')).toBeVisible();
    await expect(page.getByRole('link', { name: 'Chat', exact: true })).toHaveCount(0);
    // Nobody is on their way yet.
    await page.goto(`${base}/en/requests/req-5`);
    await expect(page.getByText('Draft', { exact: true }).first()).toBeVisible();
    await expect(page.getByTestId('sos-button')).toHaveCount(0);
    expect(errors).toEqual([]);
  });
});

// 2026-10-24 (part 4): what the app had and the website did not, on the customer side.
test.describe('customer: SOS, name and theme', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test('SOS during a paid job; name and theme in settings', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
    await page.evaluate(() => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/requests/req-8'));
    await page.getByTestId('sos-button').click();
    await page.getByTestId('sos-send').click();
    await expect(page.getByTestId('sos-sheet')).toContainText("Suskii's safety team has been alerted.");
    await page.keyboard.press('Escape');
    await page.evaluate(() => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/settings'));
    // The mock account has a saved trusted contact. The sentence that Suskii does not message
    // them stands above the list, and is not only the hint of an empty list.
    const contacts = page.locator('section', { has: page.getByTestId('trusted-contacts-note') });
    await expect(contacts.getByRole('listitem').first()).toBeVisible();
    await expect(page.getByTestId('trusted-contacts-note')).toContainText(
      'Suskii does not message your trusted contacts',
    );
    await page.getByTestId('settings-name').fill('Adaeze O.');
    await page.getByTestId('settings-name-save').click();
    await expect(page.getByText('Name saved.')).toBeVisible();
    await page.getByTestId('theme-dark').check();
    await expect(page.locator('html')).toHaveClass(/dark/);
    await page.getByTestId('theme-system').check();
    await expect(page.locator('html')).not.toHaveClass(/dark/);
    expect(errors).toEqual([]);
  });

  // B2 (2026-12-22): the alert waited for the browser's location question for as long as that
  // stayed open, with a grey button as the only sign.
  test('SOS leaves without an answer about the location, and says when it may not have arrived', async ({ page, context }) => {
    await context.addInitScript(() => {
      // The question is on the screen and nobody answers it.
      navigator.geolocation.getCurrentPosition = () => undefined;
    });
    await page.clock.install();
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-8`);
    await page.getByTestId('sos-button').click();
    const sheet = page.getByTestId('sos-sheet');
    await expect(sheet.getByRole('link', { name: 'Police: 112' })).toHaveAttribute('href', 'tel:112');
    // A connection that takes the alert and does not answer.
    await page.evaluate(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ latencyMs: 60_000 })),
    );
    await page.getByTestId('sos-send').click();
    await expect(page.getByTestId('sos-send')).toHaveText('Sending your alert…');
    await page.clock.fastForward(5_000);
    await page.clock.fastForward(20_000);
    await expect(page.getByTestId('sos-failed')).toHaveText(
      'We could not confirm your alert was sent. If you are in danger, call the emergency services now, then try again.',
    );
    await expect(page.getByTestId('sos-send')).toBeEnabled();
    // It had arrived after all, so it is open and nothing failed.
    await page.clock.fastForward(60_000);
    await expect(sheet).toContainText("Suskii's safety team has been alerted.");
    await expect(page.getByTestId('sos-failed')).toHaveCount(0);
    await expect(page.getByTestId('sos-no-location')).toContainText('Your location was not sent with the alert.');
    await expect(sheet.getByRole('link', { name: 'Police: 112' })).toBeVisible();
    expect(errors).toEqual([]);
  });

  // 2026-12-23: closed while the alert was on its way, the sheet kept the failure to itself.
  test('an SOS that fails behind a closed sheet opens it again', async ({ page, context }) => {
    await context.addInitScript(() => {
      navigator.geolocation.getCurrentPosition = () => undefined;
    });
    await page.clock.install();
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-8`);
    await page.getByTestId('sos-button').click();
    const sheet = page.getByTestId('sos-sheet');
    await expect(sheet.getByRole('link', { name: 'Police: 112' })).toBeVisible();
    await page.evaluate(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ latencyMs: 60_000 })),
    );
    await page.getByTestId('sos-send').click();
    await expect(page.getByTestId('sos-send')).toHaveText('Sending your alert…');
    await page.keyboard.press('Escape');
    await expect(sheet).toHaveCount(0);
    await page.clock.fastForward(5_000);
    await page.clock.fastForward(20_000);
    await expect(page.getByTestId('sos-failed')).toContainText('We could not confirm your alert was sent.');
    await expect(sheet.getByRole('link', { name: 'Police: 112' })).toBeVisible();
    await expect(page.getByTestId('sos-send')).toBeEnabled();
    expect(errors).toEqual([]);
  });

  test('delete the account, then keep it, as the app offers', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
    await page.evaluate(() => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/settings'));
    await page.getByRole('button', { name: 'Delete account' }).click();
    await page.getByRole('button', { name: 'Delete my account' }).click();
    await expect(page.getByTestId('deletion-pending')).toContainText('Your account is scheduled for deletion');
    await page.getByTestId('deletion-keep').click();
    await expect(page.getByTestId('deletion-kept')).toHaveText('Your account is no longer scheduled for deletion.');
    await expect(page.getByTestId('deletion-pending')).toHaveCount(0);
    expect(errors).toEqual([]);
  });
});

// B2 and C17 (2026-12-22): a refresh that failed put an error message in place of a page that had
// everything on it. The SOS sheet and the emergency numbers went with it, and so did a message
// somebody was typing.
test.describe('customer: a connection that goes', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  /** Coming back to the tab then asks for everything on the page again. */
  const loseConnection = (page: Page) =>
    page.evaluate(() => {
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ offline: true }));
      window.dispatchEvent(new Event('visibilitychange'));
    });

  test('leaves the SOS sheet and the emergency numbers on the screen', async ({ page }) => {
    const errors = watchErrors(page);
    await page.clock.install();
    await page.goto(`${base}/en/requests/req-8`);
    await page.getByTestId('sos-button').click();
    const police = page.getByTestId('sos-sheet').getByRole('link', { name: 'Police: 112' });
    await expect(police).toBeVisible();
    await loseConnection(page);
    await page.getByTestId('sos-send').click();
    // Past the last retry of what the page asked for.
    await page.clock.runFor(30_000);
    await expect(page.getByTestId('sos-failed')).toBeVisible();
    await expect(police).toBeVisible();
    expect(errors).toEqual([]);
  });

  for (const { path, testId } of [
    { path: '/en/requests/req-8/track', testId: 'sos-button' },
    { path: '/en/requests/req-7/pay', testId: 'pay-submit' },
  ]) {
    test(`leaves ${path} as it is`, async ({ page }) => {
      const errors = watchErrors(page);
      await page.clock.install();
      await page.goto(`${base}${path}`);
      await expect(page.getByTestId(testId)).toBeVisible();
      await loseConnection(page);
      await page.clock.runFor(30_000);
      await expect(page.getByTestId(testId)).toBeVisible();
      expect(errors).toEqual([]);
    });
  }

  for (const { path, label } of [
    { path: '/en/requests/req-9/chat', label: 'Type a message' },
    { path: '/en/support/ticket-1', label: 'Write a reply' },
  ]) {
    test(`leaves the message being typed on ${path}`, async ({ page }) => {
      const errors = watchErrors(page);
      await page.clock.install();
      await page.goto(`${base}${path}`);
      await page.getByLabel(label).fill('I am at the gate.');
      await loseConnection(page);
      await page.clock.runFor(30_000);
      await expect(page.getByLabel(label)).toHaveValue('I am at the gate.');
      expect(errors).toEqual([]);
    });
  }
});

// 2026-12-22: what was pressed without a connection was kept without a word, and went out by itself
// once the connection was back, after a Cancel too.
test.describe('customer: pressed without a connection', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const noConnection = 'No connection. Check your network and try again.';

  /** The browser has no network, and what the page asks for fails for want of it. */
  const setOffline = async (page: Page, offline: boolean) => {
    await page.context().setOffline(offline);
    await setBehavior(page, { offline });
  };
  const go = async (page: Page, path: string) => {
    await page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
    await page.waitForURL(`**${path}`);
  };
  const signIn = async (page: Page) => {
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en`);
  };
  /** Longer than anything still waiting would take to go out. */
  const reconnect = async (page: Page) => {
    await setOffline(page, false);
    await page.waitForTimeout(2000);
  };

  test('a withdrawal says so, and is not made later', async ({ page }) => {
    await signIn(page);
    await go(page, '/en/provider');
    await page.getByTestId('dashboard-withdraw').click();
    const sheet = page.getByRole('dialog');
    await sheet.getByRole('textbox').pressSequentially('5000');
    await setOffline(page, true);
    await sheet.getByRole('button', { name: 'Request withdrawal' }).click();
    await expect(sheet.getByRole('alert')).toHaveText(noConnection);
    await sheet.getByRole('button', { name: 'Cancel' }).click();
    await reconnect(page);
    await go(page, '/en/wallet');
    await expect(page.getByText('Job payout', { exact: true })).toBeVisible();
    await expect(page.getByText('Withdrawal', { exact: true })).toHaveCount(0);
  });

  test('a request says so, and is not posted later', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
    await signIn(page);
    await go(page, '/en/requests/new?service=errands_delivery');
    await page.getByLabel('What do you need done?').fill('Collect a parcel from the post office.');
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByTestId('map-fallback')).toContainText('Pickup point set');
    await page.getByLabel('Pickup / service location').fill('Post office, Marina');
    await setOffline(page, true);
    const publish = page.getByRole('button', { name: 'Publish request' });
    await publish.click();
    await expect(page.getByRole('main').getByRole('alert')).toHaveText(noConnection);
    await expect(publish).toBeEnabled();
    await reconnect(page);
    await expect(page).toHaveURL(/\/en\/requests\/new\?/);
    await go(page, '/en/requests');
    await expect(page.getByRole('heading', { name: 'My requests' })).toBeVisible();
    await expect(page.getByText('Collect a parcel from the post office.')).toHaveCount(0);
  });

  // 2026-12-23: once the errand was made its buttons worked again until its own page had arrived,
  // and pressed then they made a second one.
  test('a request is posted once, however long its page takes to arrive', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
    await signIn(page);
    await go(page, '/en/requests/new?service=errands_delivery');
    await page.getByLabel('What do you need done?').fill('Collect a parcel from the post office.');
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByTestId('map-fallback')).toContainText('Pickup point set');
    await page.getByLabel('Pickup / service location').fill('Post office, Marina');
    const itsPage = /\/en\/requests\/(?!new)[^/?]+(\?|$)/;
    let arrive = () => {};
    const slow = new Promise<void>((resolve) => (arrive = resolve));
    await context.route(itsPage, async (route) => {
      await slow;
      await route.continue();
    });
    const asked = page.waitForRequest(itsPage);
    await page.getByRole('button', { name: 'Publish request' }).click();
    await asked;
    // Long enough for the form to be drawn again. A button that is off takes no press.
    await page.waitForTimeout(500);
    for (const name of ['Save draft', 'Publish request']) {
      await page.getByRole('button', { name }).evaluate((button: HTMLButtonElement) => button.click());
    }
    await page.waitForTimeout(500);
    arrive();
    await page.waitForURL(itsPage);
    await go(page, '/en/requests');
    await expect(page.getByText('Collect a parcel from the post office.')).toHaveCount(1);
  });

  // 2027-01-01: the answer got lost after the server had written the errand. Corrected and posted
  // again it was there twice, and a provider could take either.
  test('a request whose answer got lost is corrected, and posted once', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/requests/new?service=errands_delivery');
    const what = page.getByLabel('What do you need done?');
    const pickup = page.getByLabel('Pickup / service location');
    await what.fill('Collect a parcel from the post office.');
    await page.getByTestId('map-search').fill('Bourdillon Road');
    await page.getByTestId('map-search-go').click();
    await expect(pickup).toHaveValue('3 Bourdillon Road, Ikoyi, Lagos');

    await setBehavior(page, { answersLost: true, latencyMs: 1500 });
    await page.getByRole('button', { name: 'Publish request' }).click();
    // What is being posted is what the screen shows: nothing on it can be changed meanwhile.
    await expect(page.locator('#new-request')).toHaveAttribute('inert');
    await expect(page.getByRole('main').getByRole('alert')).toHaveText(noConnection);
    await expect(page.locator('#new-request')).not.toHaveAttribute('inert');

    await setBehavior(page, {});
    await what.fill('Collect two parcels from the post office.');
    await pickup.press('Enter');
    await page.waitForURL(/\/en\/requests\/(?!new)[^/?]+$/);
    await expect(page.getByText('Collect two parcels from the post office.')).toBeVisible();

    await go(page, '/en/requests');
    const errands = page.getByRole('main').getByRole('link');
    const first = errands.filter({ hasText: 'Collect a parcel from the post office.' });
    const corrected = errands.filter({ hasText: 'Collect two parcels from the post office.' });
    await expect(first).toHaveCount(1);
    await expect(first).toContainText('Cancelled');
    await expect(corrected).toHaveCount(1);
    await expect(corrected).not.toContainText('Cancelled');
    expect(errors).toEqual([]);
  });
});

// 2026-12-01: email and password replace phone sign in; the role question and the home address
// from the browser's position follow. On the mock backend, which takes any password of 8 or more
// characters and any six digit code.
test.describe('customer: email and password, role and address', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;

  test.beforeEach(async ({ context }) => {
    // After the file-wide script: this journey is the one that sees the address step.
    await context.addInitScript(() => window.localStorage.removeItem('suskii.addressPromptSeen'));
  });

  test('no phone; a short password is refused; a reset sets a new one', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await expect(page.getByText('Phone number')).toHaveCount(0);
    // 2026-12-20: the note about phone sign in ending is gone too; the page mentions no phone.
    await expect(page.getByTestId('auth-phone-ended')).toHaveCount(0);
    await expect(page.getByText(/phone/i)).toHaveCount(0);
    await expect(page.getByTestId('auth-google')).toBeVisible();
    await page.getByTestId('auth-email').fill('ada@example.com');
    await page.getByTestId('auth-password').fill('short');
    await page.getByTestId('auth-submit').click();
    // S3/D8 (2026-12-22): the only word an account from before the move gets, here and below.
    const moved =
      'Used Suskii before this update? Please create your account again: Suskii has moved to a new home.';
    await expect(page.getByTestId('auth-error')).toHaveText(`That email or password is not right. ${moved}`);
    await page.getByTestId('auth-forgot').click();
    await page.getByTestId('auth-email').fill('ada@example.com');
    await page.getByTestId('auth-submit').click();
    await expect(page.getByTestId('auth-subtitle')).toContainText('If ada@example.com has a Suskii account');
    await expect(page.getByTestId('auth-subtitle')).toContainText(moved);
    await page.getByTestId('auth-code').fill('123456');
    await page.getByTestId('auth-new-password').fill('newpass2026');
    await page.getByTestId('auth-submit').click();
    await page.waitForURL(`${base}/en/address`);
    expect(errors).toEqual([]);
  });

  // S5 (2026-12-22): a code goes out at most once a minute. Somebody back on the sign-in form with
  // the code in their inbox was refused a new one, and no screen asked for the one they had.
  test('signing in before the email is confirmed asks for the code already sent', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-to-create').click();
    await page.getByTestId('auth-email').fill('new.person@example.com');
    await page.getByTestId('auth-password').fill('errands2026');
    await page.getByTestId('auth-password-again').fill('errands2026');
    await page.getByTestId('auth-submit').click();
    await expect(page.getByTestId('auth-code')).toBeVisible();
    await page.getByTestId('auth-back').click();
    await page.getByTestId('auth-submit').click();
    await expect(page.getByTestId('auth-error')).toHaveText('Too many attempts. Wait a minute and try again.');
    await page.getByTestId('auth-code').fill('123456');
    await page.getByTestId('auth-submit').click();
    await page.waitForURL(`${base}/en/address`);
    expect(errors).toEqual([]);
  });

  // 2026-12-22 (OD-80): accounts are made here by an email sign up and by Google's first sign in,
  // which starts from the first step, so every step says what continuing accepts, as the app does.
  test('every step says that continuing accepts the terms and the privacy policy', async ({ page }) => {
    const errors = watchErrors(page);
    const expectNotice = async () => {
      const notice = page.getByTestId('auth-legal');
      await expect(notice).toBeVisible();
      await expect(notice).toHaveText(
        'By continuing you agree to the Terms of Service and the Privacy Policy.',
      );
      for (const [name, path] of [
        ['Terms of Service', '/en/legal/terms'],
        ['Privacy Policy', '/en/legal/privacy'],
      ] as const) {
        const link = notice.getByRole('link', { name });
        await expect(link).toHaveAttribute('href', `https://suskiierrand.com${path}`);
        // A new tab: the form behind it keeps what was typed.
        await expect(link).toHaveAttribute('target', '_blank');
        // A page this suite opens on the marketing site, so the link cannot rot unnoticed.
        expect(routes.marketing).toContain(path);
      }
    };

    await page.goto(`${base}/en/auth`);
    await expectNotice();
    await page.getByTestId('auth-forgot').click();
    await expectNotice();
    await page.getByTestId('auth-back').click();
    await page.getByTestId('auth-to-create').click();
    await expectNotice();
    await page.getByTestId('auth-email').fill('new.person@example.com');
    await page.getByTestId('auth-password').fill('errands2026');
    await page.getByTestId('auth-password-again').fill('errands2026');
    await page.getByTestId('auth-submit').click();
    await expect(page.getByTestId('auth-code')).toBeVisible();
    await expectNotice();
    expect(errors).toEqual([]);
  });

  test('the address comes from the browser, is confirmed, and prefills a request', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.4459, longitude: 3.475 });
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-email').fill('ada@example.com');
    await page.getByTestId('auth-password').fill('errands2026');
    await page.getByTestId('auth-submit').click();
    await page.waitForURL(`${base}/en/address`);
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByTestId('address-label')).toHaveValue('12 Admiralty Way, Lekki Phase 1, Lagos');
    await page.getByTestId('address-save').click();
    await page.waitForURL(`${base}/en`);
    await page.evaluate(() => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push('/en/requests/new'));
    await page.waitForURL('**/en/requests/new');
    await expect(page.getByTestId('map-fallback')).toContainText('Pickup point set');
    expect(errors).toEqual([]);
  });

  test('a refused location still lets the customer in, and says why', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en/address`);
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByTestId('map-location-error')).toBeVisible();
    await page.getByTestId('address-skip').click();
    await page.waitForURL(`${base}/en`);
    expect(errors).toEqual([]);
  });

  // Owner, 2026-12-22: the address step opens on the map, with a search for a typed address. The
  // same search sets the pickup and the destination of an errand.
  test('a typed address is found, saved, and used for an errand', async ({ page }) => {
    const errors = watchErrors(page);
    const go = (path: string) =>
      page.evaluate((url) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(url), path);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(`${base}/en/address`);
    const search = page.getByLabel('Search for an address');
    const note = page.getByTestId('map-search-note');
    await expect(page.getByTestId('address-save')).toBeDisabled();
    await search.fill('12');
    await page.getByTestId('map-search-go').click();
    await expect(note).toHaveText('Type the street, area and city first.');
    await search.fill('Nowhere Street');
    await search.press('Enter');
    await expect(note).toContainText("We couldn't find that address.");
    await expect(page.getByTestId('address-label')).toHaveCount(0);
    await search.fill('Admiralty Way, Lekki');
    await search.press('Enter');
    await expect(note).toHaveText('Found: 12 Admiralty Way, Lekki Phase 1, Lagos');
    await expect(page.getByTestId('address-label')).toHaveValue('12 Admiralty Way, Lekki Phase 1, Lagos');
    await page.getByTestId('address-save').click();
    await page.waitForURL(`${base}/en`);

    await go('/en/requests/new?service=errands_delivery');
    const pickup = page.getByLabel('Pickup / service location');
    const destination = page.getByLabel('Destination (optional)');
    await expect(pickup).toHaveValue('12 Admiralty Way, Lekki Phase 1, Lagos');
    await page.getByLabel('What do you need done?').fill('Take the parcel to my sister.');
    await page.getByTestId('map-search').fill('Bourdillon Road');
    // Inside the request form, which it must not send.
    await page.getByTestId('map-search').press('Enter');
    await expect(pickup).toHaveValue('3 Bourdillon Road, Ikoyi, Lagos');
    await page.getByTestId('create-destination-map-toggle').click();
    const end = page.getByTestId('create-destination-map');
    await end.getByTestId('map-search').fill('Aminu Kano Crescent');
    await end.getByTestId('map-search-go').click();
    await expect(destination).toHaveValue('Aminu Kano Crescent, Wuse 2, Abuja');
    // A destination goes to the server by its address: a pin alone would be left out unnoticed.
    await destination.fill('');
    await expect(page.getByRole('button', { name: 'Publish request' })).toBeDisabled();
    await expect(destination).toHaveAccessibleDescription(/Write the address too/);
    await destination.fill('The blue gate, Aminu Kano Crescent');
    await page.getByRole('button', { name: 'Publish request' }).click();
    await page.waitForURL(/\/en\/requests\/(?!new)[^/]+$/);
    await expect(page.getByText('3 Bourdillon Road, Ikoyi, Lagos')).toBeVisible();
    await expect(page.getByText('The blue gate, Aminu Kano Crescent')).toBeVisible();
    expect(errors).toEqual([]);
  });

  // 2026-12-22: the search moved the pin and left what was typed before it, so the errand named one
  // street and its pin stood in another.
  test('an address searched for takes the place of one that was typed', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/new?service=errands_delivery`);
    const pickup = page.getByLabel('Pickup / service location');
    const destination = page.getByLabel('Destination (optional)');
    await pickup.fill('12 Allen Avenue, Ikeja');
    await page.getByTestId('map-search').fill('Bourdillon Road');
    await page.getByTestId('map-search-go').click();
    await expect(pickup).toHaveValue('3 Bourdillon Road, Ikoyi, Lagos');
    await destination.fill('My sister in Surulere');
    await page.getByTestId('create-destination-map-toggle').click();
    const end = page.getByTestId('create-destination-map');
    await end.getByTestId('map-search').fill('Admiralty Way, Lekki');
    await end.getByTestId('map-search-go').click();
    await expect(destination).toHaveValue('12 Admiralty Way, Lekki Phase 1, Lagos');
    expect(errors).toEqual([]);
  });
});

// B2 (2026-12-22): the saved home address counted as typed, so it stayed beside a pin that had moved.
// It could be sent in the moment before the pin's own address came, and stayed when none was found.
test.describe('customer: an address goes with its pin', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const keza = { currentUserId: 'user-keza' };
  const home = '14 KN 3 Avenue, Kigali';
  const noStreet = "We couldn't find a street address for this spot. Type yours here.";

  test.beforeEach(async ({ context }) => {
    await context.addInitScript(
      (b) => window.localStorage.setItem('suskii.mock.behavior', JSON.stringify(b)),
      keza,
    );
  });

  test('the home address', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/address`);
    const label = page.getByTestId('address-label');
    const save = page.getByTestId('address-save');
    const here = page.getByTestId('map-use-my-location');
    await expect(label).toHaveValue(home);
    await expect(save).toBeEnabled();

    // Moved house, and only the words were changed: every errand from home starts at the pin.
    const notice = page.getByTestId('pin-notice');
    await label.fill('9 KG 11 Avenue, Kigali');
    await expect(notice).toHaveText(
      `The pin is at ${home}, and providers go to the pin. If your home is somewhere else, search for its address or move the map.`,
    );
    await label.fill(`${home}, blue gate`);
    await expect(notice).toHaveCount(0);
    await label.fill(home);

    await setBehavior(page, { ...keza, latencyMs: 1500 });
    await moveTo(page, -1.9441, 30.0819);
    await here.click();
    await expect(save).toBeDisabled();
    await expect(label).toHaveValue('KN 3 Rd, Kigali');
    await expect(save).toBeEnabled();

    await setBehavior(page, { ...keza, offline: true });
    await moveTo(page, -1.9341, 30.0619);
    await here.click();
    await expect(page.getByText(noStreet)).toBeVisible();
    await expect(label).toHaveValue('');
    await expect(save).toBeDisabled();

    // What the person types stays. Whether the pin is there is for them to say, or the map knows
    // another address for it: nothing is saved before that is known.
    await label.fill('Blue gate, KN 5 Road');
    await expect(notice).toHaveText('Providers go to the pin on the map. Check that it is at the address you typed.');
    await expect(save).toBeEnabled();
    await setBehavior(page, { ...keza, latencyMs: 1500 });
    await moveTo(page, -1.9241, 30.0619);
    await here.click();
    await expect(save).toBeDisabled();
    await expect(notice).toContainText('The pin is at KN 3 Rd, Kigali, and providers go to the pin.');
    await expect(label).toHaveValue('Blue gate, KN 5 Road');
    await setBehavior(page, keza);
    await save.click();
    await page.waitForURL(`${base}/en`);
    expect(errors).toEqual([]);
  });

  test("an errand's pickup and destination", async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/new?service=errands_delivery`);
    const pickup = page.getByLabel('Pickup / service location');
    const destination = page.getByLabel('Destination (optional)');
    const draft = page.getByRole('button', { name: 'Save draft' });
    const publish = page.getByRole('button', { name: 'Publish request' });
    const task = page.getByLabel('What do you need done?');
    await task.fill('Water the plants at my place.');
    await expect(pickup).toHaveValue(home);
    await expect(publish).toBeEnabled();
    // A longer text would only be refused after posting, without saying which box it was.
    await expect(task).toHaveAttribute('maxlength', '2000');
    await expect(pickup).toHaveAttribute('maxlength', '200');
    await expect(destination).toHaveAttribute('maxlength', '200');
    await expect(page.locator('#landmark')).toHaveAttribute('maxlength', '300');

    await setBehavior(page, { ...keza, latencyMs: 1500 });
    await moveTo(page, -1.9441, 30.0819);
    await page.getByTestId('map-use-my-location').click();
    await expect(draft).toBeDisabled();
    await expect(publish).toBeDisabled();
    await expect(pickup).toHaveValue('KN 3 Rd, Kigali');
    await expect(publish).toBeEnabled();

    await setBehavior(page, { ...keza, offline: true });
    await moveTo(page, -1.9341, 30.0619);
    await page.getByTestId('map-use-my-location').click();
    await expect(page.getByText(noStreet)).toBeVisible();
    await expect(pickup).toHaveValue('');
    await expect(publish).toBeDisabled();
    await pickup.fill('Blue gate, KN 5 Road');
    await expect(page.getByTestId('pin-notice')).toHaveText(
      'The provider goes to the pin on the map. Check that it is at the address you typed.',
    );
    await expect(publish).toBeEnabled();

    await setBehavior(page, keza);
    const toggle = page.getByTestId('create-destination-map-toggle');
    const end = page.getByTestId('create-destination-map').getByTestId('map-use-my-location');
    await toggle.click();
    await end.click();
    await expect(destination).toHaveValue('KN 3 Rd, Kigali');
    await expect(publish).toBeEnabled();
    // The map put away while an address is on its way leaves nothing to wait for.
    await setBehavior(page, { ...keza, latencyMs: 60_000 });
    await moveTo(page, -1.9241, 30.0619);
    await end.click();
    await expect(publish).toBeDisabled();
    await toggle.click();
    await expect(publish).toBeEnabled({ timeout: 3000 });
    // Nor does one put away in the middle of a search.
    await toggle.click();
    const find = page.getByTestId('create-destination-map').getByTestId('map-search');
    await find.fill('KN 3 Rd');
    await find.press('Enter');
    await expect(publish).toBeDisabled();
    await toggle.click();
    await expect(publish).toBeEnabled({ timeout: 3000 });

    await setBehavior(page, { ...keza, offline: true });
    await toggle.click();
    await end.click();
    await expect(destination).toHaveValue('');
    await expect(destination).toHaveAccessibleDescription(/Write the address too/);
    await expect(publish).toBeDisabled();
    expect(errors).toEqual([]);
  });

  // 2026-12-23: a position takes its time, and an errand posted meanwhile started at home. A browser's
  // question that nobody answers never ends, so it is not waited for longer than a browser may look.
  test('the position of the browser is waited for', async ({ page, context }) => {
    await context.addInitScript(() => {
      navigator.geolocation.getCurrentPosition = (answer) => {
        (window as unknown as { found: PositionCallback }).found = answer;
      };
    });
    await page.clock.install();
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/new?service=errands_delivery`);
    const pickup = page.getByLabel('Pickup / service location');
    const publish = page.getByRole('button', { name: 'Publish request' });
    const here = page.getByTestId('map-use-my-location');
    await page.getByLabel('What do you need done?').fill('Collect a parcel.');
    await expect(pickup).toHaveValue(home);
    await expect(publish).toBeEnabled();
    await here.click();
    await expect(here).toHaveText('Finding your location…');
    await expect(publish).toBeDisabled();
    await page.clock.fastForward(21_000);
    await expect(publish).toBeEnabled();
    await page.evaluate(() =>
      (window as unknown as { found: (p: unknown) => void }).found({
        coords: { latitude: -1.9441, longitude: 30.0819 },
      }),
    );
    await expect(pickup).toHaveValue('KN 3 Rd, Kigali');
    await expect(here).toHaveText('Use my location');
    await expect(publish).toBeEnabled();
    expect(errors).toEqual([]);
  });

  // The provider goes to the pin. Another place typed over the home address, or handed over by Ask
  // Suskii, left it at home without a word.
  test('another place says that the pin is still at home', async ({ page }) => {
    const errors = watchErrors(page);
    const note = page.getByTestId('pin-notice');
    const pickup = page.getByLabel('Pickup / service location');
    await page.goto(`${base}/en/requests/new?service=errands_delivery`);
    await expect(pickup).toHaveValue(home);
    await expect(note).toHaveCount(0);
    // Which flat it is does not make it another place.
    await pickup.fill(`Flat 3, ${home}`);
    await expect(note).toHaveCount(0);
    await pickup.fill('Kimironko market, gate 2');
    await expect(note).toContainText('The pin is still at your home address');
    await page.getByLabel('What do you need done?').fill('Collect a parcel.');
    const publish = page.getByRole('button', { name: 'Publish request' });
    await expect(publish).toBeEnabled();
    await setBehavior(page, { ...keza, latencyMs: 1500 });
    await page.getByTestId('map-search').fill('KN 3 Rd');
    await page.getByTestId('map-search-go').click();
    // Until the place is found the pin is still at home.
    await expect(publish).toBeDisabled();
    await expect(pickup).toHaveValue('KN 3 Rd, Kigali');
    await expect(publish).toBeEnabled();
    await expect(note).toHaveCount(0);
    await setBehavior(page, keza);

    await page.goto(`${base}/en/requests/new?service=errands_delivery&pickup=Kimironko%20market`);
    await expect(pickup).toHaveValue('Kimironko market');
    await expect(note).toContainText('The pin is still at your home address');
    // Moved off, it says where it is now.
    await moveTo(page, -1.9441, 30.0819);
    await page.getByTestId('map-use-my-location').click();
    await expect(note).toContainText('The pin is at KN 3 Rd, Kigali, and the provider goes to the pin.');
    await expect(pickup).toHaveValue('Kimironko market');

    // A few metres beside the saved point, where a nudge or a phone's own position puts it, is still
    // home. The address found there names no other place.
    await page.goto(`${base}/en/requests/new?service=errands_delivery`);
    await expect(pickup).toHaveValue(home);
    await moveTo(page, -1.95363, 30.0606);
    await page.getByTestId('map-use-my-location').click();
    await expect(pickup).toHaveValue('KN 3 Rd, Kigali');
    await expect(note).toHaveCount(0);
    await pickup.fill('Kimironko market, gate 2');
    await expect(note).toContainText('The pin is still at your home address');
    expect(errors).toEqual([]);
  });

  // Without a saved home the pin starts where the browser is, once it may say so.
  test('another place than where the browser is says where the pin is', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.45, longitude: 3.48 });
    await context.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.behavior', JSON.stringify({ currentUserId: 'user-ada' })),
    );
    const errors = watchErrors(page);
    const note = page.getByTestId('pin-notice');
    const pickup = page.getByLabel('Pickup / service location');
    const here = '12 Admiralty Way, Lekki Phase 1, Lagos';
    await page.goto(`${base}/en/requests/new?service=errands_delivery`);
    await expect(pickup).toHaveValue(here);
    await pickup.fill(`Flat 3, ${here}`);
    await expect(note).toHaveCount(0);
    await pickup.fill('Balogun Market, gate 2');
    await expect(note).toContainText(`The pin is at ${here}, and the provider goes to the pin.`);

    // Named by Ask Suskii before the pin was there.
    await page.goto(`${base}/en/requests/new?service=errands_delivery&pickup=Balogun%20Market`);
    await expect(note).toContainText(`The pin is at ${here}`);
    await expect(pickup).toHaveValue('Balogun Market');
    expect(errors).toEqual([]);
  });
});

// 2026-12-02: Ask Suskii's cards. The errand it gathered is posted by the customer's own tap, once,
// and other replies take the customer to the right page. The smoke build has no Maps key, so the
// location fallback sets the pin.
test.describe('customer: Ask Suskii', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const go = (page: import('@playwright/test').Page, path: string) =>
    page.evaluate(
      (p) => (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(p),
      path,
    );
  const ask = async (page: import('@playwright/test').Page, text: string) => {
    await page.getByPlaceholder('Ask Suskii anything…').fill(text);
    await page.getByRole('button', { name: 'Send', exact: true }).click();
    await expect(page.getByPlaceholder('Ask Suskii anything…')).toBeEnabled();
  };

  test('Post request publishes the errand once and opens it; a card opens support', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.4459, longitude: 3.475 });
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(/\/en(\/address)?$/);
    await go(page, '/en/concierge');
    await page.waitForURL('**/en/concierge');
    await expect(page.getByRole('heading', { name: 'Ask Suskii' })).toBeVisible();

    await ask(page, 'Deliver a parcel for me');
    await ask(page, 'Yaba market, by the bus stop');
    const card = page.getByTestId('concierge-publish-card');
    await expect(card).toBeVisible();
    await card.getByTestId('map-use-my-location').click();
    await expect(card.getByTestId('map-fallback')).toContainText('Pickup point set');
    await card.getByTestId('concierge-publish').click();
    await page.waitForURL(/\/en\/requests\/[^/]+$/);
    expect(page.url()).not.toContain('/requests/new');

    await go(page, '/en/concierge');
    await page.waitForURL('**/en/concierge');
    await ask(page, 'I want to complain about a provider');
    await page.getByTestId('concierge-action-support').click();
    await page.waitForURL('**/en/support');
    expect(errors).toEqual([]);
  });

  // 2026-12-23: the website asked for the short version, which knows no page beyond four and answered
  // "how much is the service charge?" without the facts.
  test('a question about Suskii opens the page it is about', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(/\/en(\/address)?$/);
    await setBehavior(page, { meetOn: true });
    await go(page, '/en/concierge');
    await page.waitForURL('**/en/concierge');
    await ask(page, 'Where do I see my wallet?');
    await expect(page.getByTestId('concierge-action-page')).toHaveText('Open Wallet');
    // A Meet page only the Android app has: the card goes to the page that says so.
    await ask(page, 'Where are my Meet photos?');
    const card = page.getByTestId('concierge-action-page');
    await expect(card).toHaveText('Open Suskii Meet');
    await card.click();
    await page.waitForURL('**/en/meet');
    await expect(page.getByTestId('meet-landing')).toContainText('are in the Android app');
    expect(errors).toEqual([]);
  });

  // 2026-12-23: tapped while a place was still being looked for, the errand went from the pin before.
  test('Post request waits for the place that is being looked for', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/concierge`);
    await setBehavior(page, { currentUserId: 'user-keza' });
    await page.reload();
    await ask(page, 'Deliver a parcel for me');
    await ask(page, 'Kimironko market, by the bus stop');
    const card = page.getByTestId('concierge-publish-card');
    const post = card.getByTestId('concierge-publish');
    await expect(card.getByTestId('concierge-pin-address')).toContainText('14 KN 3 Avenue, Kigali');
    await expect(post).toBeEnabled();
    await setBehavior(page, { currentUserId: 'user-keza', latencyMs: 1500 });
    await card.getByTestId('map-search').fill('KN 3 Rd');
    await card.getByTestId('map-search').press('Enter');
    await expect(post).toBeDisabled();
    await expect(card.getByTestId('concierge-pin-address')).toContainText('KN 3 Rd, Kigali');
    await expect(post).toBeEnabled();
    expect(errors).toEqual([]);
  });

  // B2: with no saved home and no location allowed, the map has only its default centre, which is
  // nobody's pickup. Post request waits, says why, and comes alive once the pin is really set.
  test('Post request waits for a real pin, never the default centre', async ({ page, context }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(/\/en(\/address)?$/);
    await go(page, '/en/concierge');
    await page.waitForURL('**/en/concierge');
    await ask(page, 'Deliver a parcel for me');
    await ask(page, 'Yaba market, by the bus stop');
    const card = page.getByTestId('concierge-publish-card');
    await expect(card).toBeVisible();
    await expect(card.getByTestId('concierge-publish')).toBeDisabled();
    await expect(card.getByTestId('concierge-pin-choose')).toBeVisible();

    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.2104, longitude: 7.0741 });
    await card.getByTestId('map-use-my-location').click();
    await expect(card.getByTestId('map-fallback')).toContainText('Pickup point set');
    await expect(card.getByTestId('concierge-publish')).toBeEnabled();
    await expect(card.getByTestId('concierge-pin-choose')).toHaveCount(0);
    // Where no address is found, the card stops naming the one of the spot before.
    await expect(card.getByTestId('concierge-pin-address')).toContainText('12 Admiralty Way');
    await setBehavior(page, { offline: true });
    await moveTo(page, 6.2204, 7.0741);
    await card.getByTestId('map-use-my-location').click();
    await expect(card.getByTestId('concierge-pin-address')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // C3 (2026-12-22): the time was ahead when Ask Suskii took it down, and the card did not show it.
  test('Post request says when the time the customer gave has passed', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.4459, longitude: 3.475 });
    const errors = watchErrors(page);
    await page.clock.install({ time: new Date('2026-12-22T09:30:00') });
    await page.goto(`${base}/en/concierge`);
    await ask(page, 'Deliver a parcel for me in an hour');
    await ask(page, 'Yaba market, by the bus stop');
    const card = page.getByTestId('concierge-publish-card');
    await expect(card.getByText('22 Dec 2026, 10:30')).toBeVisible();
    await card.getByTestId('map-use-my-location').click();
    await expect(card.getByTestId('map-fallback')).toContainText('Pickup point set');
    await page.clock.fastForward('01:05:00');
    await card.getByTestId('concierge-publish').click();
    await expect(card.getByTestId('concierge-schedule-error')).toHaveText(
      'That time has already passed. Pick a later one.',
    );
    await expect(page).toHaveURL(`${base}/en/concierge`);
    expect(errors).toEqual([]);
  });

  // 2027-01-01: every answer brings a new card, and each held an errand of its own.
  test('a conversation posts one errand, however often its answer got lost', async ({ page }) => {
    const errors = watchErrors(page);
    const keza = { currentUserId: 'user-keza' };
    await page.goto(`${base}/en/concierge`);
    await setBehavior(page, keza);
    await page.reload();
    await ask(page, 'Deliver a parcel for me');
    await ask(page, 'Kimironko market, by the bus stop');
    const card = page.getByTestId('concierge-publish-card');
    const post = card.getByTestId('concierge-publish');
    await expect(post).toBeEnabled();
    await setBehavior(page, { ...keza, answersLost: true });
    await post.click();
    await expect(card.getByRole('alert')).toHaveText('No connection. Check your network and try again.');
    await setBehavior(page, keza);

    // Something more is said, and the pin is moved on the card that comes with the answer.
    await ask(page, 'Is it ready?');
    await expect(card).toHaveCount(1);
    await card.getByTestId('map-search').fill('KN 3 Rd');
    await card.getByTestId('map-search').press('Enter');
    await expect(card.getByTestId('concierge-pin-address')).toContainText('KN 3 Rd, Kigali');
    await expect(post).toBeEnabled();
    await post.click();
    const itsPage = /\/en\/requests\/(?!new)[^/?]+$/;
    await page.waitForURL(itsPage);

    // Back in the browser, the card of the next errand can be posted too.
    await page.goBack();
    await page.waitForURL('**/en/concierge');
    await ask(page, 'Buy groceries for me');
    await ask(page, 'Kimironko market, gate 2');
    await expect(post).toBeEnabled();
    await post.click();
    await page.waitForURL(itsPage);

    await go(page, '/en/requests');
    await page.waitForURL('**/en/requests');
    const errands = page.getByRole('main').getByRole('link');
    const parcel = errands.filter({ hasText: 'Deliver a parcel for me' });
    await expect(parcel.filter({ hasText: 'Cancelled' })).toHaveCount(1);
    await expect(parcel.filter({ hasNotText: 'Cancelled' })).toHaveCount(1);
    await expect(errands.filter({ hasText: 'Buy groceries for me' })).toHaveCount(1);
    expect(errors).toEqual([]);
  });

  test('Open the form carries what Ask Suskii gathered', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/auth`);
    await page.getByTestId('auth-google').click();
    await page.waitForURL(/\/en(\/address)?$/);
    await go(page, '/en/concierge');
    await page.waitForURL('**/en/concierge');
    await ask(page, 'Deliver a parcel for me');
    await ask(page, 'Let me use the form');
    await page.getByTestId('concierge-action-form').click();
    await page.waitForURL('**/en/requests/new?**');
    await expect(page.locator('#category')).toHaveValue('errands_delivery');
    await expect(page.locator('#description')).toHaveValue('Deliver a parcel for me');
    expect(errors).toEqual([]);
  });
});
