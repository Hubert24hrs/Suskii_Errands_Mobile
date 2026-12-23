import { type Page } from '@playwright/test';

import { apps } from './playwright.config';

// What the journeys through the console share. The demo keeps its session in memory, so a journey
// signs in once and moves by the links.
export const base = `http://127.0.0.1:${apps.admin.port}`;

export const SUPER_ADMIN = 'amina@suskii.africa';
export const SUPPORT_AGENT = 'kojo@suskii.africa';
export const COUNTRY_ADMIN = 'ngozi@suskii.africa';
export const MEET_MODERATOR = 'bisi@suskii.africa';

export async function signIn(page: Page, email: string) {
  await page.goto(`${base}/sign-in`, { waitUntil: 'domcontentloaded' });
  await page.getByLabel('Work email').fill(email);
  await page.getByLabel('Password').fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByLabel('6-digit code').fill('123456');
  await page.getByRole('button', { name: 'Verify and continue' }).click();
}

/** The authenticator code, asked for before the first decision and good for five minutes. */
export async function enterCode(page: Page) {
  const prompt = page.getByRole('dialog', { name: 'Confirm it is you' });
  await prompt.getByLabel('6-digit code').fill('123456');
  await prompt.getByRole('button', { name: 'Confirm and continue' }).click();
}

/** The first row of a table that has all of these texts in it. */
export const row = (page: Page, ...texts: string[]) =>
  texts.reduce((rows, text) => rows.filter({ hasText: text }), page.getByRole('row')).first();

/** Counts the pictures a page still has an address for. Call it before the first page is opened. */
export async function picturesHeld(page: Page) {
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
