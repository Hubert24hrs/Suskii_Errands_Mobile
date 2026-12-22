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
  if (error instanceof TypeError) return new AppError(ErrorCodes.network);
  return new AppError(ErrorCodes.unknown);
}
