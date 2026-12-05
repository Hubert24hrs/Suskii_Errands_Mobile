import { redirect } from 'next/navigation';

/**
 * The gateway's redirect target (`${PUBLIC_SITE_URL}/pay/return`) has no
 * locale; it moves to the localized return page with the query intact.
 */
export default async function PayReturnRedirect({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const params = await searchParams;
  const query = new URLSearchParams();
  for (const [key, value] of Object.entries(params)) {
    for (const v of Array.isArray(value) ? value : value === undefined ? [] : [value]) {
      query.append(key, v);
    }
  }
  const suffix = query.toString();
  redirect(`/en/pay/return${suffix ? `?${suffix}` : ''}`);
}
