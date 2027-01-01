// The server writes a line in the access log for every ID it hands out, so the page may ask for one
// only when an officer presses a button. What a browser shows of it is in tests/web-smoke; this holds
// the ways in which a page asks again by itself. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

const app = new URL('../src/app/', import.meta.url);
const pages = readdirSync(app, { recursive: true })
  .map((file) => String(file).replaceAll('\\', '/'))
  .filter((file) => /\.tsx?$/.test(file))
  .map((file) => ({ file, source: readFileSync(new URL(file, app), 'utf8').replaceAll('\r\n', '\n') }));
const verification = pages.filter(({ file }) => file.startsWith('(console)/verification/'));
const desk = verification.find(({ file }) => file.endsWith('/useIdDesk.tsx'));

test('an ID is read in one place, and never through the query cache', () => {
  const readers = pages.filter(({ source }) => /\.openId(File)?\(/.test(source)).map(({ file }) => file);
  assert.deepEqual(readers, [desk.file]);
  // A query is read again when the tab gets the focus back, and whenever everything is refreshed.
  assert.doesNotMatch(desk.source, /useQuery|useInfiniteQuery|queryFn|queryClient/);
});

test('no effect opens an ID: React may run one again', () => {
  const effects = [...desk.source.matchAll(/useEffect\(\(\) => \{([\s\S]*?)\n  \}, \[/g)].map(([, body]) => body);
  assert.equal(effects.length, desk.source.split('useEffect(').length - 1);
  assert.ok(effects.length > 0);
  for (const body of effects) assert.doesNotMatch(body, /\bread\(|\bopen\w*\(|verificationRepository/);
});

test('nothing of an ID goes into an address, a log, a title or the browser\'s storage', () => {
  assert.ok(verification.length >= 6);
  for (const { file, source } of verification) {
    assert.doesNotMatch(source, /console\.|document\.title|localStorage|sessionStorage|location\.|history\./, file);
    // The only address this page goes to is the sign-in.
    for (const [, to] of source.matchAll(/router\.(?:push|replace)\(([^)]*)\)/g)) assert.equal(to, "'/sign-in'", file);
  }
});

test('the lists decide nothing', () => {
  const client = verification.find(({ file }) => file.endsWith('/VerificationClient.tsx')).source;
  const columns = [...client.matchAll(/const \w*[cC]olumns: Column<[\s\S]*?\n  \];/g)].map(([text]) => text);
  assert.equal(columns.length, 2);
  for (const text of columns) assert.doesNotMatch(text, /approve|reject/i);
});
