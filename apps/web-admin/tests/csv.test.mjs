// Unit tests for the console's CSV exports. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { csvCell, toCsv } from '../src/lib/csv.ts';

test('text a spreadsheet would run as a formula opens as text', () => {
  assert.equal(csvCell('=1+1'), "'=1+1");
  assert.equal(csvCell('+1+1'), "'+1+1");
  assert.equal(csvCell('-1+1'), "'-1+1");
  assert.equal(csvCell('@SUM(A1:A2)'), "'@SUM(A1:A2)");
  assert.equal(csvCell('\t=1+1'), "'\t=1+1");
  assert.equal(csvCell('\r=1+1'), "\"'\r=1+1\"");
  // Quoted as well when it carries a quote or a comma.
  assert.equal(csvCell('=HYPERLINK("x","y")'), '"\'=HYPERLINK(""x"",""y"")"');
});

test('numbers, and text that is only a number, stay numbers', () => {
  assert.equal(csvCell(-500), '-500');
  assert.equal(csvCell(12.5), '12.5');
  assert.equal(csvCell('-500'), '-500');
  assert.equal(csvCell('+2348012345678'), '+2348012345678');
  assert.equal(csvCell('-0.25'), '-0.25');
});

test('ordinary text is unchanged, and quoted only when it must be', () => {
  assert.equal(csvCell('Ada Obi'), 'Ada Obi');
  assert.equal(csvCell('Obi, Ada'), '"Obi, Ada"');
  assert.equal(csvCell('say "hi"'), '"say ""hi"""');
  assert.equal(csvCell('two\nlines'), '"two\nlines"');
  assert.equal(csvCell('a-b'), 'a-b');
  assert.equal(csvCell(''), '');
});

test('a whole export: header first, one line per row', () => {
  assert.equal(
    toCsv(['name', 'amount'], [['=cmd', -1], ['Ada', 2]]),
    "name,amount\n'=cmd,-1\nAda,2",
  );
});
