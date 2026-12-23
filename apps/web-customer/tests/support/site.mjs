// Lets a test load the website's own modules, which import each other as the bundler reads them:
// '@/x' for src/x, and no file extension. Import this first, then the module with `await import`.
import { existsSync } from 'node:fs';
import { registerHooks } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const SRC = new URL('../../src/', import.meta.url);

registerHooks({
  resolve(specifier, context, next) {
    const relative = specifier.startsWith('./') || specifier.startsWith('../');
    if (!specifier.startsWith('@/') && !relative) return next(specifier, context);
    const base = relative ? new URL(specifier, context.parentURL) : new URL(specifier.slice(2), SRC);
    const path = fileURLToPath(base);
    const found = [`${path}.ts`, `${path}/index.ts`].find((candidate) => existsSync(candidate));
    return found ? next(pathToFileURL(found).href, context) : next(specifier, context);
  },
});
