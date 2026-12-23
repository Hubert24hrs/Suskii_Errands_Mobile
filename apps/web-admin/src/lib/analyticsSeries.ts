// What the analytics page offers and how its figures read. Pure and import-free at runtime
// (type imports only), so `node --test` can load it.

import type { AnalyticsMetric, AnalyticsSeries } from '../mocks/types';
import type { MoneyLike } from './money';

/** What the daily views can answer. None of them counts the people who used the app. */
export const ANALYTICS_METRICS: AnalyticsMetric[] = [
  'gmv',
  'jobs_completed',
  'offer_acceptance_rate',
  'dispute_rate',
];

/** The countries that are open. */
export const ANALYTICS_COUNTRIES = ['NG', 'RW'];

/** One point as words. An amount arrives in minor units, a rate as a percentage. */
export function figureText(
  series: Pick<AnalyticsSeries, 'metric' | 'currency'>,
  value: number,
  formatMoney: (money: MoneyLike) => string,
): string {
  switch (series.metric) {
    case 'gmv':
      return formatMoney({ amountMinor: value, currency: series.currency });
    case 'jobs_completed':
      return value.toLocaleString('en-GB');
    case 'offer_acceptance_rate':
    case 'dispute_rate':
      return `${value.toLocaleString('en-GB', { maximumFractionDigits: 1 })}%`;
  }
}
