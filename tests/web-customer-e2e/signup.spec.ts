// A new account takes the country the browser is in: nobody picks one any more (owner,
// 2026-10-24). A browser in Nairobi creates an account with an email and a password (sign-in is
// email and password, or Google) and the profile the server creates is Kenyan. The account waits for
// its emailed code; the profile exists from the sign up.

import { expect, test } from '@playwright/test';

import { SERVICE_KEY } from './env';
import { client } from './seed';

const service = client(SERVICE_KEY);

async function profileCountry(email: string): Promise<string | null | undefined> {
  const { data, error } = await service.auth.admin.listUsers({ page: 1, perPage: 1000 });
  if (error) throw error;
  const user = data.users.find((u) => u.email === email);
  if (!user) return undefined;
  const row = await service.from('profiles').select('country_code').eq('user_id', user.id).single();
  return (row.data as { country_code: string | null } | null)?.country_code;
}

test('an email and password sign up from Nairobi lands in Kenya, with no country to pick', async ({ browser }) => {
  const email = `e2e-web-signup-${Date.now().toString(36)}@suskii.test`;
  const context = await browser.newContext({ timezoneId: 'Africa/Nairobi', locale: 'en-KE' });
  const page = await context.newPage();
  const errors: string[] = [];
  page.on('pageerror', (e) => errors.push(e.message));

  await page.goto('/en/auth');
  await expect(page.getByRole('combobox')).toHaveCount(0);
  // No phone anywhere on the page.
  await expect(page.getByRole('button', { name: 'Phone', exact: true })).toHaveCount(0);
  await page.getByTestId('auth-to-create').click();
  await page.getByTestId('auth-email').fill(email);
  await page.getByTestId('auth-password').fill('errands2026');
  await page.getByTestId('auth-password-again').fill('errands2026');
  await page.getByTestId('auth-submit').click();
  await expect(page.getByTestId('auth-subtitle')).toContainText(email);
  await expect(page.getByTestId('auth-code')).toBeVisible();

  await expect.poll(() => profileCountry(email)).toBe('KE');
  expect(errors).toEqual([]);
  await context.close();
});
