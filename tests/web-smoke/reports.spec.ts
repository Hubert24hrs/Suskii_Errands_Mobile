import { expect, test, type Page } from '@playwright/test';

import { COUNTRY_ADMIN, SUPER_ADMIN, SUPPORT_AGENT, base, row, signIn } from './console';

// The console's Reports page on its demo data (apps/web-admin/src/mocks/userReportsData.ts): what
// people reported about errands and meet-ups, and what the filter found in what they wrote.

async function openReports(page: Page, email: string) {
  await signIn(page, email);
  await page.getByRole('link', { name: 'Reports', exact: true }).click();
  // The first visit to a page of a fresh server takes its time on a busy computer.
  const firstVisit = { timeout: 20_000 };
  await expect(page.getByRole('heading', { level: 1, name: 'Reports' })).toBeVisible(firstVisit);
  await expect(page.getByRole('row').nth(1)).toBeVisible(firstVisit);
}

async function open(page: Page, what: string, about: string) {
  await row(page, what, about).getByRole('button', { name: what }).click();
  await expect(page.getByRole('heading', { level: 2, name: what })).toBeFocused();
}

const press = (page: Page, name: string) => page.getByRole('button', { name, exact: true }).click();
const tab = (page: Page, name: string) => page.getByRole('tab', { name });

test.describe('console: Reports', () => {
  // As in meet-safety.spec.ts: the console is wider than a phone, and smoke.spec.ts renders the
  // route there.
  test.skip(({ isMobile }) => isMobile, 'the console is wider than a phone');
  test.describe.configure({ timeout: 60_000 });

  test('support takes a meet-up reported for child safety and removes it, and it leaves no trace', async ({ page }) => {
    await openReports(page, SUPPORT_AGENT);
    const log: string[] = [];
    page.on('console', (m) => log.push(m.text()));
    page.on('pageerror', (e) => log.push(e.message));

    // One line for the meet-up, above everything else, although its first report was for spam.
    await expect(tab(page, 'Reported by people (5)')).toHaveAttribute('aria-selected', 'true');
    const first = page.getByRole('row').nth(1);
    await expect(first).toContainText('Child safety');
    await expect(first).toContainText('2 reports');
    await expect(first).toContainText('Meet-up: Free holiday lessons');
    await open(page, 'Child safety', 'Free holiday lessons');

    // Support does what support can do. NCMEC is for the super admin they tell.
    const steps = page.getByRole('region', { name: 'Do these in order' });
    await expect(steps).toContainText('call the police first: 112 in Nigeria and in Rwanda');
    await expect(steps).toContainText('Tell a super admin at once, with the report number only');
    await expect(steps.getByRole('link')).toHaveCount(0);
    const reported = page.getByRole('region', { name: 'What people reported' });
    await expect(reported).toContainText('This was posted three times today.');
    await expect(reported).toContainText('He asks children to come alone to a hostel.');
    await expect(page.getByRole('region', { name: 'What it says' })).toContainText('Unity Hostel');

    const actions = page.getByRole('region', { name: 'What to do' });
    await expect(actions).toContainText('All 2 reports about it are decided together.');
    // What removing does is said before anybody presses it.
    await expect(actions).toContainText(
      'The meet-up is cancelled at once, and the people going are told.',
    );
    await press(page, 'Take it');
    await press(page, 'Take this report');
    await expect(actions.getByRole('status')).toHaveText('You have taken it.');
    await expect(actions.getByRole('status')).toBeFocused();
    await expect(page.getByRole('button', { name: 'Take it' })).toHaveCount(0);
    await expect(page.getByText('Somebody on the staff has taken it.')).toBeVisible();

    await press(page, 'Remove');
    await expect(actions).toContainText('It does not say what came down, or why.');
    await press(page, 'Remove it');
    // The number is said once more, because the report is off the page now.
    await expect(page.getByRole('status')).toHaveText(
      'Removed, and the report is closed. Its number is urep-lesson-2. NCMEC and the owner need it.',
    );
    await expect(tab(page, 'Reported by people (4)')).toBeVisible();
    await expect(page.getByText('Free holiday lessons')).toHaveCount(0);

    expect(page.url()).toBe(`${base}/reports`);
    expect(log).toEqual([]);
  });

  test('support does not decide a report they sent', async ({ page }) => {
    await openReports(page, SUPPORT_AGENT);
    await open(page, 'Harassment', 'Rooftop party');
    const actions = page.getByRole('region', { name: 'What to do' });
    await expect(actions).toContainText('You sent this report, so somebody else has to decide it.');
    await expect(actions.getByRole('button')).toHaveCount(0);
    await expect(page.getByText('It is cancelled already.')).toBeVisible();
  });

  test('a country admin closes reports that have nothing to remove, with a note', async ({ page }) => {
    await openReports(page, COUNTRY_ADMIN);
    await open(page, 'Scam', 'Collect my medicine');
    await expect(page.getByRole('link', { name: 'Open the errand in Jobs' })).toHaveAttribute(
      'href',
      '/jobs/job-4',
    );
    const actions = page.getByRole('region', { name: 'What to do' });
    await expect(actions.getByRole('button', { name: 'Remove' })).toHaveCount(0);
    await press(page, 'Mark as dealt with');
    await press(page, 'Close it as dealt with');
    await expect(actions.getByRole('alert')).toHaveText('Write a short note first.');
    await page.getByRole('textbox', { name: /^Note for staff/ }).fill('The provider paid it back.');
    await press(page, 'Close it as dealt with');
    await expect(page.getByRole('status')).toHaveText('The report is closed as dealt with.');

    // A reason the page has no words for is still a report, and a person may be all it names.
    await open(page, 'Something else', 'A person');
    await expect(page.getByText('The report names a person and no errand')).toBeVisible();
    await press(page, 'Dismiss');
    await page.getByRole('textbox', { name: /^Note for staff/ }).fill('A call that went badly.');
    await press(page, 'Dismiss this report');
    await expect(page.getByRole('status')).toHaveText('Dismissed. The report is closed.');
    await expect(tab(page, 'Reported by people (3)')).toBeVisible();
  });

  test('what the filter found is read, then allowed or removed, with the keyboard alone', async ({ page }) => {
    await openReports(page, SUPER_ADMIN);
    await tab(page, 'Reported by people').focus();
    await page.keyboard.press('ArrowRight');
    await expect(tab(page, 'Found by our filter (7)')).toBeFocused();

    // An innocent errand: somebody going to the police about something stolen.
    await row(page, 'An errand', 'Something stolen').getByRole('button').press('Enter');
    await expect(page.getByRole('heading', { level: 2, name: 'An errand' })).toBeFocused();
    await expect(page.getByText('My passport was stolen.')).toBeVisible();
    const actions = page.getByRole('region', { name: 'What to do' });
    await expect(actions).toContainText('Somebody has agreed to do this errand, so it goes on');
    const allow = actions.getByRole('button', { name: 'Allow', exact: true });
    await allow.press('Enter');
    await expect(actions).toContainText('something new in the app, and nothing more');
    await actions.getByRole('button', { name: 'Cancel' }).press('Enter');
    await expect(allow).toBeFocused();
    await allow.press('Enter');
    await actions.getByRole('button', { name: 'Allow it' }).press('Enter');
    await expect(page.getByRole('status')).toHaveText('Allowed. It is off the list.');

    await row(page, 'A chat message', 'Asks to pay outside the app').getByRole('button').press('Enter');
    await expect(page.getByText('Cancel the job and pay me outside the app')).toBeVisible();
    await actions.getByRole('button', { name: 'Remove', exact: true }).press('Enter');
    await expect(actions).toContainText('The other person can no longer read it.');
    await actions.getByRole('button', { name: 'Remove it' }).press('Enter');
    await expect(page.getByRole('status')).toHaveText('Removed. It is off the list.');
    await expect(tab(page, 'Found by our filter (5)')).toBeVisible();

    // The filter also reads the private note about the place, which staff are not shown.
    await row(page, 'An errand', 'A phone number').getByRole('button').press('Enter');
    await expect(page.getByText('That note is private, so it is not shown here.')).toBeVisible();
  });
});
