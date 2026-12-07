import type { Metadata } from 'next';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { Container } from '@/components/Container';

type Props = {
  params: Promise<{ locale: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
};

const CUSTOMER_WEB_APP = 'https://app.suskiierrand.com';
/** The gateway's own query keys that the customer web app's return page reads. */
const FORWARDED = ['status', 'tx_ref', 'transaction_id'];

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const dict = await getDictionary(locale);
  return { title: dict.payReturn.metaTitle, robots: { index: false, follow: false } };
}

/**
 * Where the hosted checkout sends the customer back (the backend's default redirect,
 * `PUBLIC_SITE_URL/pay/return`). The query is the gateway's and proves nothing: the server
 * decides whether a payment went through, so this page never says it did. The app checks the
 * payment when it comes back to the front; somebody who paid on the website continues on the
 * customer web app, whose own return page checks it.
 */
export default async function PayReturnPage({ params, searchParams }: Props) {
  const { locale } = await params;
  const dict = await getDictionary(locale as Locale);
  const page = dict.payReturn;
  const query = await searchParams;
  const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);
  const status = (first(query.status) ?? '').toLowerCase();
  const notCompleted = status === 'cancelled' || status === 'failed';

  const forward = new URLSearchParams();
  for (const key of FORWARDED) {
    const value = first(query[key]);
    if (value) forward.set(key, value);
  }
  const rest = forward.toString();
  const webHref = `${CUSTOMER_WEB_APP}/pay/return${rest ? `?${rest}` : ''}`;

  return (
    <Container className="py-xxxl">
      <div className="mx-auto max-w-2xl text-center">
        <h1 className="text-display-small text-ink-primary dark:text-ink-dark-primary">
          {notCompleted ? page.notCompletedTitle : page.title}
        </h1>
        <p className="mt-md text-body-large text-ink-secondary dark:text-ink-dark-secondary">
          {notCompleted ? page.notCompletedBody : page.body}
        </p>
        <div className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
          <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">{page.webPrompt}</p>
          <a
            href={webHref}
            className="mt-md inline-block rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
          >
            {page.webCta}
          </a>
        </div>
      </div>
    </Container>
  );
}
