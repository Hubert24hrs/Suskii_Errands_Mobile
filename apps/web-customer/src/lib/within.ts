import { AppError, ErrorCodes } from '@/mocks/errors';

/** `work`, or the same as no connection when it takes longer than `ms`. A call on a line that has died
 * may never end by itself. This ends the waiting and not the call, which can still arrive. */
export function within<T>(ms: number, work: Promise<T>): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new AppError(ErrorCodes.network)), ms);
  });
  return Promise.race([work, late]).finally(() => clearTimeout(timer));
}
