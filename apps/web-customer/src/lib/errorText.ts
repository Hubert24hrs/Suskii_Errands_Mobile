// The words for a refusal or a failure, in one place, so a code reads the same on every page.

import type { Dictionary } from './i18n/en';
import { isAppError } from '@/mocks/errors';

/**
 * The words this site has for an error, or undefined when all it could say is that something went
 * wrong. The server has a code of its own for each kind of thing that is not there; the ones
 * without words here share a sentence that is true of all of them.
 */
export function knownErrorText(dict: Dictionary, error: unknown): string | undefined {
  if (!isAppError(error)) return undefined;
  const own = (dict.errors as Record<string, string>)[error.code];
  if (own !== undefined) return own;
  return error.code.endsWith('_NOT_FOUND') ? dict.errorNotFound : undefined;
}

export function errorText(dict: Dictionary, error: unknown): string {
  return knownErrorText(dict, error) ?? dict.errors.ERR_INTERNAL;
}
