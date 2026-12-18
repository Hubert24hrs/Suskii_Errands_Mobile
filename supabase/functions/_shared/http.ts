export function json(body: unknown, status = 200, headers: HeadersInit = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", ...headers },
  });
}

/** Stable error body for client-facing functions: the code is what the apps localise. */
export function errorResponse(status: number, code: string): Response {
  return json({ error: { code } }, status);
}

/**
 * Error body for Supabase Auth hooks. Auth reads `error.http_code` and `error.message`
 * (Send SMS hook documentation).
 */
export function hookError(httpCode: number, message: string): Response {
  return json({ error: { http_code: httpCode, message } }, httpCode);
}

/**
 * CORS for a function a website calls with a signed-in session. The token travels in the
 * Authorization header, never a cookie, so any origin is safe. The allowed request headers are the
 * ones Supabase's client libraries send (`@supabase/supabase-js/cors`, which `withSupabase` uses
 * by default), so moving a function behind this never narrows what a browser may send.
 * `x-request-id` is exposed so a page can show it with an error, as the apps do.
 */
export const BROWSER_CORS_HEADERS: Record<string, string> = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers":
    "authorization, x-client-info, apikey, content-type, x-retry-count, traceparent, tracestate, baggage",
  "access-control-allow-methods": "POST, OPTIONS",
  "access-control-expose-headers": "x-request-id",
  "access-control-max-age": "86400",
};

const EXPOSE = "access-control-expose-headers";

/**
 * Answers a CORS preflight, or adds the CORS headers to `handle`'s response. Wrap it outside
 * `instrument()`, so the 500 an uncaught error becomes still reaches the page that asked. A
 * header an inner layer already exposes (`withSupabase` exposes its error-code header) stays
 * exposed.
 */
export async function withBrowserCors(req: Request, handle: (req: Request) => Promise<Response>): Promise<Response> {
  const response = req.method === "OPTIONS" ? new Response(null, { status: 204 }) : await handle(req);
  const headers = new Headers(response.headers);
  const exposed = new Set(
    (headers.get(EXPOSE) ?? "").split(",").map((name) => name.trim().toLowerCase()).filter(Boolean),
  );
  for (const [k, v] of Object.entries(BROWSER_CORS_HEADERS)) headers.set(k, v);
  exposed.add(BROWSER_CORS_HEADERS[EXPOSE]);
  headers.set(EXPOSE, [...exposed].join(", "));
  return new Response(response.body, { status: response.status, headers });
}
