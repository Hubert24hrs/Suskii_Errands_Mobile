// Cloudflare Turnstile on the sign-in forms. Off unless NEXT_PUBLIC_TURNSTILE_SITE_KEY was set at
// build time: then no script is loaded, no widget is drawn, and every auth call goes out exactly
// as it did before. When it is on, Supabase Auth checks a token on a password sign-in, a sign-up,
// a resend and a password reset. A token is good for one call, so each call asks for its own
// (`token()`), and the widget starts on the next one as soon as one is handed out.

import { useCallback, useRef } from 'react';
import { AppError, ErrorCodes } from '@/mocks/errors';

const SITE_KEY = process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY ?? '';
const SCRIPT_URL = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
/** How long a call waits for a token, which may need the person to tick the box. */
const TOKEN_WAIT_MS = 120_000;

interface TurnstileApi {
  render(container: HTMLElement, options: Record<string, unknown>): string;
  reset(widgetId: string): void;
  remove(widgetId: string): void;
}

type WithTurnstile = typeof window & { turnstile?: TurnstileApi };

let loading: Promise<TurnstileApi> | null = null;

function loadTurnstile(): Promise<TurnstileApi> {
  const loaded = (window as WithTurnstile).turnstile;
  if (loaded) return Promise.resolve(loaded);
  loading ??= new Promise<TurnstileApi>((resolve, reject) => {
    const script = document.createElement('script');
    script.src = SCRIPT_URL;
    script.async = true;
    script.onload = () => {
      const api = (window as WithTurnstile).turnstile;
      if (api) resolve(api);
      else reject(new Error('Turnstile did not load'));
    };
    script.onerror = () => {
      loading = null;
      script.remove();
      reject(new Error('Turnstile did not load'));
    };
    document.head.appendChild(script);
  });
  return loading;
}

interface WidgetState {
  /** Bumped on every attach and detach, so a late script load never draws a second widget. */
  generation: number;
  api: TurnstileApi | null;
  id: string | null;
  /** A token not handed out yet. */
  ready: string | null;
  /** Calls waiting for the next token; null tells them none is coming. */
  waiting: Array<(token: string | null) => void>;
  failed: boolean;
}

export interface Turnstile {
  /** False when no site key was built in: draw nothing, and `token()` answers undefined. */
  enabled: boolean;
  /** For the element the widget is drawn in. */
  ref: (node: HTMLElement | null) => void;
  /** A fresh token for one auth call, or undefined when Turnstile is off. */
  token: () => Promise<string | undefined>;
}

/** Starts the widget on its next token, outside the callback that delivered the last one. */
function renew(state: WidgetState): void {
  setTimeout(() => {
    if (state.api && state.id !== null) state.api.reset(state.id);
  }, 0);
}

/** Tells every waiting call that no token is coming. */
function release(state: WidgetState): void {
  for (const waiter of state.waiting.splice(0)) waiter(null);
}

export function useTurnstile(): Turnstile {
  const stateRef = useRef<WidgetState>({
    generation: 0,
    api: null,
    id: null,
    ready: null,
    waiting: [],
    failed: false,
  });

  const ref = useCallback((node: HTMLElement | null) => {
    if (!SITE_KEY) return;
    const state = stateRef.current;
    const generation = ++state.generation;
    if (state.api && state.id !== null) state.api.remove(state.id);
    state.api = null;
    state.id = null;
    state.ready = null;
    if (node === null) return;
    state.failed = false;
    loadTurnstile().then(
      (api) => {
        if (state.generation !== generation) return;
        state.api = api;
        state.id = api.render(node, {
          sitekey: SITE_KEY,
          appearance: 'interaction-only',
          'refresh-expired': 'auto',
          callback: (token: string) => {
            const waiter = state.waiting.shift();
            if (waiter) {
              waiter(token);
              renew(state);
            } else {
              state.ready = token;
            }
          },
          'expired-callback': () => {
            state.ready = null;
          },
          'error-callback': () => {
            state.ready = null;
            release(state);
          },
        });
      },
      () => {
        if (state.generation !== generation) return;
        state.failed = true;
        release(state);
      },
    );
  }, []);

  const token = useCallback(async (): Promise<string | undefined> => {
    if (!SITE_KEY) return undefined;
    const state = stateRef.current;
    if (state.ready !== null) {
      const ready = state.ready;
      state.ready = null;
      renew(state);
      return ready;
    }
    if (state.failed) throw new AppError(ErrorCodes.captchaFailed);
    const next = await new Promise<string | null>((resolve) => {
      const done = (value: string | null) => {
        clearTimeout(timer);
        resolve(value);
      };
      const timer = setTimeout(() => {
        state.waiting = state.waiting.filter((waiter) => waiter !== done);
        resolve(null);
      }, TOKEN_WAIT_MS);
      state.waiting.push(done);
    });
    if (next === null) throw new AppError(ErrorCodes.captchaFailed);
    return next;
  }, []);

  return { enabled: SITE_KEY !== '', ref, token };
}
