import { expect as baseExpect, test, type Page } from '@playwright/test';

import { picturesHeld } from './console';
import { apps } from './playwright.config';

// The staff console on its demo data (apps/web-admin/src/mocks): what a person meets on the page,
// where the answer is not in a function with a test of its own. The demo keeps its session in
// memory, so a journey signs in once and moves by the links.
const base = `http://127.0.0.1:${apps.admin.port}`;

// The first visit to each page of a fresh server takes its time.
const expect = baseExpect.configure({ timeout: 20_000 });

const SUPER_ADMIN = 'amina@suskii.africa';
const SUPPORT = 'kojo@suskii.africa';
const FINANCE = 'zainab@suskii.africa';
/** Finance for Rwanda only. */
const FINANCE_RW = 'keza@suskii.africa';

const lockedOut = /Ask the owner, or whoever holds the Supabase dashboard, to follow runbook RB-01/;

async function signIn(page: Page, email: string) {
  await page.goto(`${base}/sign-in`, { waitUntil: 'domcontentloaded' });
  await page.getByLabel('Work email').fill(email);
  await page.getByLabel('Password').fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByLabel('6-digit code').fill('123456');
  await page.getByRole('button', { name: 'Verify and continue' }).click();
  await expect(page.getByRole('heading', { level: 1, name: 'Dashboard' })).toBeVisible();
}

async function open(page: Page, menu: string, title: string) {
  await page.getByRole('navigation').getByRole('link', { name: menu, exact: true }).click();
  await expect(page.getByRole('heading', { level: 1, name: title })).toBeVisible();
}

/** The authenticator code, asked for before the first sensitive action. */
async function enterCode(page: Page) {
  const prompt = page.getByRole('dialog', { name: 'Confirm it is you' });
  await prompt.getByLabel('6-digit code').fill('123456');
  await prompt.getByRole('button', { name: 'Confirm and continue' }).click();
  await expect(prompt).toHaveCount(0);
}

test.describe('console: what staff read and can press', () => {
  // The side menu makes every console page wider than a phone, and there an emulated tap lands
  // beside what it aims at. The phone project still renders the routes (smoke.spec.ts).
  test.skip(({ isMobile }) => isMobile, 'the console is wider than a phone');
  test.describe.configure({ timeout: 60_000 });

  test('an ID is opened whole, decided half by half, and does not stay on the screen', async ({ page }) => {
    const held = await picturesHeld(page);
    await page.clock.install();
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Verification', 'Verification');
    // One line for each person. It opens the ID and decides nothing.
    const row = page.getByRole('row').filter({ hasText: 'Ngozi Bello' });
    await expect(row).toHaveCount(1);
    await expect(row).toContainText('Number and photo');
    await expect(page.getByRole('table').getByRole('button', { name: /Approve|Reject/ })).toHaveCount(0);
    await row.getByRole('button', { name: 'Open' }).click();
    await enterCode(page);

    // The number and the photo side by side, and what nobody was asked for is said.
    const id = page.getByRole('dialog', { name: 'Ngozi Bello' });
    const number = id.getByTestId('id-number');
    await expect(number).toHaveText('12345678901');
    await expect(id.getByTestId('id-half-number')).toContainText('National Identification Number (NIN)');
    await expect(id.getByText('Not given')).toHaveCount(3);
    const photo = id.getByTestId('verification-document');
    const picture = photo.locator('img');
    await expect.poll(() => picture.evaluate((img: HTMLImageElement) => img.naturalWidth)).toBeGreaterThan(0);
    const [left, right] = [await id.getByTestId('id-half-number').boundingBox(), await id.getByTestId('id-half-photo').boundingBox()];
    expect(right!.x).toBeGreaterThanOrEqual(left!.x + left!.width);
    // The file itself, not an address that could be copied, and larger when it is pressed.
    await expect(id).not.toContainText('://');
    const width = async () => (await picture.boundingBox())!.width;
    const small = await width();
    await photo.click();
    await expect(photo).toHaveAttribute('aria-pressed', 'true');
    expect(await width()).toBeGreaterThan(small);

    // The tab was left and comes back: what is read again then are the lists.
    await page.evaluate(() => {
      document.dispatchEvent(new Event('visibilitychange'));
      window.dispatchEvent(new Event('focus'));
    });

    // A minute later nobody's ID is left on the screen or in the page.
    await page.clock.fastForward('01:01');
    await expect(photo).toHaveCount(0);
    await expect(number).toHaveCount(0);
    await expect(id.getByText('The 60 seconds are over.')).toBeVisible();
    expect(await held()).toBe(0);
    await id.getByRole('button', { name: 'Open the ID again' }).click();
    await expect(number).toHaveText('12345678901');

    // Escape closes the window on top only.
    await id.getByRole('button', { name: 'Reject: ID number' }).click();
    const reject = page.getByRole('dialog', { name: 'Reject the ID number' });
    await expect(reject.getByRole('button', { name: 'Reject' })).toBeDisabled();
    await reject.getByLabel('Reason').selectOption({ label: 'Document unreadable' });
    await expect(reject).toContainText('The number and a new photo.');
    await reject.getByLabel('Reason').selectOption({ label: 'Details do not match' });
    await expect(reject).toContainText('The number. The photo they sent stays.');
    await page.keyboard.press('Escape');
    await expect(reject).toHaveCount(0);
    await expect(id).toBeVisible();

    await id.getByRole('button', { name: 'Approve: ID number' }).click();
    await expect(page.getByText('Ngozi Bello: the ID number is approved.')).toBeVisible();
    await expect(number).toBeVisible();
    await id.getByRole('button', { name: 'Approve: ID photo' }).click();
    await expect(id).toHaveCount(0);
    await expect(page.getByText('Ngozi Bello: the ID number and the photo are approved.')).toBeVisible();
    expect(await held()).toBe(0);
    await expect(row).toHaveCount(0);
    await page.getByRole('tab', { name: 'Decided' }).click();
    await expect(row).toHaveCount(2);

    // It was opened twice, by two presses, and the log has each time once.
    await open(page, 'Audit log', 'Audit log');
    await expect(page.getByRole('row').filter({ hasText: 'mu-5:government_id' })).toHaveCount(2);
    await expect(page.getByRole('row').filter({ hasText: 'mu-5/id.jpg' })).toHaveCount(2);
  });

  test('a number without its photo says so, and there is no button that would be refused', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Verification', 'Verification');
    const waits = page.getByRole('row').filter({ hasText: 'Chidi Eze' });
    await expect(waits).toContainText('No photo yet');
    await expect(waits).toContainText('Waits for the person');
    await waits.getByText('Chidi Eze').click();
    await enterCode(page);
    const id = page.getByRole('dialog', { name: 'Chidi Eze' });
    await expect(id.getByTestId('id-number')).toBeVisible();
    await expect(id.getByTestId('id-half-number')).toContainText('No photo yet, so there is nothing to compare this number with.');
    await expect(id.getByRole('button', { name: 'Approve: ID number' })).toBeDisabled();
    await expect(id.getByRole('button', { name: 'Reject: ID number' })).toBeEnabled();
    await expect(id.getByTestId('id-half-photo').getByRole('button')).toHaveCount(0);
  });

  test('a passport that is on file twice is a warning, and a new one can follow a photo that ran out', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Verification', 'Verification');
    await page.getByRole('row').filter({ hasText: 'Otieno Ouma' }).getByRole('button', { name: 'Open' }).click();
    await enterCode(page);
    const twice = page.getByRole('dialog', { name: 'Otieno Ouma' });
    await expect(twice.getByTestId('id-other-account')).toContainText('This number is also on file for another account');
    await expect(twice.getByTestId('id-half-number')).toContainText('Uganda');
    await expect(twice.getByTestId('id-half-number')).toContainText('4 March 1992');
    await expect(twice.getByRole('button', { name: 'Approve: ID number' })).toBeEnabled();
    await twice.getByRole('button', { name: 'Close' }).click();
    await expect(twice).toHaveCount(0);

    await page.getByRole('row').filter({ hasText: 'Yaw Darko' }).getByRole('button', { name: 'Open' }).click();
    const old = page.getByRole('dialog', { name: 'Yaw Darko' });
    await expect(old).toContainText('The person did not name a country. This is the country of their account.');
    await old.getByRole('button', { name: 'Reject: ID photo' }).click();
    const reject = page.getByRole('dialog', { name: 'Reject the ID photo' });
    await reject.getByLabel('Reason').selectOption({ label: 'Document expired' });
    await expect(reject).toContainText('Its approval is taken back together with the photo');
    await reject.getByRole('button', { name: 'Reject' }).click();
    await expect(old).toHaveCount(0);
    await page.getByRole('tab', { name: 'Decided' }).click();
    const both = page.getByRole('row').filter({ hasText: 'Yaw Darko' }).filter({ hasText: 'Document expired' });
    await expect(both).toHaveCount(2);
  });

  test('an approval is taken back from the list of decisions, which says first what follows', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Verification', 'Verification');
    await page.getByRole('tab', { name: 'Decided' }).click();
    const approved = page.getByRole('row').filter({ hasText: 'Emeka Obi' }).filter({ hasText: 'ID number' });
    await expect(approved).toContainText('Femi Adebayo');
    await approved.getByRole('button', { name: 'Take back this approval' }).click();
    await enterCode(page);
    const dialog = page.getByRole('dialog', { name: 'Take back this approval' });
    await expect(dialog).toContainText('The person is no longer verified and cannot send offers until a new ID is approved.');
    await expect(dialog).toContainText('the customer gets all of it back');
    await expect(dialog.getByRole('button', { name: 'Take it back' })).toBeDisabled();
    await dialog.getByLabel('Reason').selectOption({ label: 'Details do not match' });
    await dialog.getByRole('button', { name: 'Take it back' }).click();
    await expect(page.getByText('Emeka Obi: the approval is taken back.')).toBeVisible();
    await expect(approved).toContainText('Rejected');
    await expect(approved).toContainText('Details do not match');
    await expect(approved.getByRole('button', { name: 'Take back this approval' })).toHaveCount(0);
  });

  test('every other step is decided in its own panel too', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Verification', 'Verification');
    await page.getByRole('tab', { name: /^Provider details/ }).click();
    await expect(page.getByRole('table').getByRole('button', { name: /Approve|Reject/ })).toHaveCount(0);
    await page.getByRole('row').filter({ hasText: 'Otieno Ouma' }).getByRole('button', { name: 'Open' }).click();
    const drawer = page.getByRole('dialog', { name: 'Otieno Ouma' });
    await drawer.getByRole('button', { name: 'Show details' }).click();
    await enterCode(page);
    await expect(drawer.getByText('Grace Wambui')).toBeVisible();
    await drawer.getByRole('button', { name: 'Hide details' }).click();
    await expect(drawer.getByText('Grace Wambui')).toHaveCount(0);
    await drawer.getByRole('button', { name: 'Approve' }).click();
    await expect(drawer).toHaveCount(0);
    await page.getByRole('tab', { name: 'Decided' }).click();
    await expect(page.getByRole('row').filter({ hasText: 'Guarantor' })).toContainText('Approved');
  });

  test('sign-in names a wrong address, and says who can help on both steps', async ({ page }) => {
    await page.goto(`${base}/sign-in`, { waitUntil: 'domcontentloaded' });
    await page.getByLabel('Work email').fill('nobody@example.com');
    await expect(page.getByText(lockedOut)).toBeVisible();
    await page.getByLabel('Password').fill('demo');
    await page.getByRole('button', { name: 'Sign in' }).click();
    await expect(page.getByText('That email or password is not right.')).toBeVisible();

    await page.getByLabel('Work email').fill(SUPER_ADMIN);
    await page.getByRole('button', { name: 'Sign in' }).click();
    await expect(page.getByLabel('6-digit code')).toBeVisible();
    await expect(page.getByText(lockedOut)).toBeVisible();
  });

  test('the overview counts what waits for staff and leads to it', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await expect(page.getByRole('heading', { name: 'Waiting for staff' })).toBeVisible();
    await page.getByRole('tab', { name: 'Nigeria' }).click();
    const card = page.getByRole('link', { name: /Withdrawals to approve/ });
    await expect(card).toContainText('2');
    await card.click();
    await expect(page.getByRole('tab', { name: 'Withdrawals' })).toHaveAttribute('aria-selected', 'true');
    // On the screen, and not far below the payouts to send by hand.
    await expect(page.getByRole('row', { name: /SwiftErrands Ltd/ })).toBeInViewport();
    await expect(page.getByRole('heading', { name: 'Pay providers by hand' })).toBeVisible();
    await expect(page.getByRole('row', { name: /SwiftErrands Ltd/ })).toBeInViewport();
    await expect(page.getByRole('tab', { name: 'Settlements' })).toHaveCount(0);
  });

  test('support sees only the queues it can work', async ({ page }) => {
    await signIn(page, SUPPORT);
    await expect(page.getByRole('link', { name: /Support tickets/ })).toBeVisible();
    await expect(page.getByText('Withdrawals to approve')).toHaveCount(0);
    await expect(page.getByText('Copies of personal data to send')).toHaveCount(0);
  });

  // A ticket that names an errand is what lets support read its chat; no other errand's is shown.
  test('support opens the errand a ticket names, and reads its chat', async ({ page }) => {
    await signIn(page, SUPPORT);
    await open(page, 'Support', 'Support tickets');
    await page.getByRole('row', { name: /Errand: Errands/ }).click();
    await page.getByTestId('ticket-errand').click();
    const chat = page.getByTestId('errand-chat');
    await expect(chat).toContainText('Provider, Emeka Obi');
    await expect(chat).toContainText('They only have white bread left.');
    await expect(chat).toContainText('A call was missed.');
    await expect(chat.getByRole('listitem').filter({ hasText: 'my own account' })).toContainText('not delivered');

    await open(page, 'Jobs', 'Jobs');
    await page.getByRole('row', { name: /Market run/ }).click();
    await expect(chat).toContainText('No chat to show.');
  });

  test('a selfie and the photos beside it close after five minutes, or with the drawer', async ({ page }) => {
    await page.clock.install();
    const held = await picturesHeld(page);
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Meet selfies', 'Meet selfie checks');
    await page.getByRole('row').filter({ hasText: 'Amaka' }).click();
    const show = page.getByRole('button', { name: 'Show the selfie and photos' });
    await show.click();
    await enterCode(page);
    const pictures = page.getByRole('dialog', { name: 'Amaka' }).getByRole('img');
    await expect(pictures).toHaveCount(4);
    // They are held in the page's memory, never opened from their links, and really are pictures.
    for (const picture of await pictures.all()) {
      await expect(picture).toHaveAttribute('src', /^blob:/);
      await expect
        .poll(() => picture.evaluate((img) => (img as HTMLImageElement).naturalWidth))
        .toBeGreaterThan(0);
    }
    expect(await held()).toBe(4);

    await page.clock.fastForward('05:01');
    await expect(page.getByText('The pictures have expired.', { exact: false })).toBeVisible();
    await expect(pictures).toHaveCount(0);
    expect(await held()).toBe(0);

    await show.click();
    await enterCode(page);
    await expect(pictures).toHaveCount(4);
    await page.getByRole('dialog', { name: 'Amaka' }).getByRole('button', { name: 'Close' }).click();
    await expect(pictures).toHaveCount(0);
    expect(await held()).toBe(0);
  });

  test("a dispute's photos are held in the page's memory, and open in a tab of their own", async ({ page }) => {
    const held = await picturesHeld(page);
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Disputes', 'Disputes');
    await page.getByRole('row').filter({ hasText: 'Ada Okafor' }).click();
    const evidence = page.getByTestId('dispute-evidence-gallery');
    const photos = evidence.getByRole('img');
    await expect(photos).toHaveCount(2);
    await expect(photos.first()).toHaveAttribute('src', /^blob:/);
    await expect(page.getByTestId('dispute-proofs').getByText('File not available')).toBeVisible();

    const opened = page.waitForEvent('popup');
    await evidence.getByRole('link').first().click();
    const large = (await opened).getByRole('img');
    await expect
      .poll(() => large.evaluate((img) => (img as HTMLImageElement).naturalWidth))
      .toBeGreaterThan(0);

    await open(page, 'Dashboard', 'Dashboard');
    await expect.poll(held).toBe(0);
  });

  test('whoever signed a large withdrawal first may refuse it, not approve it again', async ({ page }) => {
    await signIn(page, FINANCE);
    await open(page, 'Payments', 'Payments');
    await page.getByRole('tab', { name: 'Withdrawals' }).click();
    await page.getByRole('row', { name: /Emeka Obi/ }).click();
    const drawer = page.getByRole('dialog', { name: 'pay-wd-1' });
    await expect(drawer.getByText('Awaiting second approver')).toBeVisible();
    await expect(drawer.getByText(/You cannot approve your own request/)).toBeVisible();
    await expect(drawer.getByRole('button', { name: 'Approve' })).toHaveCount(0);

    await drawer.getByRole('button', { name: 'Reject' }).click();
    await drawer.getByLabel('Reason').selectOption({ label: 'Account name does not match' });
    await drawer.getByRole('button', { name: 'Confirm' }).click();
    await enterCode(page);
    await expect(drawer.getByText('Failed')).toBeVisible();
    await expect(drawer.getByRole('button', { name: 'Reject' })).toHaveCount(0);
  });

  test('a withdrawal is not refused once the code window was cancelled', async ({ page }) => {
    await page.clock.install();
    await signIn(page, FINANCE);
    await open(page, 'Payments', 'Payments');
    await page.getByRole('tab', { name: 'Withdrawals' }).click();
    await page.getByRole('row', { name: /Emeka Obi/ }).click();
    const drawer = page.getByRole('dialog', { name: 'pay-wd-1' });
    await drawer.getByRole('button', { name: 'Reject' }).click();
    await drawer.getByRole('button', { name: 'Confirm' }).click();
    const prompt = page.getByRole('dialog', { name: 'Confirm it is you' });
    await prompt.getByLabel('6-digit code').fill('123456');
    // The code stays on its way to the server while the clock stands still.
    await page.clock.pauseAt(new Date((await page.evaluate(() => Date.now())) + 5_000));
    await prompt.getByRole('button', { name: 'Confirm and continue' }).click();
    // The cross in the corner is a "Cancel" too.
    await prompt.getByRole('button', { name: 'Cancel' }).last().click();
    await expect(prompt).toHaveCount(0);
    await expect(drawer.getByRole('button', { name: 'Confirm' })).toBeEnabled();
    await page.clock.runFor(5_000);
    await page.clock.resume();
    await expect(drawer.getByText('Awaiting second approver')).toBeVisible();
    await expect(drawer.getByText('Failed')).toHaveCount(0);
  });

  test('nobody is offered to approve their own proposal', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Countries & config', 'Configuration');
    const proposals = page.getByRole('listitem').filter({ hasText: 'commission' });
    await expect(proposals.filter({ hasText: '1 of 2 approvals' }).getByRole('button', { name: 'Approve change' })).toBeVisible();

    await page.getByRole('tab', { name: 'Commissions' }).click();
    const kenya = page.getByRole('row', { name: /Kenya/ });
    await kenya.getByRole('spinbutton').fill('900');
    await kenya.getByRole('button', { name: 'Propose change' }).click();
    await enterCode(page);
    const mine = proposals.filter({ hasText: 'You proposed this, so 2 other super admins have to approve it.' });
    await expect(mine).toHaveCount(1);
    await expect(mine.getByRole('button')).toHaveCount(0);
  });

  test('whoever approved a change first may refuse it, not approve it again', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Countries & config', 'Configuration');
    const signed = page.getByRole('listitem').filter({ hasText: 'You have approved this' });
    await expect(signed.getByText('KE commission 1200 → 1000 bps')).toBeVisible();
    await expect(signed.getByRole('button', { name: 'Approve change' })).toHaveCount(0);
    await signed.getByRole('button', { name: 'Reject' }).click();
    await page.getByRole('dialog', { name: 'Reject' }).getByRole('button', { name: 'Reject' }).click();
    await enterCode(page);
    await expect(signed).toHaveCount(0);
  });

  test('a refused action says so in its own dialog, and typing keeps its place there', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Staff & admins', 'Staff & admins');
    // Nobody deactivates themselves.
    await page.getByRole('row', { name: /Amina Yusuf/ }).click();
    await page.getByRole('dialog', { name: 'Amina Yusuf' }).getByRole('button', { name: 'Deactivate' }).click();
    const deactivate = page.getByRole('dialog', { name: 'Deactivate' });
    await deactivate.getByRole('button', { name: 'Deactivate' }).click();
    await enterCode(page);
    await expect(deactivate.getByRole('alert')).toHaveText('This action is not available right now.');
    await expect(page.getByRole('main').getByRole('alert')).toHaveCount(1);
    await deactivate.getByRole('button', { name: 'Cancel' }).click();
    await expect(page.getByRole('main').getByRole('alert')).toHaveCount(0);
    await page.getByRole('dialog', { name: 'Amina Yusuf' }).getByRole('button', { name: 'Close' }).click();

    await page.getByRole('button', { name: 'Invite admin' }).click();
    const invite = page.getByRole('dialog', { name: 'Invite admin user' });
    await expect(invite).toBeFocused();
    await invite.getByLabel('Full name').click();
    await page.keyboard.type('Demo Person');
    await expect(invite.getByLabel('Full name')).toHaveValue('Demo Person');
    await page.keyboard.press('Escape');
    await expect(invite).toHaveCount(0);
  });

  test('support can call both people on a paid job that has stopped', async ({ page }) => {
    await signIn(page, SUPPORT);
    await open(page, 'Jobs', 'Jobs');
    const stuck = page.getByRole('listitem').filter({ hasText: 'job-9' });
    await stuck.getByRole('button', { name: "Show the customer's number" }).click();
    await expect(stuck.getByRole('link', { name: /^Call \+/ })).toHaveAttribute('href', /^tel:\+\d+$/);
    await expect(stuck.getByText('Not yet confirmed by a text message.')).toBeVisible();
    await stuck.getByRole('button', { name: 'Hide number' }).click();
    await expect(stuck.getByRole('link', { name: /^Call \+/ })).toHaveCount(0);
  });

  test('a customer is signed out everywhere, never suspended', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Directory', 'Directory');
    await page.getByRole('row', { name: /Ada Okafor/ }).click();
    const person = page.getByRole('dialog', { name: 'Ada Okafor' });
    await person.getByRole('button', { name: 'Sign out everywhere' }).click();
    await expect(person.getByRole('button', { name: 'Suspend' })).toHaveCount(0);
    const confirm = page.getByRole('dialog', { name: 'Sign out everywhere' });
    await expect(confirm.getByText(/this does not stop an account for good/)).toBeVisible();
    await confirm.getByRole('button', { name: 'Confirm' }).click();
    await expect(person.getByRole('status')).toHaveText(/^Done\. Sign-ins ended: \d+\.$/);
  });

  test('analytics amounts carry their currency, in both launch countries', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Analytics', 'Analytics');
    await expect(page.getByText(/^Lowest day: ₦[\d,]+\.\d\d\. Highest day: ₦[\d,]+\.\d\d\.$/)).toBeVisible();
    await page.getByRole('button', { name: 'Rwanda' }).click();
    await expect(page.getByText(/^Lowest day: RWF [\d,]+\. Highest day: RWF [\d,]+\.$/)).toBeVisible();
    await page.getByRole('button', { name: 'Offers accepted' }).click();
    await expect(page.getByText(/^Lowest day: [\d.]+%\. Highest day: [\d.]+%\.$/)).toBeVisible();
  });

  test("figures are offered for the officer's own countries only", async ({ page }) => {
    await signIn(page, FINANCE_RW);
    await open(page, 'Analytics', 'Analytics');
    await expect(page.getByText(/^Lowest day: RWF [\d,]+\. Highest day: RWF [\d,]+\.$/)).toBeVisible();
    await expect(page.getByRole('group', { name: 'Country' }).getByRole('button')).toHaveText(['Rwanda']);
    await open(page, 'Finance', 'Finance');
    await expect(page.getByLabel('Country').getByRole('option')).toHaveText(['All countries', 'Rwanda']);
  });

  test('a payout on hold is released with a note, and not closed over the provider', async ({ page }) => {
    await signIn(page, FINANCE);
    await open(page, 'Finance', 'Finance');
    const held = page.getByRole('row', { name: /Payout on hold/ });
    await expect(held.getByRole('button', { name: 'Resolve' })).toHaveCount(0);
    await held.getByRole('button', { name: 'Release payout' }).click();
    const dialog = page.getByRole('dialog', { name: 'Release this payout' });
    // A small laptop with its text enlarged: the dialog is taller than the screen, and scrolls.
    await page.setViewportSize({ width: 1093, height: 480 });
    await expect(dialog.getByText('suskii-payout-payout-demo-1')).toBeInViewport();
    await expect(dialog.getByText(/^If it is still being sent, or has been paid, stop here\./)).toBeInViewport();
    const release = dialog.getByRole('button', { name: 'Release payout' });
    await expect(release).toBeDisabled();
    await dialog.getByLabel('What you found and fixed').fill('Balance topped up, no transfer there');
    await release.click();
    await enterCode(page);
    await expect(dialog).toHaveCount(0);
    await expect(held.getByText('Balance topped up, no transfer there')).toBeVisible();
    await expect(held.getByText('Resolved', { exact: true })).toBeVisible();
    await expect(held.getByRole('button')).toHaveCount(0);
  });

  test('a payment problem says what to do, and Resolve warns when money can move', async ({ page }) => {
    await signIn(page, FINANCE);
    await open(page, 'Finance', 'Finance');
    const review = page.getByRole('row', { name: /Chargeback to review/ });
    await expect(review.getByText(/Nothing is paid out on this job while this is open/)).toBeVisible();
    await expect(page.getByRole('row', { name: /Payout on hold/ }).getByText(/then release it here/)).toBeVisible();
    await review.getByRole('button', { name: 'Resolve' }).click();
    const dialog = page.getByRole('dialog', { name: 'Resolve exception' });
    await expect(dialog.getByRole('note')).toContainText("Resolving this lifts the hold on the job's money.");
    await dialog.getByLabel('What was done').click();
    await page.keyboard.type('Settled with the bank');
    await expect(dialog.getByLabel('What was done')).toHaveValue('Settled with the bank');
  });

  test('finance pays a provider in Rwanda by hand, and the number is gone afterwards', async ({ page }) => {
    await signIn(page, FINANCE);
    await page.getByRole('link', { name: /Providers to pay by hand/ }).click();
    const section = page.locator('#by-hand');
    // Somebody else is paying this one, and that one is on hold.
    const taken = section.getByRole('listitem', { name: /Emeka Obi/ });
    await expect(taken.getByText(/^Tomi Balogun is paying this since/)).toBeVisible();
    await expect(taken.getByRole('button')).toHaveCount(0);
    const held = section.getByRole('listitem', { name: /Blessing Adeyemi/ });
    await expect(held.getByText(/^On hold:/)).toBeVisible();
    await expect(held.getByRole('button')).toHaveCount(0);

    const card = section.getByRole('listitem', { name: 'Aline Uwase, RWF 4,500' });
    await expect(card.getByText(/\*0002/)).toBeVisible();
    await expect(card.getByText('0780000002')).toHaveCount(0);
    await card.getByRole('button', { name: "I'm paying this now" }).click();
    const prompt = page.getByRole('dialog', { name: 'Confirm it is you' });
    await prompt.getByLabel('6-digit code').fill('123456');
    await prompt.getByLabel('6-digit code').press('Enter');
    await expect(card.getByText('0780000002', { exact: true })).toBeVisible();
    // Where the keyboard goes on, and whose it is from now on.
    await expect(card.getByRole('group', { name: 'What to type in your bank or mobile money app' })).toBeFocused();
    await expect(card.getByText(/^You are paying this since/)).toBeVisible();
    await expect(card.getByRole('button', { name: 'Copy: Mobile money number' })).toBeVisible();
    await expect(card.getByText(/Nobody has checked the name/)).toBeVisible();

    // The first payout ever recorded had not been sent: the page was read as if it moved the money.
    await expect(card.getByText(/^Suskii moves no money here\./)).toBeVisible();
    const sent = card.getByRole('button', { name: 'I have sent it' });
    await expect(sent).toBeDisabled();
    await card.getByLabel(/Reference on the receipt/).fill('payment for errand');
    await expect(card.getByText(/^This does not look like a number from a receipt\./)).toBeVisible();
    await card.getByLabel(/Reference on the receipt/).fill('0780000002');
    await expect(card.getByText(/This looks like the account number/)).toBeVisible();
    await card.getByLabel(/Reference on the receipt/).fill('MP261222.1100');
    await expect(card.getByText(/This looks like the account number/)).toHaveCount(0);
    await card.getByLabel(/Charge you paid/).fill('10.50');
    await expect(card.getByRole('alert')).toHaveText('Write only an amount, for example 100.');
    await expect(sent).toBeDisabled();
    await card.getByLabel(/Charge you paid/).fill('100');
    // Everything is filled in, and it still waits for the tick.
    await expect(sent).toBeDisabled();
    await card.getByRole('checkbox', { name: /^RWF 4,500 has left our account\./ }).check();
    await sent.click();
    const confirm = page.getByRole('dialog', { name: 'Record this payment?' });
    await expect(confirm.getByText(/You sent RWF 4,500 to Aline Uwase, reference MP261222\.1100, and paid a charge of RWF 100/)).toBeVisible();
    await confirm.getByRole('button', { name: 'Yes, it is sent' }).click();

    await expect(section.getByRole('status')).toHaveText('Recorded: RWF 4,500 to Aline Uwase.');
    await expect(card).toHaveCount(0);
    await expect(page.getByText('0780000002')).toHaveCount(0);
    await expect(section.getByRole('row', { name: /^RWF/ })).toContainText('RWF 4,600');
    await section.getByRole('button', { name: 'Show finished ones' }).click();
    await expect(section.getByRole('row', { name: /Aline Uwase/ })).toContainText('MP261222.1100');
  });

  test('a payment that was not sent goes back on the list with its reason', async ({ page }) => {
    await signIn(page, FINANCE);
    await open(page, 'Payments', 'Payments');
    const card = page.locator('#by-hand').getByRole('listitem', { name: /Chidi Okafor/ });
    await card.getByRole('button', { name: "I'm paying this now" }).click();
    await enterCode(page);
    await expect(card.getByText('0123456789', { exact: true })).toBeVisible();
    await card.getByRole('button', { name: 'I did not send it' }).click();
    const dialog = page.getByRole('dialog', { name: 'Not sent' });
    await dialog.getByLabel(/What happened/).fill('The bank app was down');
    await dialog.getByRole('button', { name: 'Put it back on the list' }).click();
    await expect(card.getByText('The bank app was down')).toBeVisible();
    await expect(card.getByText('0123456789')).toHaveCount(0);
    await expect(card.getByRole('button', { name: "I'm paying this now" })).toBeVisible();
  });

  test('an account number leaves the screen after five minutes, the form stays', async ({ page }) => {
    await page.clock.install();
    await signIn(page, FINANCE);
    await open(page, 'Payments', 'Payments');
    const card = page.locator('#by-hand').getByRole('listitem', { name: /Chidi Okafor/ });
    await card.getByRole('button', { name: "I'm paying this now" }).click();
    await enterCode(page);
    await expect(card.getByText('0123456789', { exact: true })).toBeVisible();
    await card.getByLabel(/Reference on the receipt/).fill('FT26356');
    await page.clock.fastForward('05:01');
    await expect(card.getByText('0123456789')).toHaveCount(0);
    await expect(card.getByText(/The number is hidden\./)).toBeVisible();
    await expect(card.getByRole('button', { name: 'Show the number' })).toBeVisible();
    await expect(card.getByLabel(/Reference on the receipt/)).toHaveValue('FT26356');
  });

  test('cancelled while the code is being checked, nothing is taken', async ({ page }) => {
    await page.clock.install();
    await signIn(page, FINANCE);
    await open(page, 'Payments', 'Payments');
    const card = page.locator('#by-hand').getByRole('listitem', { name: /Chidi Okafor/ });
    await card.getByRole('button', { name: "I'm paying this now" }).click();
    const prompt = page.getByRole('dialog', { name: 'Confirm it is you' });
    await prompt.getByLabel('6-digit code').fill('123456');
    // The check does not answer while the clock stands still.
    await page.clock.pauseAt(new Date((await page.evaluate(() => Date.now())) + 5_000));
    await prompt.getByRole('button', { name: 'Confirm and continue' }).click();
    await prompt.getByRole('button', { name: 'Cancel' }).last().click();
    await expect(prompt).toHaveCount(0);
    await page.clock.runFor(5_000);
    await page.clock.resume();
    await expect(card.getByRole('button', { name: "I'm paying this now" })).toBeEnabled();
    await expect(card.getByText('0123456789')).toHaveCount(0);
    await expect(card.getByText(/^You are paying this since/)).toHaveCount(0);
  });

  test('a super admin records a payment for the person who took it', async ({ page }) => {
    await signIn(page, SUPER_ADMIN);
    await open(page, 'Payments', 'Payments');
    const card = page.locator('#by-hand').getByRole('listitem', { name: /Emeka Obi/ });
    await expect(card.getByText(/^Tomi Balogun is paying this since/)).toBeVisible();
    await card.getByRole('button', { name: 'Record it for them' }).click();
    // The number stays with the person who took it, and they are the one to ask.
    await expect(card.getByText(/^Ask Tomi Balogun first\. They took this on .* and may have sent it\.$/)).toBeVisible();
    await expect(card.getByRole('button', { name: 'Show the number' })).toHaveCount(0);
    await card.getByLabel(/Reference on the receipt/).fill('FT26356123');
    await expect(card.getByRole('button', { name: 'I have sent it' })).toBeDisabled();
    await card.getByRole('checkbox', { name: /^₦12,500\.00 has left our account\./ }).check();
    await card.getByRole('button', { name: 'I have sent it' }).click();
    await page.getByRole('dialog', { name: 'Record this payment?' }).getByRole('button', { name: 'Yes, it is sent' }).click();
    await enterCode(page);
    await expect(page.locator('#by-hand').getByRole('status')).toHaveText('Recorded: ₦12,500.00 to Emeka Obi.');
    await expect(card).toHaveCount(0);
  });

  test('an account nobody has checked can be paid once a person has compared its name', async ({ page }) => {
    await signIn(page, FINANCE);
    await open(page, 'Payments', 'Payments');
    const section = page.locator('#by-hand');
    // Nobody checks their own account.
    const own = section.getByRole('listitem', { name: 'Zainab Bello' });
    await expect(own.getByText('This is your own account, so somebody else has to check it.')).toBeVisible();
    await expect(own.getByRole('button')).toHaveCount(0);

    const account = section.getByRole('listitem', { name: 'Tunde Bakare' });
    await account.getByRole('button', { name: 'Check this account' }).click();
    await enterCode(page);
    await expect(account.getByText('0222333444', { exact: true })).toBeVisible();
    const same = account.getByRole('button', { name: 'It is the same person' });
    await expect(same).toBeDisabled();

    await account.getByLabel(/Name your bank app shows/).fill('BAKARE TUNDE');
    await same.click();
    await page.getByRole('dialog', { name: 'Is it the same person?' }).getByRole('button', { name: 'Yes, the same person' }).click();
    await expect(section.getByRole('status')).toHaveText(/^Checked\. If Tunde Bakare is owed money, it appears in the list above/);
    await expect(account).toHaveCount(0);

    // Another name, and nothing is paid into it.
    const wrong = section.getByRole('listitem', { name: 'Eric Mugisha' });
    await expect(wrong.getByText(/^An earlier check did not confirm this name/)).toBeVisible();
    await wrong.getByRole('button', { name: 'Check this account' }).click();
    await wrong.getByLabel(/Name your bank app shows/).fill('SOMEBODY ELSE');
    await wrong.getByRole('button', { name: 'It is another name' }).click();
    const other = page.getByRole('dialog', { name: 'Is it another name?' });
    await expect(other.getByText('SOMEBODY ELSE')).toBeVisible();
    await other.getByRole('button', { name: 'Yes, another name' }).click();
    await expect(section.getByRole('status')).toHaveText('Refused: Eric Mugisha is asked to add another account.');
    await expect(wrong).toHaveCount(0);
  });
});
