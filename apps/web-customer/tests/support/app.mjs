// What the app says about the same thing, read from its own files, so that the two cannot drift apart.
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';

const ROOT = new URL('../../../../', import.meta.url);

/** A file of the repository, with the line ends of every computer made one. */
export const repositoryFile = (path) => readFileSync(new URL(path, ROOT), 'utf8').replace(/\r\n/g, '\n');

/** The app's English texts, by key. */
export const appTexts = JSON.parse(repositoryFile('packages/suskii_l10n/lib/l10n/app_en.arb'));

/** The newest definition of a server function, from the migrations: a later one replaces it. */
export function serverFunction(name) {
  const migrations = readdirSync(new URL('supabase/migrations/', ROOT))
    .filter((file) => file.endsWith('.sql'))
    .sort()
    .reverse();
  const begin = new RegExp(`CREATE\\s+(?:OR\\s+REPLACE\\s+)?FUNCTION\\s+${name.replace('.', '\\.')}\\s*\\(`, 'g');
  for (const file of migrations) {
    const sql = repositoryFile(`supabase/migrations/${file}`);
    const found = [...sql.matchAll(begin)].pop();
    if (found === undefined) continue;
    const body = sql.indexOf('AS $$', found.index);
    return sql.slice(body, sql.indexOf('$$;', body));
  }
  return assert.fail(`no migration defines ${name}`);
}
