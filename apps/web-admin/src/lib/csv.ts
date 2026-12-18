// CSV for the console's exports. Pure, so `node --test` can load it.
//
// A spreadsheet treats a cell that starts with =, +, -, @, a tab or a carriage return as a formula,
// and exports carry text other people wrote (display names, reasons). Such a cell is written with
// a leading apostrophe, so it opens as the text it is. A number, and text that is only a number
// ("-500"), is left alone: it cannot be a formula, and a refund must stay a number.

const FORMULA_START = /^[=+\-@\t\r]/;
const PLAIN_NUMBER = /^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$/;

/** One cell, neutralised and quoted as needed. */
export function csvCell(value: string | number): string {
  let s = String(value);
  if (typeof value === 'string' && FORMULA_START.test(s) && !PLAIN_NUMBER.test(s)) s = `'${s}`;
  return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

/** The header row and the data rows as one CSV document. */
export function toCsv(header: string[], rows: Array<Array<string | number>>): string {
  return [header, ...rows].map((row) => row.map(csvCell).join(',')).join('\n');
}
