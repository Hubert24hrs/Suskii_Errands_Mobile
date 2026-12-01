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
 * CORS for a function the website calls with the customer's session. The token travels in the
 * Authorization header, never a cookie, so any origin is safe. Mirrors `geocode/handler.ts`.
 */
export const BROWSER_CORS_HEADERS: Record<string, string> = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, x-client-info, apikey, content-type",
  "access-control-allow-methods": "POST, OPTIONS",
  "access-control-max-age": "86400",
};

/** Answers a CORS preflight, or adds the CORS headers to `handle`'s response. */
export async function withBrowserCors(req: Request, handle: (req: Request) => Promise<Response>): Promise<Response> {
  const response = req.method === "OPTIONS" ? new Response(null, { status: 204 }) : await handle(req);
  const headers = new Headers(response.headers);
  for (const [k, v] of Object.entries(BROWSER_CORS_HEADERS)) headers.set(k, v);
  return new Response(response.body, { status: response.status, headers });
}
