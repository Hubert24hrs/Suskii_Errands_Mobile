/**
 * The gateway's hosted checkout page, only when its address is https. The address comes from the
 * server, and a page that went wherever a response pointed would follow a plain-http or a
 * script URL just as readily, so anything else is treated as no checkout page at all.
 */
export function httpsCheckoutUrl(url: string | null | undefined): string | undefined {
  if (!url) return undefined;
  try {
    return new URL(url).protocol === 'https:' ? url : undefined;
  } catch {
    return undefined;
  }
}
