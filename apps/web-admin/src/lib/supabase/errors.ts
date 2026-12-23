// Maps Supabase transport/auth failures to AppError with the stable wire codes
// the console localises — raw exception text never reaches a screen. Mirrors
// apps/web-customer/src/lib/supabase/errors.ts. Backend functions raise
// `ERR_*` codes, which PostgREST surfaces as the exception message.

import { AppError, ErrorCodes, type ErrorCode } from '@/mocks/errors';

import { consoleCode } from './errorCodes';

const WIRE_CODE = /ERR_[A-Z0-9_]+/;

interface SupabaseErrorLike {
  message?: unknown;
  code?: unknown;
  details?: unknown;
  name?: unknown;
  status?: unknown;
  originalError?: unknown;
}

/**
 * The request was never answered. The browser says so with a TypeError, and each part of
 * supabase-js wraps it in its own way: the database client in a plain object with an empty code,
 * Storage beside the error, Auth as an error with the status 0.
 */
function neverAnswered(error: unknown, e: SupabaseErrorLike, message: string): boolean {
  return (
    error instanceof TypeError ||
    e.originalError instanceof TypeError ||
    (e.code === '' && message.startsWith('TypeError:')) ||
    (e.name === 'AuthRetryableFetchError' && e.status === 0)
  );
}

export function mapSupabaseError(error: unknown): AppError {
  if (error instanceof AppError) return error;
  const e = (error ?? {}) as SupabaseErrorLike;
  const message = typeof e.message === 'string' ? e.message : '';
  const wire = message.match(WIRE_CODE)?.[0] as ErrorCode | undefined;
  if (wire) {
    return new AppError(wire, {
      details: typeof e.details === 'string' ? e.details : undefined,
    });
  }
  const known = consoleCode(typeof e.code === 'string' ? e.code : '');
  if (known) return new AppError(known);
  if (neverAnswered(error, e, message)) return new AppError(ErrorCodes.network);
  return new AppError(ErrorCodes.unknown);
}
