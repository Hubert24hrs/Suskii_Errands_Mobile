// The errand behind the request form, or behind one conversation with Ask Suskii, until it is posted.
//
// Posting writes a draft and then publishes it, and a written draft cannot be changed. So it is kept
// while the customer asks for the same errand, and cancelled and written again when they correct
// something. The old one may not stay: a draft with a time posts itself, and one whose answer got
// lost may be posted already. Once a provider answered to that one it does stay, because the next
// errand in a conversation may be another one altogether. It is RequestDraft of the app
// (apps/mobile/lib/features/customer/request_draft.dart), with the business it is for.

import type { requestRepository } from '@/lib/repositories';
import { AppError, isAppError, type ErrorCode } from '@/mocks/errors';
import type { CreateRequestInput, JobRequest, RequestBusinessDetailsInput } from '@/mocks/types';
import { newIdempotencyKey } from './idempotency';

type Requests = Pick<
  typeof requestRepository,
  'createRequest' | 'setRequestBusinessDetails' | 'publishRequest' | 'cancelRequest' | 'getMyActiveJobs'
>;

/** The business an errand is for. A personal one goes without. */
export type ErrandBusiness = Omit<RequestBusinessDetailsInput, 'requestId'>;

/** An errand as it went to the server. Every step has its own key: tried again, it is done once. */
interface SentErrand {
  input: CreateRequestInput;
  /** `input` as text, to see whether something was corrected. */
  says: string;
  createKey: string;
  publishKey: string;
  cancelKey: string;
  id: string | null;
  /** It may be written, but its id is not known here. */
  unanswered: boolean;
  /** Its cancel went out, so whatever came of that, it is not used again. */
  cancelling: boolean;
  /** What was last sent about the business, or null when nothing was. */
  business: { says: string; key: string; answered: boolean } | null;
}

/** With these the errand may be written all the same: the answer got lost, or the errand could not be
 * read back. Every other error is a refusal. */
const IN_DOUBT: readonly ErrorCode[] = [
  'ERR_NETWORK',
  'ERR_UNKNOWN',
  'ERR_UNAUTHENTICATED',
  'ERR_PERMISSION_DENIED',
];

function mayBeWritten(error: unknown): boolean {
  if (!isAppError(error)) return true;
  // The database cannot take a value in it (SQLSTATE 22 and 23). It never will, so asking again
  // whether it is written would hold up every correction.
  if (error.code === 'ERR_UNKNOWN' && /^2[23]/.test(String(error.details))) return false;
  return IN_DOUBT.includes(error.code);
}

export class PostedErrand {
  private sent: SentErrand | null = null;
  private tap: Promise<string> | null = null;

  constructor(private readonly requests: Requests) {}

  /** Whether exactly this is written and only has to be posted. */
  has(input: CreateRequestInput): boolean {
    const errand = this.sent;
    return errand !== null && errand.id !== null && !errand.cancelling && errand.says === JSON.stringify(input);
  }

  /** Writes it as a draft, and answers its id. */
  write(input: CreateRequestInput, business?: ErrandBusiness): Promise<string> {
    return this.oneTap(async () => {
      // Written by an earlier tap, it may have been cancelled on another page.
      if (this.sent?.id != null && !(await this.active(this.sent.id))) this.forget(this.sent);
      return this.idOf(await this.written(input, business));
    });
  }

  /** Posts it, and answers its id. */
  post(input: CreateRequestInput, business?: ErrandBusiness): Promise<string> {
    return this.oneTap(() => this.posted(input, business));
  }

  /** Pressed again before its button is off, a tap is the one that is on its way. */
  private oneTap(run: () => Promise<string>): Promise<string> {
    this.tap ??= run().finally(() => {
      this.tap = null;
    });
    return this.tap;
  }

  private async posted(input: CreateRequestInput, business: ErrandBusiness | undefined): Promise<string> {
    const errand = await this.written(input, business);
    const id = await this.idOf(errand);
    let posted: JobRequest | undefined;
    try {
      posted = await this.requests.publishRequest(id, errand.publishKey);
    } catch (e) {
      if (!isAppError(e, 'ERR_ILLEGAL_TRANSITION')) throw e;
      // It is no draft any more. Its time may have come, or it was posted on its own page.
      posted = await this.active(id);
    }
    this.forget(errand);
    // Cancelled on another page: the next tap writes a new one. The key of an earlier tap that posted
    // it still answers, with the errand as it is now.
    if (posted === undefined || posted.status === 'cancelled') throw new AppError('ERR_ILLEGAL_TRANSITION');
    return id;
  }

  /** The draft that says exactly this, for exactly this business. */
  private async written(
    input: CreateRequestInput,
    business: ErrandBusiness | undefined,
    again = false,
  ): Promise<SentErrand> {
    const says = JSON.stringify(input);
    while (this.sent !== null && (this.sent.cancelling || this.sent.says !== says)) {
      await this.takeBack(this.sent);
    }
    const errand = (this.sent ??= {
      input,
      says,
      createKey: newIdempotencyKey(),
      publishKey: newIdempotencyKey(),
      cancelKey: newIdempotencyKey(),
      id: null,
      unanswered: false,
      cancelling: false,
      business: null,
    });
    const id = await this.idOf(errand);
    try {
      await this.nameBusiness(errand, id, business);
    } catch (e) {
      if (again || !isAppError(e, 'ERR_ILLEGAL_TRANSITION')) throw e;
      // It was posted before it could be told, and so for the wrong business.
      await this.takeBack(errand);
      return this.written(input, business, true);
    }
    return errand;
  }

  private async idOf(errand: SentErrand): Promise<string> {
    if (errand.id !== null) return errand.id;
    errand.unanswered = true;
    try {
      errand.id = (await this.requests.createRequest(errand.input, errand.createKey)).id;
      return errand.id;
    } catch (e) {
      errand.unanswered = mayBeWritten(e);
      throw e;
    }
  }

  /** Says which business the draft is for, or that it is for none after one was named. */
  private async nameBusiness(errand: SentErrand, requestId: string, business?: ErrandBusiness): Promise<void> {
    if (business === undefined && errand.business === null) return;
    const details = business ?? { organizationId: null };
    const says = JSON.stringify(details);
    if (errand.business?.says !== says) errand.business = { says, key: newIdempotencyKey(), answered: false };
    const naming = errand.business;
    if (naming.answered) return;
    await this.requests.setRequestBusinessDetails({ requestId, ...details }, naming.key);
    naming.answered = true;
  }

  /** Cancels it, unless a provider answered to it. When the server cannot be reached this fails, for
   * the customer to try again. */
  private async takeBack(errand: SentErrand): Promise<void> {
    if (errand.id === null && errand.unanswered) {
      try {
        await this.idOf(errand);
      } catch (e) {
        if (errand.unanswered) throw e;
        // Refused, so it never was written.
      }
    }
    const status = errand.id !== null && (await this.active(errand.id))?.status;
    if (errand.id !== null && (status === 'draft' || status === 'published')) {
      errand.cancelling = true;
      try {
        await this.requests.cancelRequest(errand.id, 'replaced', errand.cancelKey);
      } catch (e) {
        // In that moment it was cancelled or went on on another page.
        if (!isAppError(e, 'ERR_JOB_NOT_CANCELLABLE')) throw e;
      }
    }
    this.forget(errand);
  }

  /** It as the server has it now, or undefined when it is over. */
  private async active(id: string): Promise<JobRequest | undefined> {
    return (await this.requests.getMyActiveJobs()).find((job) => job.id === id);
  }

  private forget(errand: SentErrand): void {
    if (this.sent === errand) this.sent = null;
  }
}
