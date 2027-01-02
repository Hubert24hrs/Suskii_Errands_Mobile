// A provider's ID on its way to the server, from the tap on "Send" to its answer. It belongs to the
// person and not to the form, which may be left while it sends.
//
// A call without an answer may have arrived all the same, or arrive later, even after the person has
// put the number right and sent again. So all forms go out with one key until the server has written
// something under it. It writes one form for one key: of all those without an answer it takes one at
// most, and a late one is turned away. When it says that the key is used
// (ERR_IDEMPOTENCY_KEY_REUSED), a form before this one is on file, and this one follows under a new key
// and takes its place. That is what PostedErrand does for an errand (src/lib/postedErrand.ts).
//
// A refusal leaves the key as it is: the server lets go of it with everything else it undoes, and says
// nothing about the forms before.

import type { providerKycRepository } from '@/lib/repositories';
import { ErrorCodes, isAppError } from '@/mocks/errors';
import type {
  CountryPack,
  IdentityInput,
  KycStepInput,
  ProviderKycProfile,
} from '@/mocks/types';
import { lastSentAt, needsHandOver } from './idState';
import { newIdempotencyKey } from './idempotency';
import { within } from './within';

type Kyc = Pick<typeof providerKycRepository, 'submitIdentity' | 'submitStep' | 'submitForReview'>;

/** The whole form, or the photo alone for a number that is on file. */
export type IdToSend = IdentityInput | Extract<KycStepInput, { kind: 'id_document_capture' }>;

/** How long somebody is asked to wait, in milliseconds. A phone's picture of half a megabyte needs the
 * two minutes on a line of five kilobytes a second. */
const WAIT = { picture: 120_000, form: 60_000, again: 30_000, handOver: 60_000 };

/** The picture of an ID. It goes up once, however often the form is sent: a second copy would be
 * another form to the server, and it takes ten a day. */
export class IdPicture {
  private there = false;
  private keep: (path: string) => void = () => {};
  private readonly path = new Promise<string>((resolve) => {
    this.keep = resolve;
  });

  constructor(
    readonly file: File,
    private readonly upload: (file: File) => Promise<string>,
  ) {}

  /** The same picture, for a server that does not have it after all. */
  again(): IdPicture {
    return new IdPicture(this.file, this.upload);
  }

  /** Where it is once it is there. On a slow line it can take longer than anybody is asked to wait, and
   * arrive all the same: a further try takes whichever copy gets there first. */
  async arrival(): Promise<string> {
    if (!this.there) {
      const another = this.upload(this.file).then((path) => {
        this.there = true;
        this.keep(path);
      });
      await within(WAIT.picture, Promise.race([this.path, another]));
    }
    return this.path;
  }
}

/** What became of one tap on "Send". `earlier` says that a form of an earlier tap had got there. */
export type IdOutcome =
  | { how: 'sent'; profile: ProviderKycProfile; earlier: boolean }
  /** Staff have approved the number meanwhile, so the form asks for the wrong thing now. */
  | { how: 'checked'; earlier: boolean }
  /** `uploaded` is false while the picture had not arrived. */
  | { how: 'failed'; error: unknown; uploaded: boolean; earlier: boolean }
  /** The person has signed out. Nothing more was sent, and it is nothing for whoever comes next. */
  | { how: 'over' };

/** What the page shows of it. */
export interface IdOnItsWay {
  trip: 'uploading' | 'sending' | null;
  /** It failed after the form was left. */
  lost: boolean;
}

const QUIET: IdOnItsWay = { trip: null, lost: false };

/** The server did not say what became of it. */
const noAnswer = (error: unknown): boolean =>
  !isAppError(error) || error.code === ErrorCodes.network || error.code === ErrorCodes.unknown;

/** Whether the number that was just sent stands there refused, and not one attempt further than when
 * the form was opened. It was sent before, arrived in silence and was refused since. The server then
 * repeats what it said to the same form under the same key, and writes nothing. */
function wasOldAnswer(input: IdToSend, openedOn: ProviderKycProfile, answer: ProviderKycProfile): boolean {
  if ('kind' in input) return false;
  const number = ({ steps }: ProviderKycProfile) => steps.find((step) => step.kind === 'government_id');
  const now = number(answer);
  return now?.status === 'rejected' && now.attemptCount === number(openedOn)?.attemptCount;
}

/** Where the tab keeps the key, so that a page loaded again after "No connection" still knows it. It
 * goes when the person signs out (`forgetPersonInTab`). */
const KEPT_KEY = 'suskii.idKey';

function keptKey(): string | undefined {
  try {
    const key = globalThis.sessionStorage.getItem(KEPT_KEY);
    return key !== null && /^[0-9a-f-]{36}$/.test(key) ? key : undefined;
  } catch {
    // No storage, or none for this page.
    return undefined;
  }
}

function keepKey(key: string): void {
  try {
    globalThis.sessionStorage.setItem(KEPT_KEY, key);
  } catch {
    // Then it lasts as long as the page.
  }
}

export class SentIdentity {
  /** The key of every form until the server has written one. */
  private key = keptKey() ?? newIdempotencyKey();
  private tap: Promise<IdOutcome> | null = null;
  private now = QUIET;
  private readonly listeners = new Set<() => void>();
  /** One key for everything that was sent at one time, by that time. */
  private readonly handOvers = new Map<string, { key: string; told: boolean }>();

  constructor(private readonly kyc: Kyc) {}

  /** For `useSyncExternalStore`. */
  readonly onChange = (listener: () => void): (() => void) => {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  };
  readonly onItsWay = (): IdOnItsWay => this.now;

  private show(now: IdOnItsWay): void {
    this.now = now;
    this.listeners.forEach((listener) => listener());
  }

  /** For a failure nobody was there to read. The page says it until a form is opened again. */
  sayLost(): void {
    this.show({ trip: null, lost: true });
  }

  forgetLost(): void {
    if (this.now.lost) this.show({ ...this.now, lost: false });
  }

  /**
   * Sends the picture, and then the form with its place. `openedOn` is what the form was opened on,
   * `person` is who is signed in, and `watchSession` tells when that changes. Pressed again while it is
   * on its way, it is the same tap.
   */
  send(what: {
    openedOn: ProviderKycProfile;
    picture?: IdPicture;
    form: (path?: string) => IdToSend;
    person?: string | null;
    watchSession: (onChange: (userId: string | null) => void) => () => void;
  }): Promise<IdOutcome> {
    this.tap ??= this.run(what).finally(() => {
      this.tap = null;
    });
    return this.tap;
  }

  private async run({
    openedOn,
    picture,
    form,
    person,
    watchSession,
  }: Parameters<SentIdentity['send']>[0]): Promise<IdOutcome> {
    // Listened to all the time and not compared at the end: somebody may sign out and in again while a
    // call hangs.
    let gone = false;
    const stopWatching = watchSession((userId) => {
      if (person === undefined) person = userId;
      if (userId !== person) gone = true;
    });
    const letGo = holdTab();
    const tap = { gone: () => gone, earlier: false };
    let uploaded = picture === undefined;
    try {
      let path: string | undefined;
      if (picture !== undefined) {
        this.show({ trip: 'uploading', lost: false });
        path = await picture.arrival();
        uploaded = true;
      }
      if (gone) return { how: 'over' };
      this.show({ trip: 'sending', lost: false });
      const profile = await this.deliver(form(path), openedOn, tap);
      return gone ? { how: 'over' } : { how: 'sent', profile, earlier: tap.earlier };
    } catch (error) {
      if (gone) return { how: 'over' };
      return isAppError(error, ErrorCodes.kycStepInvalid)
        ? { how: 'checked', earlier: tap.earlier }
        : { how: 'failed', error, uploaded, earlier: tap.earlier };
    } finally {
      stopWatching();
      letGo();
      this.show(QUIET);
    }
  }

  /** Sends it under the key of the forms before it that got no answer. */
  private async deliver(
    input: IdToSend,
    openedOn: ProviderKycProfile,
    tap: { gone: () => boolean; earlier: boolean },
  ): Promise<ProviderKycProfile> {
    for (;;) {
      try {
        const profile = await this.ask(input, tap.gone);
        this.takeNewKey();
        if (tap.earlier || tap.gone() || !wasOldAnswer(input, openedOn, profile)) return profile;
      } catch (error) {
        if (!isAppError(error, ErrorCodes.idempotencyKeyReused)) throw error;
        this.takeNewKey();
        if (tap.earlier || tap.gone()) throw error;
      }
      // The key belonged to a form before this one. Nothing was sent under the new one yet, so this comes
      // once.
      tap.earlier = true;
    }
  }

  private takeNewKey(): void {
    this.key = newIdempotencyKey();
    keepKey(this.key);
  }

  /** The server keeps its answer under the key. Without one, the same call once more tells for certain
   * what became of it, or brings there what was lost on the way. */
  private async ask(input: IdToSend, gone: () => boolean): Promise<ProviderKycProfile> {
    const { key } = this;
    keepKey(key);
    const call = (ms: number) =>
      within(ms, 'kind' in input ? this.kyc.submitStep(input, key) : this.kyc.submitIdentity(input, key));
    try {
      return await call(WAIT.form);
    } catch (error) {
      if (gone() || !noAnswer(error)) throw error;
    }
    return call(WAIT.again);
  }

  /**
   * Tells the server that everything it asks for is there (`submit_kyc_for_review`), which is what puts
   * the person before an officer. The tap that sends the last piece does it, and the page once more when
   * it opens, where that call or its answer got lost. Answers how everything stands then, or undefined
   * when there was nothing to tell or nobody heard it: that is quiet, because there is nothing the
   * person could do about it.
   */
  async handOver(
    profile: ProviderKycProfile,
    pack: CountryPack | undefined,
  ): Promise<ProviderKycProfile | undefined> {
    const sentAt = lastSentAt(profile)?.toISOString();
    if (sentAt === undefined || !needsHandOver(profile, pack)) return undefined;
    const handOver = this.handOvers.get(sentAt) ?? { key: newIdempotencyKey(), told: false };
    this.handOvers.set(sentAt, handOver);
    if (handOver.told) return undefined;
    handOver.told = true;
    try {
      return await within(WAIT.handOver, this.kyc.submitForReview(handOver.key));
    } catch {
      handOver.told = false;
      return undefined;
    }
  }
}

/** While an ID is on its way the browser asks before it closes the tab, which would end it. */
function holdTab(): () => void {
  if (typeof window === 'undefined') return () => {};
  const ask = (event: BeforeUnloadEvent) => {
    event.preventDefault();
    // What browsers before 2023 go by.
    event.returnValue = '';
  };
  window.addEventListener('beforeunload', ask);
  return () => window.removeEventListener('beforeunload', ask);
}
