// The errand behind the request form, or behind one conversation with Ask Suskii, until it is posted.
//
// Posting writes a draft and then publishes it, and a written draft cannot be changed. So it is kept
// while the customer asks for the same errand, and when they correct something another one is written
// and the old one cancelled. The old one may not stay: a draft with a time posts itself, and one
// whose answer got lost may be posted already. Once a provider answered to that one it does stay,
// because the next errand in a conversation may be another one altogether. It is RequestDraft of the
// app (apps/mobile/lib/features/customer/request_draft.dart), with the business it is for.

import type { requestRepository } from '@/lib/repositories';
import { AppError, isAppError, type ErrorCode } from '@/mocks/errors';
import type {
  CreateRequestInput,
  JobRequest,
  PlaceRef,
  RequestBusinessDetailsInput,
} from '@/mocks/types';
import { newIdempotencyKey } from './idempotency';

type Requests = Pick<
  typeof requestRepository,
  'createRequest' | 'setRequestBusinessDetails' | 'publishRequest' | 'cancelRequest' | 'getMyActiveJobs'
>;

/** The business an errand is for. A personal one goes without. */
export type ErrandBusiness = Omit<RequestBusinessDetailsInput, 'requestId'>;

/** An errand the server has. Every step has its own key: tried again, it is done once. */
interface WrittenErrand {
  id: string;
  /** What it was written from, as text. Empty once it is not to be posted from here any more. */
  says: string;
  publishKey: string;
  cancelKey: string;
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

/** Nobody will do it any more. For up to an hour after it ran out its keys still answer with it. */
const isGone = ({ status }: JobRequest): boolean => status === 'cancelled' || status === 'expired';

const place = (at?: PlaceRef) => at && [at.label, at.landmarkNote, at.point?.latitude, at.point?.longitude];

/** Every field of an errand that its row shows again, which is all but the two left out here. A field
 * that is new in CreateRequestInput does not compile until it is named here: forgotten, a correction of
 * it alone could be taken for the errand before it. The photos come back in any order. */
const SHOWN: {
  [Field in keyof Required<Omit<CreateRequestInput, 'customCategoryLabel' | 'viaAskSuskii'>>]: (
    errand: CreateRequestInput | JobRequest,
  ) => unknown;
} = {
  categoryId: (errand) => errand.categoryId,
  isCustomCategory: (errand) => errand.isCustomCategory ?? false,
  description: (errand) => errand.description,
  pickup: (errand) => place(errand.pickup),
  destination: (errand) => place(errand.destination),
  urgency: (errand) => errand.urgency ?? 'standard',
  scheduledAt: (errand) => errand.scheduledAt,
  preferredPrice: (errand) => errand.preferredPrice?.amountMinor,
  itemFloat: (errand) => errand.itemFloat?.amountMinor,
  declaredValue: (errand) => errand.declaredValue?.amountMinor,
  mediaPaths: (errand) => [...(errand.mediaPaths ?? [])].sort(),
};

const shown = (errand: CreateRequestInput | JobRequest): string =>
  JSON.stringify(Object.values(SHOWN).map((of) => of(errand)));

export class PostedErrand {
  /** The errand on the screen, and those before it that are not cancelled yet. */
  private written: WrittenErrand[] = [];
  /** What went out with `createKey` and got no answer, the latest first. What is corrected goes out
   * with the same key, so of all of them the server writes one at most. */
  private unanswered: CreateRequestInput[] = [];
  private createKey = newIdempotencyKey();
  private tap: Promise<string> | null = null;

  constructor(private readonly requests: Requests) {}

  /** Whether exactly this is written and only has to be posted. */
  has(input: CreateRequestInput): boolean {
    return this.find(input) !== undefined;
  }

  /** Writes it as a draft, and answers its id. */
  write(input: CreateRequestInput, business?: ErrandBusiness): Promise<string> {
    return this.oneTap(async () => {
      // Written by an earlier tap, it may have been cancelled on another page.
      const earlier = this.find(input);
      if (earlier && !(await this.active(earlier.id))) this.forget(earlier);
      return (await this.ready(input, business)).id;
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
    const errand = await this.ready(input, business);
    let job: JobRequest | undefined;
    try {
      job = await this.requests.publishRequest(errand.id, errand.publishKey);
    } catch (e) {
      if (!isAppError(e, 'ERR_ILLEGAL_TRANSITION')) throw e;
      // It is no draft any more. Its time may have come, or it was posted on its own page.
      job = await this.active(errand.id);
    }
    // Cancelled on another page: the next tap writes a new one. The key of an earlier tap that posted
    // it still answers, with the errand as it is now.
    if (job === undefined || isGone(job)) {
      this.forget(errand);
      throw new AppError('ERR_ILLEGAL_TRANSITION');
    }
    this.written = [];
    return errand.id;
  }

  /** The draft that says exactly this, for exactly this business, the only one left to be posted. */
  private async ready(
    input: CreateRequestInput,
    business: ErrandBusiness | undefined,
    again = false,
  ): Promise<WrittenErrand> {
    const earlier = this.find(input);
    if (earlier) await this.settle();
    const errand = earlier ?? (await this.create(input));
    try {
      await this.nameBusiness(errand, business);
    } catch (e) {
      if (again || !isAppError(e, 'ERR_ILLEGAL_TRANSITION')) throw e;
      // It was posted before it could be told, and so for the wrong business.
      errand.says = '';
      return this.ready(input, business, true);
    }
    // Not before: the old one may be live, and the server may refuse this one.
    await this.takeBackAllBut(errand);
    return errand;
  }

  private async create(input: CreateRequestInput): Promise<WrittenErrand> {
    const says = JSON.stringify(input);
    for (;;) {
      // With a time it posts itself. Were the cancel of the old one lost and the customer gone, both
      // would be posted, so here the old one goes first.
      if (input.scheduledAt) await this.takeBackAllBut(undefined);
      const others = this.unanswered.filter((sent) => JSON.stringify(sent) !== says);
      let job: JobRequest;
      try {
        job = await this.send(input, others);
      } catch (e) {
        if (!isAppError(e, 'ERR_IDEMPOTENCY_KEY_REUSED')) throw e;
        // One of the others is written.
        await this.settle();
        this.createKey = newIdempotencyKey();
        continue;
      }
      // An earlier tap wrote it, and it was cancelled on another page since.
      if (isGone(job)) continue;
      const errand = this.keep(job.id);
      // For a pin, a note, a photo or the name of a custom service the server does not say that the key
      // belongs to another errand. It answers with that one.
      const isThis =
        others.length === 0 ||
        (shown(job) === shown(input) &&
          others.every((sent) => sent.customCategoryLabel === input.customCategoryLabel));
      if (isThis) {
        errand.says = says;
        return errand;
      }
    }
  }

  /** Finds out whether one of the unanswered is written, by sending them again. */
  private async settle(): Promise<void> {
    while (this.unanswered.length > 0) {
      const [latest, ...others] = this.unanswered;
      try {
        this.keep((await this.send(latest, others)).id);
      } catch (e) {
        if (mayBeWritten(e)) throw e;
        // Refused, so it never was.
      }
    }
  }

  /** Sends it with the key the unanswered `others` went out with. */
  private async send(input: CreateRequestInput, others: CreateRequestInput[]): Promise<JobRequest> {
    try {
      const job = await this.requests.createRequest(input, this.createKey);
      this.unanswered = [];
      this.createKey = newIdempotencyKey();
      return job;
    } catch (e) {
      this.unanswered = mayBeWritten(e) ? [input, ...others] : others;
      throw e;
    }
  }

  /** Says which business the draft is for, or that it is for none after one was named. */
  private async nameBusiness(errand: WrittenErrand, business: ErrandBusiness | undefined): Promise<void> {
    if (business === undefined && errand.business === null) return;
    const details = business ?? { organizationId: null };
    const says = JSON.stringify(details);
    if (errand.business?.says !== says) errand.business = { says, key: newIdempotencyKey(), answered: false };
    const naming = errand.business;
    if (naming.answered) return;
    await this.requests.setRequestBusinessDetails({ requestId: errand.id, ...details }, naming.key);
    naming.answered = true;
  }

  /** Cancels the others, unless a provider answered to them. When the server cannot be reached this
   * fails, for the customer to try again. */
  private async takeBackAllBut(kept: WrittenErrand | undefined): Promise<void> {
    const others = this.written.filter((errand) => errand !== kept);
    if (others.length === 0) return;
    const jobs = await this.requests.getMyActiveJobs();
    for (const errand of others) {
      const status = jobs.find((job) => job.id === errand.id)?.status;
      // It stays, and is still known here when the customer asks for the same again.
      if (status !== undefined && status !== 'draft' && status !== 'published') continue;
      if (status !== undefined) {
        // Whatever comes of the cancel, it is not posted from here any more.
        errand.says = '';
        try {
          await this.requests.cancelRequest(errand.id, 'replaced', errand.cancelKey);
        } catch (e) {
          // In that moment it was cancelled or went on on another page.
          if (!isAppError(e, 'ERR_JOB_NOT_CANCELLABLE')) throw e;
        }
      }
      this.forget(errand);
    }
  }

  /** It as the server has it now, or undefined when it is over. */
  private async active(id: string): Promise<JobRequest | undefined> {
    return (await this.requests.getMyActiveJobs()).find((job) => job.id === id);
  }

  private find(input: CreateRequestInput): WrittenErrand | undefined {
    const says = JSON.stringify(input);
    return this.written.find((errand) => errand.says === says);
  }

  private keep(id: string): WrittenErrand {
    const keys = { publishKey: newIdempotencyKey(), cancelKey: newIdempotencyKey() };
    const errand: WrittenErrand = { id, says: '', ...keys, business: null };
    this.written.push(errand);
    return errand;
  }

  private forget(errand: WrittenErrand): void {
    this.written = this.written.filter((other) => other !== errand);
  }
}
