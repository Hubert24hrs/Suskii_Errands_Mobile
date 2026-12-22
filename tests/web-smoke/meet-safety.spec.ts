import { expect, test, type Page } from '@playwright/test';

import {
  MEET_MODERATOR,
  SUPER_ADMIN,
  SUPPORT_AGENT,
  base,
  enterCode,
  row,
  signIn,
} from './console';

// The console's Meet safety page on its demo data (apps/web-admin/src/mocks/meetSafetyData.ts):
// somebody reads a report, takes it and decides it.

async function openMeetSafety(page: Page, email = SUPER_ADMIN) {
  await signIn(page, email);
  await page.getByRole('link', { name: 'Meet safety' }).click();
  // The first visit to a page of a fresh server takes its time on a busy computer.
  const firstVisit = { timeout: 20_000 };
  await expect(page.getByRole('heading', { level: 1, name: 'Meet safety' })).toBeVisible(firstVisit);
  await expect(page.getByRole('row').nth(1)).toBeVisible(firstVisit);
}

async function openReport(page: Page, reason: string, about: string) {
  await row(page, reason, about).getByRole('button', { name: reason }).click();
  const heading = page.getByRole('heading', { level: 2, name: reason });
  await expect(heading).toBeFocused();
}

/** Counts the pictures a page still has an address for. Call it before the first page is opened. */
async function picturesHeld(page: Page) {
  await page.addInitScript(() => {
    const held = new Set<string>();
    const make = URL.createObjectURL.bind(URL);
    const drop = URL.revokeObjectURL.bind(URL);
    URL.createObjectURL = (file) => {
      const url = make(file);
      held.add(url);
      return url;
    };
    URL.revokeObjectURL = (url) => {
      held.delete(url);
      drop(url);
    };
    Object.assign(window, { held });
  });
  return () => page.evaluate(() => (window as unknown as { held: Set<string> }).held.size);
}

async function lookUp(page: Page, accountId: string) {
  await page.getByRole('tab', { name: 'Suspensions' }).click();
  await page.getByLabel('Account number').fill(accountId);
  await page.getByRole('button', { name: 'Find them' }).click();
}

test.describe('console: Meet safety', () => {
  // The console's side menu makes every one of its pages wider than a phone, and there an emulated
  // tap lands beside what it aims at. The phone project still renders the route (smoke.spec.ts).
  test.skip(({ isMobile }) => isMobile, 'the console is wider than a phone');
  test.describe.configure({ timeout: 60_000 });

  test('a report is taken, decided and found under Closed, and leaves no trace of itself', async ({ page }) => {
    await openMeetSafety(page);
    // Whatever the page writes to the browser's log from here on: nothing, so nothing of a report.
    const log: string[] = [];
    page.on('console', (m) => log.push(m.text()));
    page.on('pageerror', (e) => log.push(e.message));

    // The late one about somebody under 18 is on top, and says how late it is.
    await expect(page.getByRole('row').nth(1)).toContainText('Under 18');
    await expect(page.getByRole('row').nth(1)).toContainText('Urgent');
    await expect(page.getByRole('row').nth(1)).toContainText('Overdue by 3 h 10 min');
    await expect(row(page, 'Child safety', 'A message')).toContainText('Due in 1 h 20 min');

    await openReport(page, 'Harassment', 'A message');
    await expect(page.getByText('Answer me. I know which market you go to.')).toBeVisible();
    await expect(page.getByText('No, please stop writing to me.')).toBeVisible();
    await expect(page.getByText('He keeps writing after I said no.')).toBeVisible();
    await expect(page.getByText('27, from the birth date they gave')).toBeVisible();
    await expect(page.getByText('Threats (Taken), ', { exact: false })).toBeVisible();

    // Taking it asks for no code.
    await page.getByRole('button', { name: 'Take it' }).click();
    await page.getByRole('button', { name: 'Take this report' }).click();
    await expect(page.getByText('You have taken this report.')).toBeFocused();
    await expect(page.getByRole('button', { name: 'Take it' })).toHaveCount(0);

    // Every decision says what the person will see before anything is sent, and needs a code.
    await page.getByRole('button', { name: 'Warn', exact: true }).click();
    await expect(page.getByText('A reminder about our guidelines.')).toBeVisible();
    await page.getByRole('button', { name: 'Send the warning' }).click();
    await enterCode(page);
    await expect(page.getByText('The warning is sent. The report is closed.')).toBeFocused();

    await page.getByRole('button', { name: 'Closed' }).click();
    await expect(row(page, 'Harassment', 'Warned')).toBeVisible();

    expect(page.url()).toBe(`${base}/meet-safety`);
    expect(log).toEqual([]);
  });

  test('a suspension that did not close its report says so and can be finished', async ({ page }) => {
    await openMeetSafety(page);
    await openReport(page, 'Unsafe meeting', 'A profile');

    await page.getByRole('button', { name: 'Suspend', exact: true }).click();
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await expect(page.getByText('Write a short note first.')).toBeVisible();
    await page.getByLabel('Note for staff').fill('Followed somebody home after a meeting.');
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await enterCode(page);

    await expect(
      page.getByText('They are suspended, but the report is still open.', { exact: false }),
    ).toBeFocused();
    await expect(page.getByText('Suspended from Meet until', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Close the report' }).click();
    await page.getByRole('button', { name: 'Close the report' }).last().click();
    await expect(page.getByText('The report is closed.')).toBeFocused();
    await page.getByRole('button', { name: 'Closed' }).click();
    await expect(row(page, 'Unsafe meeting', 'Suspended')).toBeVisible();
  });

  test('a report that did close is not called open because the answer was lost', async ({ page }) => {
    await openMeetSafety(page);
    await openReport(page, 'Fake profile', 'A profile');
    await page.getByRole('button', { name: 'Suspend', exact: true }).click();
    await page.getByLabel('Note for staff').fill('Photos of a singer.');
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await enterCode(page);
    await expect(page.getByText('They are suspended. The report is closed.')).toBeFocused();
  });

  test('a super admin closes what a moderator escalated, and both notes stay', async ({ page }) => {
    await openMeetSafety(page);
    await page.getByRole('button', { name: 'Escalated' }).click();
    await openReport(page, 'Scam', 'A message');
    const first = 'Second report for the same thing. Suspended for 30 days, please close it.';
    await expect(page.getByText(first)).toBeVisible();
    // What was done about them before decides what to do now.
    await expect(page.getByText('Asking for money or gifts (Suspended)', { exact: false })).toBeVisible();
    // The moderator's 30 days are too short for the server to close it, so the page says what will.
    await expect(page.getByRole('button', { name: 'Close the report' })).toHaveCount(0);
    await expect(page.getByText('suspend them again for 31 days or more', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Suspend', exact: true }).click();
    await expect(page.getByText('The note already on this report stays with yours.', { exact: false })).toBeVisible();
    await page.getByLabel('Note for staff').fill('Suspended for a month more.');
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await enterCode(page);
    await expect(page.getByText('They are suspended. The report is closed.')).toBeFocused();

    await page.getByRole('button', { name: 'Closed' }).click();
    await openReport(page, 'Scam', 'Suspended');
    await expect(page.getByText(`${first} Suspended for a month more.`)).toBeVisible();
    await expect(page.getByText('You', { exact: true })).toBeVisible();
  });

  test('a child safety report shows the steps first and stays open after a suspension', async ({ page }) => {
    await openMeetSafety(page);
    await openReport(page, 'Child safety', 'A message');

    const steps = page.getByRole('region', { name: 'Do these in order' });
    await expect(steps).toContainText('call the police first');
    await expect(steps).toContainText('Do not download, copy, forward or photograph anything here');
    await expect(steps.getByRole('link')).toHaveAttribute('href', 'https://report.cybertip.org/');
    // Nobody is warned about a child safety report.
    await expect(page.getByRole('button', { name: 'Warn', exact: true })).toHaveCount(0);

    // One message does not show how old somebody is, so the whole profile is there as well.
    const person = page.getByRole('region', { name: 'The person now' });
    await expect(person.getByText('Twelve years at the same workshop')).toBeVisible();
    await expect(person.getByRole('img')).toHaveCount(0);
    await person.getByRole('button', { name: 'Show their photos' }).click();
    await expect(person.getByRole('img')).toHaveCount(2);

    // Sending it to somebody else turns its alarm off, so that is said before it is done.
    await page.getByRole('button', { name: 'Escalate', exact: true }).click();
    await expect(page.getByText('but its alarm stops.', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Suspend', exact: true }).click();
    await expect(page.getByLabel('How long')).toHaveValue('365');
    await expect(page.getByLabel('Reason')).toHaveValue('child_safety');
    await page.getByLabel('Note for staff').fill('Asks for school years.');
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await enterCode(page);
    await expect(page.getByText('They are suspended. The report is still open.')).toBeFocused();
    await expect(page.getByRole('heading', { level: 2, name: 'Child safety' })).toBeVisible();

    // Closing it takes down what was reported, and says so.
    await page.getByRole('button', { name: 'Close the report' }).click();
    await expect(page.getByText('If what was reported is still up, it comes down', { exact: false })).toBeVisible();
    await page.getByRole('button', { name: 'Close the report' }).last().click();
    await expect(page.getByText('The report is closed.')).toBeFocused();
    await page.getByRole('button', { name: 'Closed' }).click();
    await expect(row(page, 'Child safety', 'Suspended')).toBeVisible();
  });

  test('a meet-up support took down is finished here, and the list says who has which report', async ({ page }) => {
    await openMeetSafety(page);
    const report = row(page, 'Child safety', 'A meet-up');
    await expect(report).toContainText('From the Reports page');
    await expect(report).toContainText('Profile hidden for now');
    await openReport(page, 'Child safety', 'A meet-up');

    const evidence = page.getByRole('region', { name: 'What was reported' });
    await expect(evidence).toContainText('Staff took it down on the Reports page.');
    await expect(evidence).toContainText('Swimming for children');
    await expect(evidence).toContainText('Community pool, Yaba');
    // Everybody who reported it for a child, in their own words.
    await expect(evidence).toContainText('He asked which school the children go to.');
    await expect(evidence).toContainText('No parents allowed, it says.');
    // It is down already, so what is left to decide is about its host.
    await expect(page.getByRole('button', { name: 'Remove the content' })).toHaveCount(0);
    await page.getByRole('button', { name: 'Suspend', exact: true }).click();
    await expect(page.getByText('the meet-ups they host are cancelled', { exact: false })).toBeVisible();
    await page.getByRole('button', { name: 'Cancel' }).click();

    await page.getByRole('button', { name: 'Take it' }).click();
    await page.getByRole('button', { name: 'Take this report' }).click();
    await expect(page.getByText('You have taken this report.')).toBeFocused();
    await expect(page.getByText('Taken by you on', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Back to reports' }).click();
    await expect(page.getByRole('columnheader', { name: 'Taken by' })).toHaveCount(0);
    await page.getByRole('button', { name: /^Taken \(\d+\)$/ }).click();
    await expect(page.getByRole('columnheader', { name: 'Taken by' })).toBeVisible();
    await expect(report.getByRole('cell', { name: 'you', exact: true })).toBeVisible();
    await expect(row(page, 'Threats').getByRole('cell', { name: 'Bisi', exact: true })).toBeVisible();
  });

  test('content comes down first, and the person is warned after it', async ({ page }) => {
    await openMeetSafety(page);
    await openReport(page, 'Sexual content', 'A photo');
    await page.getByRole('button', { name: 'Warn', exact: true }).click();
    await expect(page.getByText('To take it down as well, remove it first', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Remove the content' }).click();
    await page.getByRole('checkbox', { name: 'Keep the report open' }).check();
    await page.getByRole('button', { name: 'Remove this content' }).click();
    await enterCode(page);
    await expect(page.getByText('The content is removed. The report is still open.')).toBeFocused();
    await expect(page.getByRole('button', { name: 'Remove the content' })).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Close the report' })).toBeVisible();

    await page.getByRole('button', { name: 'Warn', exact: true }).click();
    await page.getByRole('button', { name: 'Send the warning' }).click();
    await expect(page.getByText('The warning is sent. The report is closed.')).toBeFocused();
  });

  test('a child safety report that names nobody is dismissed with a note when it is dealt with', async ({ page }) => {
    await openMeetSafety(page);
    await openReport(page, 'Child safety', 'Nobody was named');
    await expect(page.getByText('The report does not name anybody.')).toBeVisible();
    // Only the reporter's country is known, and the step says that it is theirs.
    await expect(page.getByRole('region', { name: 'Do these in order' })).toContainText(
      'call the police first: 112 in Nigeria, where the person who reported it has their account',
    );
    await expect(page.getByRole('button', { name: 'Suspend', exact: true })).toHaveCount(0);
    await expect(page.getByText('There is nobody to suspend.', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Dismiss' }).click();
    await page.getByLabel('Note for staff').fill('Called the reporter, who is safe.');
    await page.getByRole('button', { name: 'Dismiss this report' }).click();
    await enterCode(page);
    await expect(page.getByText('Dismissed. The report is closed.')).toBeFocused();
  });

  test('evidence pictures are shown on asking, and close after five minutes or with the report', async ({ page }) => {
    await page.clock.install();
    const held = await picturesHeld(page);
    await openMeetSafety(page);
    await openReport(page, 'Sexual content', 'A photo');
    const picture = page.getByRole('img', { name: 'Picture 1 of 1' });
    await expect(page.getByText('Photo 3 on their profile.')).toBeVisible();
    await expect(picture).toHaveCount(0);
    await page.getByRole('button', { name: 'Show pictures' }).click();
    await expect(picture).toBeVisible();
    await expect(page.locator('a[download]')).toHaveCount(0);
    // It is held in the page's memory, never opened from its link, and really is a picture.
    await expect(picture).toHaveAttribute('src', /^blob:/);
    await expect
      .poll(() => picture.evaluate((img) => (img as HTMLImageElement).naturalWidth))
      .toBeGreaterThan(0);
    expect(await held()).toBe(1);

    await page.clock.fastForward('05:01');
    await expect(picture).toHaveCount(0);
    await expect(page.getByText('The pictures have closed.', { exact: false })).toBeVisible();
    expect(await held()).toBe(0);

    await page.getByRole('button', { name: 'Show pictures' }).click();
    await expect(picture).toBeVisible();
    expect(await held()).toBe(1);
    await page.getByRole('button', { name: 'Hide pictures' }).click();
    await expect(picture).toHaveCount(0);
    expect(await held()).toBe(0);

    await page.getByRole('button', { name: 'Show pictures' }).click();
    await expect(picture).toBeVisible();
    await page.getByRole('tab', { name: 'Reports' }).click();
    await page.getByRole('tab', { name: 'Review' }).click();
    await expect(page.getByRole('button', { name: 'Show pictures' })).toBeVisible();
    await expect(picture).toHaveCount(0);
    expect(await held()).toBe(0);
  });

  test('your own report is somebody else\'s to decide', async ({ page }) => {
    await openMeetSafety(page);
    await openReport(page, 'Something else', 'A profile');
    await expect(page.getByText('You sent this report, or it is about you', { exact: false })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Take it' })).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Dismiss' })).toHaveCount(0);
  });

  test('a Meet moderator suspends for money and the report goes to a super admin', async ({ page }) => {
    await openMeetSafety(page, MEET_MODERATOR);
    await expect(page.getByRole('navigation').getByRole('link')).toHaveText(['Meet selfies', 'Meet safety']);
    // What Meet needs before it opens, and who may try it, is a super admin's.
    await expect(page.getByRole('tab')).toHaveCount(4);
    await openReport(page, 'Asking for money or gifts', 'A message');
    await page.getByRole('button', { name: 'Suspend', exact: true }).click();
    await expect(page.getByLabel('How long').locator('option')).toHaveText(['30 days, the longest you can']);
    await page.getByLabel('Note for staff').fill('Asked for airtime on the first day.');
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await enterCode(page);
    await expect(
      page.getByText('They are suspended. The report is with a super admin now.'),
    ).toBeFocused();
    await expect(page.getByRole('button', { name: 'Dismiss' })).toHaveCount(0);

    await page.getByRole('button', { name: 'Back to reports' }).click();
    await page.getByRole('button', { name: 'Escalated' }).click();
    await expect(row(page, 'Asking for money or gifts', 'A message')).toBeVisible();
  });

  test('a waiting photo says what was found in it, and is refused with a reason', async ({ page }) => {
    await openMeetSafety(page);
    await page.getByRole('tab', { name: 'Content waiting (13)' }).click();
    // What the server put first stays first: somebody who may be under 18, before a late photo.
    await expect(page.getByRole('row').nth(1)).toContainText('Sounds like somebody under 18');
    await expect(page.getByRole('row').nth(1)).toContainText('Urgent');
    await expect(row(page, 'A photo', 'very revealing')).toContainText('Overdue by 25 min');
    await expect(page.getByText('10 more are waiting because somebody reported them.', { exact: false })).toBeVisible();

    await row(page, 'A photo', 'very revealing').getByRole('button').click();
    await expect(page.getByRole('heading', { level: 2, name: 'A photo' })).toBeFocused();
    await expect(page.getByText("Google's check found possible nudity")).toBeVisible();
    await expect(page.getByText('Their first photo', { exact: false })).toBeVisible();
    await expect(page.getByText('Nobody else can see it yet.')).toBeVisible();
    await expect(page.getByRole('img')).toHaveCount(0);
    await page.getByRole('button', { name: 'Show the picture' }).click();
    await expect(page.getByRole('img', { name: 'Its small copy, shown in lists' })).toBeVisible();

    await page.getByRole('button', { name: 'Remove', exact: true }).click();
    await expect(page.getByText('Nobody else gets to see it.')).toBeVisible();
    await page.getByRole('button', { name: 'Remove it' }).click();
    await expect(page.getByText('Choose a reason first.')).toBeVisible();
    await page.getByLabel('What is wrong with it').selectOption({ label: 'Nudity, sexual content or a sexual pose' });
    await page.getByRole('button', { name: 'Remove it' }).click();
    await enterCode(page);
    await expect(page.getByText('Removed. It is off the list.')).toBeFocused();
    await expect(page.getByRole('tab', { name: 'Content waiting (12)' })).toBeVisible();
    await expect(row(page, 'A photo', 'very revealing')).toHaveCount(0);
    expect(page.url()).toBe(`${base}/meet-safety`);
  });

  test('a photo refused because somebody may be under 18 opens an urgent report', async ({ page }) => {
    await openMeetSafety(page);
    await page.getByRole('tab', { name: 'Content waiting' }).click();
    await row(page, 'A photo', 'Not checked automatically: look carefully').getByRole('button').click();
    await expect(page.getByText('One other account has the very same picture.')).toBeVisible();

    await page.getByRole('button', { name: 'Remove', exact: true }).click();
    await page.getByLabel('What is wrong with it').selectOption({ label: 'Somebody in it may be under 18' });
    await expect(page.getByText('Their whole profile is hidden at once', { exact: false })).toBeVisible();
    await page.getByRole('button', { name: 'Remove it' }).click();
    await enterCode(page);
    await expect(page.getByText('An urgent report about them is open now', { exact: false })).toBeFocused();

    await page.getByRole('tab', { name: 'Reports' }).click();
    const report = row(page, 'Under 18', 'A photo');
    await expect(report).toContainText('From our own check');
    await expect(report).toContainText('Profile hidden for now');
    await report.getByRole('button').click();
    await expect(page.getByText('A reviewer refused this photo because the person looks under 18.', { exact: false })).toBeVisible();
  });

  test('a message is judged with the whole profile, and stays open while another tab is read', async ({ page }) => {
    await openMeetSafety(page);
    await page.getByRole('tab', { name: 'Content waiting' }).click();
    await page.getByRole('row').nth(1).getByRole('button').click();
    const urgent = page.getByRole('region', { name: 'They may be under 18' });
    await expect(urgent).toContainText('call the police first: 112 in Rwanda');
    await expect(urgent).toContainText('suspend them first');
    await expect(page.getByText('I finish Senior 5 next year.')).toBeVisible();
    await expect(page.getByText('It is in the chat already', { exact: false })).toBeVisible();
    await expect(page.getByText('Basketball and comics.')).toBeVisible();
    await expect(page.getByText('18, from the birth date they gave')).toBeVisible();

    await page.getByRole('tab', { name: 'Reports' }).click();
    await page.getByRole('tab', { name: 'Content waiting' }).click();
    await expect(page.getByText('I finish Senior 5 next year.')).toBeVisible();

    await page.getByRole('button', { name: 'Allow', exact: true }).click();
    await expect(page.getByText('It stays where it is.')).toBeVisible();
    await page.getByRole('button', { name: 'Allow it' }).click();
    await enterCode(page);
    await expect(page.getByText('Allowed. It is off the list.')).toBeFocused();
  });

  test('a person a count brought here has nothing to take down, and reported content goes to its report', async ({ page }) => {
    await openMeetSafety(page, MEET_MODERATOR);
    await page.getByRole('tab', { name: 'Content waiting' }).click();
    await row(page, 'A person to look at', 'asking for money').getByRole('button').click();
    await expect(page.getByText('There is nothing to take down.', { exact: false })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Remove', exact: true })).toHaveCount(0);
    await page.getByRole('button', { name: 'It is dealt with' }).click();
    await expect(page.getByText('Nothing. It only leaves this list.')).toBeVisible();
    await page.getByRole('button', { name: 'Close it, it is dealt with' }).click();
    await enterCode(page);
    await expect(page.getByText('Closed. It is dealt with.')).toBeFocused();

    await page.getByRole('button', { name: 'Go to the reports' }).click();
    await expect(page.getByRole('tab', { name: 'Reports' })).toHaveAttribute('aria-selected', 'true');
  });

  test('somebody in the Directory is opened here, and their number stays out of the address', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    const menu = (name: string) => page.getByRole('link', { name, exact: true }).click();
    const sent = page.getByRole('button', { name: 'Open them in Meet safety' });
    await menu('Directory');
    await row(page, 'Ngozi Bello').click();
    await expect(page.getByRole('dialog', { name: 'Ngozi Bello' }).getByText('mu-5')).toBeVisible();
    // Time for the answer to come, which is that they are not on Meet.
    await page.waitForTimeout(1_500);
    await expect(sent).toHaveCount(0);
    await page.keyboard.press('Escape');

    await row(page, 'Chidi Eze').click();
    await sent.click();
    const heading = page.getByRole('heading', { level: 2, name: 'Not suspended' });
    await expect(heading).toBeFocused({ timeout: 20_000 });
    await expect(page.getByRole('tab', { name: 'Suspensions' })).toHaveAttribute('aria-selected', 'true');
    await expect(page.getByText('mu-2', { exact: true })).toBeVisible();
    expect(page.url()).toBe(`${base}/meet-safety`);

    // Only this once. By the menu the page starts with the reports.
    await menu('Directory');
    await expect(page.getByRole('heading', { level: 1, name: 'Directory' })).toBeVisible();
    await menu('Meet safety');
    await expect(page.getByRole('tab', { name: 'Reports' })).toHaveAttribute('aria-selected', 'true');
  });

  test('support may not open Meet safety, so the Directory does not send them here', async ({ page }) => {
    await signIn(page, SUPPORT_AGENT);
    await page.getByRole('link', { name: 'Directory', exact: true }).click();
    await row(page, 'Chidi Eze').click();
    // The number is how a colleague who may open it finds them.
    const person = page.getByRole('dialog', { name: 'Chidi Eze' });
    await expect(person.getByText('mu-2')).toBeVisible();
    await expect(person.getByRole('button', { name: 'Copy the account number' })).toBeVisible();
    await page.waitForTimeout(1_500);
    await expect(page.getByRole('button', { name: 'Open them in Meet safety' })).toHaveCount(0);
  });

  test('a second super admin signs a permanent ban, and can lift it with a note', async ({ page }) => {
    await openMeetSafety(page);
    const log: string[] = [];
    page.on('console', (m) => log.push(m.text()));
    page.on('pageerror', (e) => log.push(e.message));

    // Nothing else tells a super admin that a ban waits for them.
    await page.getByRole('tab', { name: 'Suspensions (2 to sign)' }).click();
    const ban = row(page, 'Came back after a ban', 'another member of staff');
    await expect(ban.getByRole('cell').last()).toHaveText('Read it, then sign it');
    await ban.getByRole('button').click();
    await expect(page.getByRole('heading', { level: 2 })).toBeFocused();
    await expect(page.getByRole('heading', { level: 2 })).toContainText('Suspended from Meet until');
    await expect(page.getByText('The same photos and phone', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Sign the permanent ban' }).click();
    await expect(page.getByText('with no end date', { exact: false })).toBeVisible();
    await page.getByRole('button', { name: 'Make the ban permanent' }).click();
    await enterCode(page);
    await expect(page.getByText('The ban is permanent now.')).toBeFocused();
    await expect(page.getByRole('heading', { level: 2, name: 'Banned from Meet for good' })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Suspend', exact: true })).toHaveCount(0);
    await expect(page.getByRole('tab', { name: 'Suspensions (1 to sign)' })).toBeVisible();

    await page.getByRole('button', { name: 'Lift it' }).click();
    await expect(page.getByText('This ends a permanent ban.', { exact: false })).toBeVisible();
    await page.getByRole('button', { name: 'Lift the suspension' }).click();
    await expect(page.getByText('Write a short note first.')).toBeVisible();
    await page.getByLabel('Note for staff').fill('A different person, the phone was sold.');
    await page.getByRole('button', { name: 'Lift the suspension' }).click();
    await expect(page.getByText('The suspension is lifted.')).toBeFocused();
    await expect(page.getByRole('heading', { level: 2, name: 'Not suspended' })).toBeVisible();

    expect(page.url()).toBe(`${base}/meet-safety`);
    expect(log).toEqual([]);
  });

  test('a permanent ban is still signed after the suspension it came with has ended', async ({ page }) => {
    await openMeetSafety(page);
    await page.getByRole('tab', { name: 'Suspensions (2 to sign)' }).click();
    const ban = row(page, 'Under 18', 'Bisi Lawal');
    await expect(ban).toContainText('they may be back on Meet. Read it, then sign it');
    await ban.getByRole('button').click();
    await expect(page.getByRole('heading', { level: 2, name: 'Not suspended' })).toBeFocused();
    await expect(
      page.getByText('This suspension has ended, so they are back on Meet', { exact: false }),
    ).toBeVisible();
    await expect(page.getByRole('button', { name: 'Lift it' })).toHaveCount(0);

    await page.getByRole('button', { name: 'Sign the permanent ban' }).click();
    await expect(page.getByText('Meet closes for them again at once', { exact: false })).toBeVisible();
    await page.getByRole('button', { name: 'Make the ban permanent' }).click();
    await enterCode(page);
    await expect(page.getByText('The ban is permanent now.')).toBeFocused();
    await expect(page.getByRole('heading', { level: 2, name: 'Banned from Meet for good' })).toBeVisible();
  });

  test('a Meet moderator asks for the permanent ban that an urgent report needs', async ({ page }) => {
    await openMeetSafety(page, MEET_MODERATOR);
    await openReport(page, 'Under 18', 'A profile');
    // She has her account in Rwanda, and the moderator may be sitting in Nigeria.
    const steps = page.getByRole('region', { name: 'Do these in order' });
    await expect(steps).toContainText(
      'call the police first: 112 in Rwanda, where the person this is about has their account',
    );
    await expect(steps).toContainText('dial it from a phone in Rwanda');
    await expect(
      page.getByRole('region', { name: 'The person now' }).getByText('Rwanda', { exact: true }),
    ).toBeVisible();
    await expect(steps).toContainText('choose Under 18, and For good as the length');
    await page.getByRole('button', { name: 'Open them in Suspensions' }).click();
    await page.getByRole('button', { name: 'Suspend', exact: true }).click();
    const length = page.getByLabel('How long');
    await page.getByLabel('Reason').selectOption({ label: 'Harassment' });
    await expect(length.getByRole('option', { name: 'For good', exact: false })).toHaveCount(0);
    await page.getByLabel('Reason').selectOption({ label: 'Under 18' });
    await expect(length).toHaveValue('30');
    await length.selectOption({ label: 'For good, once a super admin signs it' });
    await expect(
      page.getByText('Once a super admin signs the ban, it has no end.', { exact: false }),
    ).toBeVisible();
    await page.getByLabel('Note for staff').fill('Says which school year they are in.');
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await enterCode(page);
    await expect(
      page.getByText('The permanent ban waits for a super admin to sign it.', { exact: false }),
    ).toBeFocused();
    await expect(
      page.getByText('You asked to make this permanent, so a super admin has to sign it.'),
    ).toBeVisible();
    await expect(page.getByRole('button', { name: 'Sign the permanent ban' })).toHaveCount(0);

    // The report they came from says so too, and can be closed when every step is done.
    await page.getByRole('tab', { name: 'Review' }).click();
    await expect(page.getByText('Suspended from Meet until', { exact: false })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Close the report' })).toBeVisible();
  });

  test('a super admin asks for a permanent ban and cannot sign it alone', async ({ page }) => {
    await openMeetSafety(page);
    // From what is waiting straight to the person it is about.
    await page.getByRole('tab', { name: 'Content waiting' }).click();
    await page.getByRole('row').nth(1).getByRole('button').click();
    await page.getByRole('button', { name: 'Open them in Suspensions' }).click();
    await expect(page.getByRole('heading', { level: 2, name: 'Not suspended' })).toBeFocused();

    await page.getByRole('button', { name: 'Suspend', exact: true }).click();
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await expect(page.getByText('Choose a reason first.')).toBeVisible();
    const length = page.getByLabel('How long');
    await expect(length).toHaveValue('7');
    // For good is only for what can never be put right, and the longest is where those start.
    await expect(length.getByRole('option', { name: 'For good', exact: false })).toHaveCount(0);
    await page.getByLabel('Reason').selectOption({ label: 'Under 18' });
    await expect(length).toHaveValue('365');
    await length.selectOption({ label: 'For good, once another super admin signs it' });
    await expect(page.getByText('They are suspended now, until', { exact: false })).toBeVisible();
    await page.getByLabel('Note for staff').fill('Says which school year they are in.');
    await page.getByRole('button', { name: 'Suspend them' }).click();
    await enterCode(page);
    await expect(page.getByText('waits for another super admin', { exact: false })).toBeFocused();
    await expect(page.getByText('You asked to make this permanent', { exact: false })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Sign the permanent ban' })).toHaveCount(0);

    await page.getByRole('button', { name: 'Look up somebody else' }).click();
    await expect(row(page, 'Under 18', 'you')).toContainText('Another super admin has to sign it');
  });

  test('a moderator lifts their own suspension and nobody else\'s', async ({ page }) => {
    await openMeetSafety(page, MEET_MODERATOR);
    await lookUp(page, 'nobody');
    await expect(page.getByText('There is no such account in your countries', { exact: false })).toBeVisible();
    await page.getByRole('button', { name: 'Look up somebody else' }).click();
    await expect(page.getByText('Permanent bans to sign')).toHaveCount(0);

    await lookUp(page, 'macc-nelo');
    await expect(page.getByText('A super admin has to sign it.', { exact: false })).toBeVisible();
    await expect(page.getByText('Only a super admin can lift this one.')).toBeVisible();
    await expect(page.getByRole('button', { name: 'Lift it' })).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Correct the birth date' })).toHaveCount(0);
    await page.getByRole('button', { name: 'Look up somebody else' }).click();

    await lookUp(page, 'macc-jude');
    await page.getByRole('button', { name: 'Lift it' }).click();
    await expect(page.getByText('Your Meet access is back.', { exact: false })).toBeVisible();
    await expect(page.getByText('so somebody else should read the appeal', { exact: false })).toBeVisible();
    await page.getByLabel('Note for staff').fill('Said sorry, and it was their first time.');
    await page.getByRole('button', { name: 'Lift the suspension' }).click();
    await enterCode(page);
    await expect(page.getByText('The suspension is lifted.')).toBeFocused();
    await expect(page.getByRole('heading', { level: 2, name: 'Not suspended' })).toBeVisible();
  });

  test('a birth date is corrected on proof, and what an under-18 one does is said first', async ({ page }) => {
    await openMeetSafety(page);
    await lookUp(page, 'macc-gift');
    await expect(page.getByText('Refused as under 18')).toBeVisible();
    await page.getByRole('button', { name: 'Correct the birth date' }).click();
    const date = page.getByLabel('Birth date on the proof');

    const year = new Date().getUTCFullYear();
    await date.fill(`${year - 10}-01-01`);
    await expect(page.getByText('That makes them 10.')).toBeVisible();
    await expect(page.getByText('Meet closes for them at once', { exact: false })).toBeVisible();
    await date.fill(`${year - 30}-01-01`);
    await expect(page.getByText('That makes them 30.')).toBeVisible();
    await expect(page.getByText('Meet takes them as an adult from now on.', { exact: false })).toBeVisible();

    await page.getByRole('button', { name: 'Save the correct date' }).click();
    await expect(page.getByText('Write what proved it first.')).toBeVisible();
    await page.getByLabel('What proved it').fill('National ID card, seen today.');
    await page.getByRole('button', { name: 'Save the correct date' }).click();
    await enterCode(page);
    await expect(page.getByText('Saved. Meet takes them as 30 years old now.')).toBeFocused();
    await expect(page.getByText('30, corrected by staff')).toBeVisible();
  });

  test('an appeal about a photo finds the photo, the reason and who refused it', async ({ page }) => {
    await openMeetSafety(page);
    await lookUp(page, 'macc-eric');
    const photos = page.getByRole('region', { name: 'Photos we refused' });
    await expect(photos.getByText('A phone number, name on another app, link or code')).toBeVisible();
    await expect(photos.getByText('by Bisi Lawal.', { exact: false })).toBeVisible();
    await expect(photos.getByText('The picture itself is erased.')).toBeVisible();
    await photos.getByRole('button', { name: 'Show the picture' }).click();
    await expect(photos.getByRole('img')).toHaveCount(2);
  });

  test('the opening checklist says what is missing, and a tick needs a note and a code', async ({ page }) => {
    await openMeetSafety(page);
    await page.getByRole('tab', { name: 'Opening checklist' }).click();
    const missing = (goal: string) => page.getByRole('region', { name: goal, exact: true });
    const meet = missing('To open Meet to everybody');
    const plans = missing('To let everybody buy plans');
    await expect(meet.getByText('4 things are missing:')).toBeVisible();
    await expect(plans.getByText('5 things are missing:')).toBeVisible();
    // Kept apart, so nobody waits for what this launch does not need.
    await expect(
      page.getByRole('region', { name: 'Not needed now' }).getByText('The terms for virtual coins are decided'),
    ).toBeVisible();

    const form = "Google's child safety form is filled in";
    await meet.getByRole('button', { name: form }).click();
    await expect(page.getByRole('heading', { name: form })).toBeFocused();
    await page.getByRole('button', { name: `Tick it: ${form}` }).click();
    await page.getByRole('button', { name: 'Tick this' }).click();
    await expect(page.getByText('Write what you checked first.')).toBeVisible();
    await page.getByLabel('What you checked').fill('The form is not shown for our category.');
    await page.getByRole('button', { name: 'Tick this' }).click();
    await enterCode(page);
    await expect(page.getByText('It is ticked.', { exact: true })).toBeFocused();
    await expect(meet.getByText('3 things are missing:')).toBeVisible();
    const line = page.getByRole('listitem').filter({ has: page.getByRole('heading', { name: form }) });
    await expect(line.getByText('Ticked by you on', { exact: false })).toBeVisible();
    await expect(line.getByText('Note: The form is not shown for our category.')).toBeVisible();

    // A page of ours has to be published as well, and the tick alone does not do that.
    await page.getByRole('button', { name: 'Tick it: The public child safety page opens' }).click();
    await page.getByLabel('What you checked').fill('Opened it again.');
    await page.getByRole('button', { name: 'Tick this' }).click();
    await expect(page.getByText('and it still counts as missing', { exact: false })).toBeFocused();
    await expect(meet.getByText('3 things are missing:')).toBeVisible();

    // What the system finds out by itself has nothing to press.
    await expect(page.getByRole('heading', { name: 'New photos do not pile up' })).toBeVisible();
    await expect(page.getByRole('button', { name: 'New photos do not pile up' })).toHaveCount(0);

    // Taking one away counts wherever it is needed.
    await page.getByRole('button', { name: 'Take the tick away: The data is copied every day' }).click();
    await page.getByLabel('Why').fill('The newest copy is four days old.');
    await page.getByRole('button', { name: 'Take this tick away' }).click();
    await expect(page.getByText('The tick is gone.')).toBeFocused();
    await expect(meet.getByText('4 things are missing:')).toBeVisible();
    await expect(plans.getByText('6 things are missing:')).toBeVisible();
  });

  test('a tester is added by account number and taken off the list again', async ({ page }) => {
    await openMeetSafety(page);
    await page.getByRole('tab', { name: 'Testers' }).click();
    await expect(row(page, 'Ada Okafor')).toContainText('Checks photos on a small phone.');
    await expect(row(page, 'No name')).toContainText('by another member of staff');

    await page.getByRole('button', { name: 'Add a tester' }).click();
    const account = page.getByLabel('Account number');
    await page.getByRole('button', { name: 'Add them' }).click();
    await expect(page.getByText('Enter an account number first.')).toBeVisible();
    await account.fill('mu-1');
    await page.getByRole('button', { name: 'Add them' }).click();
    await expect(page.getByText('They are on the list already.')).toBeVisible();
    await account.fill('mu-200');
    await page.getByRole('button', { name: 'Add them' }).click();
    await enterCode(page);
    await expect(page.getByText('There is no such account. Check the number.')).toBeFocused();
    await account.fill('mu-2');
    await page.getByRole('textbox', { name: /^Note/ }).fill('Speaks Pidgin.');
    await page.getByRole('button', { name: 'Add them' }).click();
    await expect(page.getByText('They are a tester now.')).toBeFocused();
    await expect(row(page, 'Chidi Eze')).toContainText('Speaks Pidgin.');
    await expect(row(page, 'Chidi Eze')).toContainText('by you');

    await page.getByRole('button', { name: 'Take off the list: Chidi Eze' }).click();
    await page.getByRole('button', { name: 'Take Chidi Eze off the list' }).click();
    await expect(page.getByText('They are not a tester any more.')).toBeFocused();
    await expect(page.getByRole('row').filter({ hasText: 'Chidi Eze' })).toHaveCount(0);
  });

  test('the tabs and the reports answer to the keyboard', async ({ page }) => {
    await openMeetSafety(page);
    await page.getByRole('tab', { name: 'Reports' }).focus();
    await page.keyboard.press('ArrowRight');
    await expect(page.getByRole('tab', { name: 'Review' })).toBeFocused();
    await expect(page.getByText('No report is open.')).toBeVisible();
    await page.keyboard.press('ArrowRight');
    await expect(page.getByRole('tab', { name: 'Content waiting' })).toBeFocused();
    await page.keyboard.press('ArrowRight');
    await expect(page.getByRole('tab', { name: 'Suspensions' })).toBeFocused();
    await page.keyboard.press('End');
    await expect(page.getByRole('tab', { name: 'Testers' })).toBeFocused();
    await page.keyboard.press('Home');
    await expect(page.getByRole('tab', { name: 'Reports' })).toBeFocused();

    await row(page, 'Fake profile', 'A profile').getByRole('button').focus();
    await page.keyboard.press('Enter');
    await expect(page.getByRole('heading', { level: 2, name: 'Fake profile' })).toBeFocused();

    // Cancelling gives the focus back to what opened the question.
    await page.getByRole('button', { name: 'Escalate', exact: true }).click();
    await page.getByRole('button', { name: 'Cancel' }).click();
    await expect(page.getByRole('button', { name: 'Escalate', exact: true })).toBeFocused();
  });
});
