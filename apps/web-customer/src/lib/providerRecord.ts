import type { Dictionary } from '@/lib/i18n/en';
import type { Offer, RankedOffer } from '@/mocks/types';

/** Fills a `{count}` template, picking the singular form for 1. */
export function countLabel(one: string, many: string, count: number): string {
  return (count === 1 ? one : many).replace('{count}', String(count));
}

/**
 * The line a customer compares providers by. A rating stands there only when somebody gave one,
 * and what nobody could read is left out. The level `new` is left out too: the server has raised
 * nobody above it so far, so it would call a provider with a hundred jobs new. So is `verified` where
 * the badge beside the name says the same word.
 */
export function providerRecord(dict: Dictionary, offer: Offer, rank?: RankedOffer): string {
  const t = dict.offers;
  const ratings = rank?.ratingCount ?? offer.providerRatingCount ?? 0;
  const jobs = offer.providerJobsCompleted;
  const level = offer.providerTrustLevel;
  return [
    level === 'new' || (level === 'verified' && offer.providerVerified) ? '' : t.trustLevels[level],
    ratings === 0 ? '' : `★ ${(rank?.ratingAvg ?? offer.providerRating).toFixed(1)}`,
    ratings === 0 ? '' : countLabel(t.ratingCountLabelOne, t.ratingCountLabel, ratings),
    jobs === undefined ? '' : jobs === 0 ? t.noJobsYet : countLabel(t.jobsDoneOne, t.jobsDone, jobs),
  ]
    .filter((part) => part !== '')
    .join(' · ');
}
