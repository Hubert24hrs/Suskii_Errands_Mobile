// What a notice of the server says. It comes with two keys and never with text, and it goes through
// here wherever a page shows one.

import type { Dictionary } from '@/lib/i18n/en';

/** The title of the notice that comes with every approval of a step. */
export const KYC_APPROVED = 'notifKycApprovedTitle';

/** And of the one that comes when a step is refused, or its approval is taken back. */
export const KYC_REJECTED = 'notifKycRejectedTitle';

/** The words for a notice, or undefined for one this site has none for. */
export function noticeWords(
  dict: Dictionary,
  titleKey: string | undefined,
): { title: string; body: string } | undefined {
  const t = dict.notices;
  switch (titleKey) {
    case KYC_APPROVED:
      return { title: t.notifKycApprovedTitle, body: t.notifKycApprovedBody };
    case KYC_REJECTED:
      return { title: t.notifKycRejectedTitle, body: t.notifKycRejectedBody };
    default:
      return undefined;
  }
}
