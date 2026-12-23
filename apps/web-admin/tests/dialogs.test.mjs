// Every dialog shows its own errors. Run: npm test -w apps/web-admin
//
// A message drawn on the page is behind the dimmed backdrop while a dialog is open, so a refused
// action looks like a button that does nothing.
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

const src = new URL('../src/', import.meta.url);

const dialogs = readdirSync(src, { recursive: true })
  .map((file) => String(file).replaceAll('\\', '/'))
  .filter((file) => file.endsWith('.tsx') && file !== 'components/Modal.tsx')
  .flatMap((file) =>
    readFileSync(new URL(file, src), 'utf8')
      .split('<Modal')
      .slice(1)
      .map((rest) => ({ file, body: rest.slice(0, rest.indexOf('</Modal>')) })),
  );

test('every dialog has a place for its error', () => {
  assert.ok(dialogs.length >= 14, `${dialogs.length} dialogs found`);
  for (const { file, body } of dialogs) {
    assert.ok(body.includes('role="alert"'), `${file}: a dialog that cannot show an error`);
  }
});
