// A sign-in that works on a device whose clock is wrong.
//
// supabase-js holds the end of the session's token, which the server states by its own clock,
// against this device's. A phone in the wrong time zone, set right by hand, runs an hour ahead, and
// there every new token looks run out: each request renews it first, each renewal reads the profile,
// and that renews again, until the server has had enough and the person is signed out (seen in the
// app on 2026-12-27). So here a token lasts from when it was asked for, by this device's clock.
//
// That count is off once somebody puts the clock right. The server then refuses a token this device
// still believes in, and the request goes again with a renewed one.

/** The `fetch` for `createClient`. `renew` gives a new access token: supabase-js makes one renewal
 * of all that a page asks for at once. */
export function deviceClockFetch(renew: () => Promise<string | undefined>): typeof fetch {
  return async (input, init) => {
    const askedAt = Math.floor(Date.now() / 1000);
    const response = await fetch(input, init);
    const { pathname } = new URL(input instanceof Request ? input.url : input);
    if (pathname.startsWith('/auth/v1/')) return countedFrom(askedAt, response);
    if (response.status !== 401 || !pathname.startsWith('/rest/v1/') || !(await saysRunOut(response))) {
      return response;
    }

    const token = await renew();
    if (!token) return response;
    const headers = new Headers(init?.headers);
    headers.set('Authorization', `Bearer ${token}`);
    return fetch(input, { ...init, headers });
  };
}

/** A session as it is answered, its end moved to this device's time. Any other answer as it is. */
async function countedFrom(askedAt: number, response: Response): Promise<Response> {
  if (!response.ok) return response;
  const body: unknown = await response.clone().json().catch(() => undefined);
  if (typeof body !== 'object' || body === null || !('access_token' in body)) return response;
  if (!('expires_in' in body) || typeof body.expires_in !== 'number') return response;
  return new Response(JSON.stringify({ ...body, expires_at: askedAt + body.expires_in }), response);
}

/** A token refused for any other reason may be refused again, renewed or not. */
async function saysRunOut(response: Response): Promise<boolean> {
  const body: unknown = await response.clone().json().catch(() => undefined);
  return typeof body === 'object' && body !== null && 'message' in body && body.message === 'JWT expired';
}
