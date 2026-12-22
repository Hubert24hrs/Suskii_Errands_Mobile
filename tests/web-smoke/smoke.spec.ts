import { expect, test, type BrowserContext, type Page } from '@playwright/test';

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
    await page.goto(`${base}/en/referrals?code=k7mnp2qr`);
    await expect(page.getByTestId('referral-invite-code')).toHaveText('K7MNP2QR');
    await expect(page.getByTestId('referral-rewards-note')).toContainText('Referral rewards are not paid');
    // Network idle, so the page has hydrated and had its chance to show the text.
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

  test('join a meet-up, then host one', async ({ page, context }) => {
    await context.grantPermissions(['geolocation']);
    await context.setGeolocation({ latitude: 6.455, longitude: 3.394 });
    const errors = watchErrors(page);
    await page.goto(`${base}/en/meet`);
    await page.getByTestId('meet-card-meet-1').click();
    await page.getByTestId('meet-join').click();
    await expect(page.getByTestId('meet-leave')).toBeVisible();
    await expect(page.getByText("Who's going")).toBeVisible();

    await page.goto(`${base}/en/meet`);
    await page.getByTestId('meet-create').click();
    await page.getByTestId('meet-title').fill('Sunday picnic');
    await page.getByTestId('meet-venue').fill('Muri Okunola Park');
    await page.getByTestId('meet-locate').click();
    await expect(page.getByText('Venue location set')).toBeVisible();
    await page.getByTestId('meet-publish').click();
    await expect(page.getByRole('heading', { name: 'Sunday picnic' })).toBeVisible();
    await expect(page.getByTestId('meet-cancel')).toBeVisible();
    expect(errors).toEqual([]);
  });

  // Meet v5 (M1-PR11): the 1.4.0 address of a meet-up redirects to Events, and the account page
  // says plainly when Meet is not on (the mock has it off, as for every non-tester).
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
      page.getByText('https://suskiierrand.com/en/referrals?code=ADA-7K2', { exact: true }),
    ).toBeVisible();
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
    '/en/referrals': (page: Page) => page.getByTestId('referrals-rewards-note'),
  } as const;

  test('on: both home cards, both pages and the code box on the pay page', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en`);
    await expect(card(page, 'Promos')).toBeVisible();
    await expect(card(page, 'Referrals')).toBeVisible();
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
    await expect(card(page, 'Referrals')).toHaveCount(0);
    await push(page, '/en/requests/req-7/pay');
    // The ways to pay are drawn from the same bootstrap, so the box had its chance to show.
    await expect(page.locator('[data-testid^="pay-method-"]').first()).toBeVisible();
    await expect(page.getByPlaceholder('Enter promo code')).toHaveCount(0);
    expect(errors).toEqual([]);
  });

  // One switch off at a time. The two tests above turn both on or both off, so neither would
  // notice a page or a card that answers to the other one's switch.
  for (const [off, gone, kept] of [
    ['promos', { path: '/en/promos', card: 'Promos' }, { path: '/en/referrals', card: 'Referrals' }],
    ['referrals', { path: '/en/referrals', card: 'Referrals' }, { path: '/en/promos', card: 'Promos' }],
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

// 2026-12-20: Share live trip on the tracking page is behind the `trip_share` switch, which a
// real server does not send, so it is off there: it returns no link while it has no address for
// a public page to show one, so there the button could only fail. The mock sends the switch on
// and makes a link.
// req-8 is paid and held, a state in which the tracking page draws its plot and this button.
test.describe('customer: Share live trip behind its switch', () => {
  const base = `http://127.0.0.1:${apps.customer.port}`;
  const shareButton = (page: Page) => page.getByRole('button', { name: 'Share live trip' });

  test('on: the button makes a link to copy', async ({ page }) => {
    const errors = watchErrors(page);
    await page.goto(`${base}/en/requests/req-8/track`);
    await shareButton(page).click();
    await expect(page.getByText('https://track.suskii.invalid/t/req-8', { exact: true })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Copy link' })).toBeVisible();
    expect(errors).toEqual([]);
  });

  test('off: the tracking page has no share button', async ({ page }) => {
    const errors = watchErrors(page);
    await page.addInitScript(() =>
      window.localStorage.setItem('suskii.mock.switchesOff', 'trip_share'),
    );
    await page.goto(`${base}/en`);
    // The Referrals card is drawn from the bootstrap, so once it shows the switches are in, and
    // the page opened next reads them from the same answer.
    await expect(page.getByRole('heading', { name: 'Referrals', exact: true })).toBeVisible();
    await page.evaluate(() =>
      (window as unknown as { next: { router: { push(u: string): void } } }).next.router.push(
        '/en/requests/req-8/track',
      ),
    );
    // The plot is drawn in the same block as the button, so the button had its chance to show.
    await expect(page.getByRole('img', { name: 'Live tracking' })).toBeVisible();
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
    await page.getByTestId('job-start').click();
    await page.getByTestId('job-arrived').click();
    await page.getByTestId('pin-input-pickup').fill('111111');
    await page.getByTestId('pin-verify-pickup').click();
    await expect(page.getByText('Wrong PIN. 4 attempts left.')).toBeVisible();
    await page.getByTestId('pin-input-pickup').fill('428135');
    await page.getByTestId('pin-verify-pickup').click();
    await expect(page.getByTestId('job-proofs')).toBeVisible();

    await page.getByTestId('job-complete').click();
    await expect(page.getByText('Add the required proof before marking the job complete.')).toBeVisible();
    await page
      .locator('[data-testid^="proof-input-"]')
      .first()
      .setInputFiles({ name: 'proof.jpg', mimeType: 'image/jpeg', buffer: Buffer.from([0xff, 0xd8, 0xff, 0xd9]) });
    await expect(page.getByText('Proof added.')).toBeVisible();
    await page.getByTestId('pin-input-delivery').fill('428135');
    await page.getByTestId('pin-verify-delivery').click();
    await expect(page.getByTestId('pin-delivery').getByText('PIN verified.')).toBeVisible();
    await page.getByTestId('job-complete').click();
    await expect(page.getByText('Waiting for the customer to confirm the job is done.')).toBeVisible();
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

  test('tools, business invitation and a state from the dropdown', async ({ page }) => {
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
    await go(page, '/en/provider/onboarding');
    await page.getByTestId('onboarding-state').selectOption('kano');
    await page.getByTestId('onboarding-save').click();
    // From onboarding the documents open with their first run "Skip for now" (2026-12-01).
    await page.waitForURL('**/en/provider/verification?firstRun=1');
    await expect(page.getByTestId('kyc-steps')).toBeVisible();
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

  // 2026-12-08: withdrawals go to the default account, and adding an account makes the new,
  // unchecked one the default. The sheet warned only when no account at all was verified, so it
  // stayed silent here and the server refused. The mock checks a new account in three seconds.
  test('a new default payout account is checked before a withdrawal can use it', async ({ page }) => {
    const errors = watchErrors(page);
    await signIn(page);
    await go(page, '/en/wallet/payout-accounts');
    await page.getByTestId('payout-add').click();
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
    await expect(page.getByTestId('auth-error')).toHaveText(
      'That email or password is not right. Try again or use Forgot password.',
    );
    await page.getByTestId('auth-forgot').click();
    await page.getByTestId('auth-email').fill('ada@example.com');
    await page.getByTestId('auth-submit').click();
    await expect(page.getByTestId('auth-subtitle')).toContainText('If ada@example.com has a Suskii account');
    await page.getByTestId('auth-code').fill('123456');
    await page.getByTestId('auth-new-password').fill('newpass2026');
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
    await page.getByTestId('address-allow').click();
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
    await page.getByTestId('address-allow').click();
    await expect(page.getByTestId('address-denied')).toBeVisible();
    await page.getByTestId('address-skip').click();
    await page.waitForURL(`${base}/en`);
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
