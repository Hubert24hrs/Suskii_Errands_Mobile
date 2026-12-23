// Lets a test load the console's own modules, which are written for the bundler: '@/x' is src/x,
// an import names no file extension, and a constructor may declare its fields. Import this first,
// then the module with `await import`.
import { existsSync, readFileSync } from 'node:fs';
import { registerHooks, stripTypeScriptTypes } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const SRC = new URL('../../src/', import.meta.url);
// A test hands its repository a gateway of its own, so none ever makes a real client.
const NO_CLIENT = 'data:text/javascript,export const createClient = undefined;';

registerHooks({
  resolve(specifier, context, next) {
    if (specifier === '@supabase/supabase-js') return { url: NO_CLIENT, shortCircuit: true };
    const relative = specifier.startsWith('./') || specifier.startsWith('../');
    if (!specifier.startsWith('@/') && !relative) return next(specifier, context);
    const base = relative ? new URL(specifier, context.parentURL) : new URL(specifier.slice(2), SRC);
    const path = fileURLToPath(base);
    const found = [`${path}.ts`, `${path}/index.ts`].find((candidate) => existsSync(candidate));
    return found ? next(pathToFileURL(found).href, context) : next(specifier, context);
  },
  load(url, context, next) {
    if (!url.startsWith(SRC.href) || !url.endsWith('.ts')) return next(url, context);
    const source = stripTypeScriptTypes(readFileSync(new URL(url), 'utf8'), { mode: 'transform' });
    return { format: 'module', source, shortCircuit: true };
  },
});
