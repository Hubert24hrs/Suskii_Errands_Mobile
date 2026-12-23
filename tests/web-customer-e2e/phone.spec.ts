// The phone number question on the website, end to end against a real local Supabase
// (20261221120000, OD-79): an account with no number on file is asked for one, a mistyped number
// is caught on the page, the number is saved and shown back masked in Settings, and the question
// does not come back. Signing out is the one way past it without a number.

import { expect, test } from '@playwright/test';

import { SERVICE_KEY } from './env';
import { client, createUser, must } from './seed';
import { signedInPage } from './session';

const service = client(SERVICE_KEY);

test('an account with no phone number is asked for one, once', async ({ browser }) => {
  const email = `e2e-web-phone-${Date.now().toString(36)}@suskii.test`;
  const id = await createUser(email, 'Phone Test');
  // createUser gives the accounts other tests play a number; this one has none yet.
  await must('no number', service.from('profiles').update({ contact_phone_set_at: null }).eq('user_id', id));

  const page = await signedInPage(browser, email);
  await page.goto('/en');
  const gate = page.getByTestId('contact-phone');
  await expect(gate).toBeVisible();
  await expect(gate.getByText('Your phone number')).toBeVisible();
  await expect(gate.getByText('You still sign in with your email and password, or with Google.')).toBeVisible();
  // The account is Nigerian, so the field starts at +234.
  await expect(page.getByTestId('contact-phone-code')).toHaveValue('NG');

  // One digit short: caught before the server is asked.
  await page.getByTestId('contact-phone-number').fill('0803 000 000');
  await page.getByTestId('contact-phone-save').click();
  await expect(page.getByTestId('contact-phone-error')).toHaveText('Enter a valid mobile number.');
  await expect(gate).toBeVisible();

  await page.getByTestId('contact-phone-number').fill('0803 000 0003');
  await page.getByTestId('contact-phone-save').click();
  await expect(gate).toHaveCount(0);

  const row = (await must('profile', service.from('profiles')
    .select('contact_phone_set_at').eq('user_id', id).single())) as { contact_phone_set_at: string | null };
  expect(row.contact_phone_set_at).not.toBeNull();

  // Settings shows it back masked, and the server now says the account has a number, so the
  // question stays answered. Every get_bootstrap call carries the caller's own profile.
  const bootstrap = page.waitForResponse((r) => r.url().includes('/rest/v1/rpc/get_bootstrap'));
  await page.goto('/en/settings');
  const answer = (await (await bootstrap).json()) as { user?: { has_contact_phone?: boolean } | null };
  expect(answer.user?.has_contact_phone).toBe(true);
  await expect(page.getByTestId('settings-phone-number-value')).toHaveText('+234••••••0003');
  await expect(page.getByTestId('contact-phone')).toHaveCount(0);
  expect(page.errors).toEqual([]);
  await page.context().close();
});

test('signing out is the way past the question without a number', async ({ browser }) => {
  const email = `e2e-web-phone-out-${Date.now().toString(36)}@suskii.test`;
  const id = await createUser(email, 'Phone Leaver');
  await must('no number', service.from('profiles').update({ contact_phone_set_at: null }).eq('user_id', id));

  const page = await signedInPage(browser, email);
  // A page other than home, so leaving has somewhere to go. The question covers the header and
  // its Sign out, so it has to offer its own.
  await page.goto('/en/settings');
  const gate = page.getByTestId('contact-phone');
  await expect(gate).toBeVisible();

  await page.getByTestId('contact-phone-sign-out').click();
  await expect(page).toHaveURL(/\/en$/);
  await expect(gate).toHaveCount(0);
  // Signed out, not let through: the header offers to sign in, and the account still has no
  // number, so it is asked again at its next sign-in.
  await expect(page.getByRole('banner').getByRole('link', { name: 'Sign in' })).toBeVisible();
  const row = (await must('profile', service.from('profiles')
    .select('contact_phone_set_at').eq('user_id', id).single())) as { contact_phone_set_at: string | null };
  expect(row.contact_phone_set_at).toBeNull();
  await page.context().close();
});
