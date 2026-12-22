// The legal pages and the site's own words describe how Suskii works, so they have to change when
// it does. The dated copies (…-2026-…ts) are what people agreed to then and stay as they were.
// Run: npm test -w apps/web-marketing
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { test } from 'node:test';

import { childSafetyStandards } from '../src/content/child-safety.ts';
import { meetGuidelines } from '../src/content/meet-guidelines.ts';
import { privacyPolicy } from '../src/content/privacy-policy.ts';
import { termsOfService } from '../src/content/terms-of-service.ts';

const src = new URL('../src/', import.meta.url);

/** Every string of a legal page, one per paragraph, list item or table cell. */
function strings(node) {
  if (typeof node === 'string') return [node];
  return Object.values(node).flatMap(strings);
}

/** The words of a source file: its string literals and JSX text, without the comments. */
function words(path) {
  return readFileSync(new URL(path, src), 'utf8')
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/^[ \t]*\/\/.*$/gm, '');
}

const legal = {
  'privacy policy': strings(privacyPolicy),
  terms: strings(termsOfService),
  'child safety': strings(childSafetyStandards),
  'Meet guidelines': strings(meetGuidelines),
};

const site = Object.fromEntries(
  readdirSync(src, { recursive: true })
    .map((path) => path.replaceAll('\\', '/'))
    .filter((path) => /^(app|components|lib)\/.*\.tsx?$/.test(path))
    .map((path) => [path, words(path)]),
);

/** Fails, naming the page and the words, when any live page or text of the site matches. */
function nowhere(pattern) {
  for (const [page, texts] of Object.entries(legal)) {
    for (const text of texts) assert.doesNotMatch(text, pattern, page);
  }
  for (const [path, text] of Object.entries(site)) assert.doesNotMatch(text, pattern, path);
}

/** The one string of a page that starts with these words. */
function starting(page, start) {
  const found = legal[page].filter((text) => text.startsWith(start));
  assert.equal(found.length, 1, `${page}: ${start}`);
  return found[0];
}

test('the site has pages to check', () => {
  assert.ok(Object.keys(site).length > 20);
  for (const texts of Object.values(legal)) assert.ok(texts.length > 20);
});

test('Meet is open to every adult, not opening in stages or for testers', () => {
  nowhere(/in stages|testers?\b|not be open to you/i);
  assert.match(starting('terms', '22.2 '), /open to adults in every country where Suskii is open/);
});

test('an under-18 date closes the account for 30 days and no phone', () => {
  nowhere(/for a year|cannot (?:be used to )?enter (?:Suskii )?Meet/i);
  assert.match(starting('privacy policy', 'Under-18 refusal.'), /30 days.*same phone are not affected/);
  assert.match(starting('privacy policy', 'Others see your age'), /do not keep the date.*30 days/);
  assert.match(starting('child safety', 'Suskii Meet asks for your date of birth'), /30 days/);
  // The one-year record that is left is for a person our staff found to be under 18.
  const kept = privacyPolicy.sections
    .flatMap((section) => section.blocks)
    .flatMap((block) => (block.kind === 'table' ? block.rows : []))
    .filter(([data]) => /phones? .*scrambled record/i.test(data));
  assert.equal(kept.length, 1);
  assert.match(kept[0][0], /our staff found/);
});

test('hosting or joining a meet-up asks for a date of birth too, and looking at them does not', () => {
  // Without one, `create_meetup` and `join_meetup` answer ERR_MEET_ELIGIBILITY_REQUIRED.
  nowhere(/Meet-ups do not have this step/i);
  assert.match(site['lib/i18n/en.ts'], /host a meet-up or join one, you enter your date of birth/);
  assert.match(site['lib/i18n/en.ts'], /You can look at meet-ups without this step/);
  assert.match(starting('child safety', 'Suskii Meet asks for your date of birth'), /host or join a meet-up/);
});

test('the guidelines bar phones for what staff found, not for a date somebody typed', () => {
  const steps = starting('Meet guidelines', 'Depending on what happened');
  assert.match(steps, /a Meet profile of someone under 18.*block on the phones/);
  assert.doesNotMatch(steps, /anyone under 18/);
});

test('a photo is checked before anybody else sees it, and the pages say by whom', () => {
  nowhere(/photos? (?:are|is) approved automatically|no person looks|without a person looking|not looked at by a person/i);
  const photos = starting('privacy policy', 'Photos. ');
  for (const fact of [
    /checked before anyone else sees them/,
    /Google Cloud Vision, which looks for nudity and violence/,
    /does not keep it and does not use it to train/,
    /cannot run, a member of our staff looks at the photo before anyone else sees it/,
    /Anyone can report a photo/,
  ]) {
    assert.match(photos, fact);
  }
  const google = privacyPolicy.sections
    .flatMap((section) => section.blocks)
    .flatMap((block) => (block.kind === 'table' ? block.rows : []))
    .find(([company]) => company === 'Google Cloud');
  assert.match(google[1], /Meet photos for nudity and violence/);
  assert.match(google[2], /photos you upload to Suskii Meet/);
  assert.match(starting('terms', '22.4 '), /checked automatically before anyone else sees them/);
  assert.match(starting('child safety', 'Photos on Suskii Meet'), /can tell how old someone is/);
  assert.match(starting('Meet guidelines', 'Your photos are checked'), /someone on our team/);
});

test('no page says where Google checks a photo, because Google promises no place for it', () => {
  nowhere(/European Union|\bEU\b/);
  assert.match(
    starting('privacy policy', 'Our database, files and backups'),
    /may also process the check of your Suskii Meet photos in another country/,
  );
});

test('no page promises a check of the phone itself: no app makes one', () => {
  nowhere(/integrity check/i);
});

test('reporting is where the pages say it is', () => {
  assert.match(starting('terms', '20.6 '), /"Report or block" on the errand, in the app or on the website/);
  assert.match(starting('child safety', 'On an errand'), /"Report or block"/);
});

test('deleting an account says which meet-ups do not come back', () => {
  // `request_account_deletion` calls them off when it is asked, not 30 days later.
  const en = site['lib/i18n/en.ts'];
  const page = en.slice(en.indexOf('  deleteAccount: {'));
  assert.doesNotMatch(page, /Nothing is lost/);
  assert.match(page, /meet-ups you host that have not ended yet are cancelled at once/);
  assert.match(page, /Keep my account\. [^']*meet-ups you were hosting stay cancelled/);
});

test('live tracking is a street map with the age of the position', () => {
  nowhere(/simple drawing|not a street map/i);
  assert.match(site['lib/i18n/en.ts'], /last place we know and how long ago that was/);
});

test('the name on a payout account is checked, and no page of the site says by whom', () => {
  // The gateway asks the bank. Where payouts are made by hand, a member of staff looks it up.
  assert.doesNotMatch(site['lib/i18n/en.ts'], /the bank confirms/i);
  assert.match(site['lib/i18n/en.ts'], /the name on the account is checked before it can receive money/);
});

test('the referral texts say where a code goes and promise no reward', () => {
  const en = site['lib/i18n/en.ts'];
  const literals = (text) =>
    [...text.matchAll(/'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)"/g)].map((m) => m[1] ?? m[2]);
  const page = literals(en.slice(en.indexOf('  referrals: {'), en.indexOf('  faq: {')));
  const answer = literals(en.slice(en.indexOf('Do referral codes earn rewards?') - 1))[1];
  assert.match(page.join(' '), /"Referral code" on the page that asks for your mobile number/);
  for (const text of [page.join(' '), answer]) {
    // The server takes a code only before the first errand or job (`claim_referral_code`).
    assert.match(text, /on the Invite friends page, until your first errand or job/);
    assert.match(text, /Referral rewards are not paid/);
    for (const sentence of text.split(/(?<=[.?!]) /)) {
      if (/reward|earn|cash|bonus|gift/i.test(sentence)) assert.match(sentence, /are not paid/);
    }
  }
});

test('the site takes the countries Suskii is open in from one place', () => {
  const en = site['lib/i18n/en.ts'];
  assert.match(en, /^const openIn = '[^']+';/m);
  // Title, description, home page, providers, invitation and the FAQ's "Where is Suskii available?".
  assert.ok(en.split('${openIn}').length > 6);
  assert.match(en, /Where is Suskii available\?',\s+a: `Suskii is open in \$\{openIn\}\./);
  assert.doesNotMatch(en, /\bopen in (?:Nigeria|Rwanda)\b|\bin Nigeria (?:and|or) Rwanda\b/);
});
