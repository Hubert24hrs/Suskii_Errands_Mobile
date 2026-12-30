// A sign-in that works on a device whose clock is wrong.
//
// A session's token says by the server's clock when it runs out, and supabase-js holds that against
// this device's. A phone in the wrong time zone, set right by hand, runs an hour ahead, and there
// every new token looks run out: each request renews it first, each renewal reads the profile, and
// that renews again, until the server has had enough and the person is signed out (seen in the app
// on 2026-12-27). So this learns from the server's answers how far the device's clock is off, and
// supabase-js reads its stored session with the end moved by as much.
import type { SupportedStorage } from '@supabase/supabase-js';

/** Answers tell the time to the second and take a while, and a clock a little out does no harm. */
const TOLERANCE = 30;

const seconds = (): number => Date.now() / 1000;

/** Falls only when this device's clock is set back. `performance.now()` runs on whatever the clock
 * says, though in some browsers not while the computer sleeps. */
const setting = (): number => seconds() - performance.now() / 1000;

export class SessionClock {
  /** By how many seconds this device's clock was ahead of the server's; below zero, behind. */
  private ahead = 0;
  /** `setting` at that moment. */
  private then = setting();

  /** `token` is the access token `supabase-js` would send now, renewed first if it has run out. */
  constructor(private readonly token: () => Promise<string | undefined>) {}

  /** For `createClient`'s `global.fetch`. */
  readonly fetch: typeof globalThis.fetch = async (input, init) => {
    const sent = seconds();
    const response = await fetch(input, init);
    const { pathname } = new URL(input instanceof Request ? input.url : input);
    if (pathname.startsWith('/auth/v1/')) {
      this.heard(sent, seconds(), await madeAt(response));
      return response;
    }
    this.heard(sent, seconds(), dateOf(response));
    if (response.status !== 401) return response;

    // Perhaps the clock was put right since the last answer, and the token believed for too long.
    // The refused request did nothing, so it goes again, if there is another token to send it with.
    const token = await this.token();
    const headers = new Headers(init?.headers);
    if (!token || headers.get('Authorization') === `Bearer ${token}`) return response;
    headers.set('Authorization', `Bearer ${token}`);
    return fetch(input, { ...init, headers });
  };

  /** For `createClient`'s `auth.storage`: the browser's own, read by this device's clock. Where a
   * browser has none to give, `undefined`, and supabase-js keeps the session in memory. */
  get storage(): SupportedStorage | undefined {
    if (!canStore()) return undefined;
    return {
      getItem: (key) => this.onThisClock(window.localStorage.getItem(key)),
      setItem: (key, value) => window.localStorage.setItem(key, value),
      removeItem: (key) => window.localStorage.removeItem(key),
    };
  }

  /** The end is worked out from the token each time: supabase-js also stores what it has read. */
  private onThisClock(stored: string | null): string | null {
    const session = parsed(stored);
    const end = typeof session?.access_token === 'string' ? endOf(session.access_token) : undefined;
    if (end === undefined) return stored;
    const setBack = Math.ceil(Math.max(0, this.then - setting()));
    return JSON.stringify({ ...session, expires_at: end + this.ahead - setBack });
  }

  /** The server's time was `server` at some moment between `sent` and `received`. */
  private heard(sent: number, received: number, server: number | undefined): void {
    if (server === undefined) return;
    this.then = setting();
    const least = sent - server - 1; // An answer's time is cut to the second.
    const most = received - server;
    if (this.ahead >= least && this.ahead <= most) return;
    this.ahead = least > TOLERANCE || most < -TOLERANCE ? Math.ceil(least) : 0;
  }
}

type Json = Record<string, unknown>;

/** The data service lets a browser read when it answered. */
function dateOf(response: Response): number | undefined {
  const date = Date.parse(response.headers.get('date') ?? '');
  return Number.isNaN(date) ? undefined : date / 1000;
}

/** The sign-in service does not, but a session says when it ends and how long it lasts. */
async function madeAt(response: Response): Promise<number | undefined> {
  const { expires_at: end, expires_in: lasts } = parsed(await response.clone().text()) ?? {};
  return typeof end === 'number' && typeof lasts === 'number' ? end - lasts : undefined;
}

function endOf(token: string): number | undefined {
  try {
    const claims = parsed(atob((token.split('.')[1] ?? '').replace(/-/g, '+').replace(/_/g, '/')));
    return typeof claims?.exp === 'number' ? claims.exp : undefined;
  } catch {
    return undefined;
  }
}

function parsed(text: string | null): Json | undefined {
  try {
    const value: unknown = JSON.parse(text ?? '');
    return typeof value === 'object' && value !== null ? (value as Json) : undefined;
  } catch {
    return undefined;
  }
}

/** Storage may be missing (on the server), switched off or full. */
function canStore(): boolean {
  try {
    window.localStorage.setItem('suskii-try', '1');
    window.localStorage.removeItem('suskii-try');
    return true;
  } catch {
    return false;
  }
}
