// Shared base for the mock repositories: behavior gate, idempotency store,
// server clock and current-user resolution (mirrors _MockRepo in
// packages/suskii_data/lib/src/mock/mock_repositories.dart).

import { doesJob } from '../../lib/jobPeople';
import { serverNow } from '../../lib/serverClock';
import { gate, idempotencyStore, type MockBehavior } from '../behavior';
import { AppError, ErrorCodes } from '../errors';
import type { MockDatabase } from '../fixtures';
import type { AppUser, HandoverPinKind, JobRequest, JobStatus } from '../types';

/** Unsubscribe handle returned by every watch* method. */
export type Unsubscribe = () => void;

const BEFORE_PAYMENT: ReadonlySet<JobStatus> = new Set([
  'draft',
  'published',
  'offers_received',
  'negotiating',
  'agreed',
  'payment_pending',
  'cancelled',
  'expired',
]);

/** Whether this errand has been paid for, as `jobs.assigned_at` tells on the server. */
export const isPaidFor = (request: JobRequest) => !BEFORE_PAYMENT.has(request.status);

export abstract class MockRepo {
  constructor(
    protected readonly db: MockDatabase,
    protected readonly behavior: MockBehavior,
  ) {}

  protected gate(): Promise<void> {
    return gate();
  }

  /**
   * Runs a mutating call under an idempotency key, scoped like the server's: same key, same
   * operation and argsHash replays the stored result; anything else throws
   * ERR_IDEMPOTENCY_KEY_REUSED.
   */
  protected async idempotent<T>(
    operation: string,
    key: string,
    argsHash: string,
    run: () => Promise<T> | T,
  ): Promise<T> {
    const answer = await idempotencyStore.run(this.behavior.currentUserId, operation, key, argsHash, run);
    if (this.behavior.answersLost) throw new AppError(ErrorCodes.network);
    return answer;
  }

  /** The simulated server clock — TTLs are always computed against this. */
  protected now(): Date {
    return serverNow();
  }

  /** Nobody is signed in, and the mock keeps the real backend's rule about that. */
  protected get isVisitor(): boolean {
    return this.behavior.visitorsSignIn && !this.db.signedIn;
  }

  protected get currentUser(): AppUser {
    if (this.isVisitor) throw new AppError(ErrorCodes.unauthenticated);
    return this.persona;
  }

  /** A job's PIN of one kind, as `private.job_pins` keeps it. The first is always 428135. */
  protected handoverPin(jobId: string, kind: HandoverPinKind): { pin: string; shown: boolean; wrongTries: number } {
    return (this.db.handoverPins[`${jobId}:${kind}`] ??= { pin: '428135', shown: false, wrongTries: 0 });
  }

  /** `requests_read_own`: whoever placed the errand, and whoever does it once it is paid for. */
  protected mayRead(request: JobRequest): boolean {
    const me = this.currentUser.id;
    return request.customerId === me || (doesJob(request, me) && isPaidFor(request));
  }

  /** `private.is_blocked_pair`: whichever of them blocked the other. */
  protected isBlockedPair(a: string, b: string): boolean {
    return Boolean(this.db.blocks[a]?.includes(b) || this.db.blocks[b]?.includes(a));
  }

  /** Whoever signs in here, signed in or not. */
  protected get persona(): AppUser {
    const user = this.db.users[this.behavior.currentUserId];
    if (!user) throw new AppError(ErrorCodes.unauthenticated);
    return user;
  }
}
