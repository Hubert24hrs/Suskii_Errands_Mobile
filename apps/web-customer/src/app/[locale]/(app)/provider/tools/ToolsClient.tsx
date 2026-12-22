'use client';

import { useEffect, useRef, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { providerToolsRepository, walletRepository } from '@/lib/repositories';
import { newIdempotencyKey } from '@/lib/idempotency';
import { formatMoney } from '@/lib/money';
import type { GoalPeriod } from '@/mocks/types';
import { MoneyField } from '@/components/MoneyField';
import { StateBlock } from '@/components/StateBlock';
import {
  Notice,
  ProviderPage,
  btnPrimary,
  card,
  errorText,
  fill,
  labelClass,
  mutedText,
  pageTitle,
  sectionTitle,
} from '../_shared';

function percent(value: number): string {
  return `${Math.round(value * 100)}%`;
}

export function ToolsClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.provider.tools;
  return (
    <ProviderPage locale={locale} dict={dict}>
      <h1 className={pageTitle}>{t.title}</h1>
      <Insights dict={dict} />
      <Goal dict={dict} />
      <Heatmap dict={dict} />
    </ProviderPage>
  );
}

function Insights({ dict }: { dict: Dictionary }) {
  const t = dict.provider.tools;
  const insights = useQuery({ queryKey: ['provider', 'insights'], queryFn: () => providerToolsRepository.getInsights() });
  return (
    <section className={`${card} flex flex-col gap-md`} data-testid="tools-insights">
      <h2 className={sectionTitle}>{t.insights}</h2>
      {insights.isPending ? (
        <StateBlock variant="loading" />
      ) : insights.isLoadingError ? (
        <StateBlock variant="error" errorMessage={errorText(dict, insights.error)} retryLabel={dict.common.retry} onRetry={() => void insights.refetch()} />
      ) : (
        <>
          <p className={mutedText}>{fill(t.period, { days: insights.data.periodDays })}</p>
          <dl className="grid grid-cols-2 gap-md sm:grid-cols-5">
            {(
              [
                [t.acceptance, percent(insights.data.acceptanceRate)],
                [t.completion, percent(insights.data.completionRate)],
                [t.rating, insights.data.ratingCount === 0 ? t.noRatings : insights.data.avgRating.toFixed(1)],
                [t.fiveStar, insights.data.ratingCount === 0 ? t.noRatings : percent(insights.data.fiveStarShare)],
                [t.response, fill(t.seconds, { count: insights.data.avgResponseTimeSeconds })],
              ] as const
            ).map(([label, value]) => (
              <div key={label} className="flex flex-col">
                <dt className={mutedText}>{label}</dt>
                <dd className="text-title-large text-ink-primary dark:text-ink-dark-primary">{value}</dd>
              </div>
            ))}
          </dl>
        </>
      )}
    </section>
  );
}

function Goal({ dict }: { dict: Dictionary }) {
  const t = dict.provider.tools;
  const queryClient = useQueryClient();
  const goal = useQuery({ queryKey: ['provider', 'goal'], queryFn: async () => (await providerToolsRepository.getEarningsGoal()) ?? null });
  const summary = useQuery({ queryKey: ['wallet', 'summary'], queryFn: () => walletRepository.getSummary() });
  const currency = goal.data?.target.currency ?? summary.data?.available.currency ?? 'NGN';
  const [amount, setAmount] = useState<number | null>(null);
  const [period, setPeriod] = useState<GoalPeriod>('weekly');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  const key = useRef<{ forInput: string; key: string }>(undefined);

  useEffect(() => {
    if (goal.data) {
      setAmount(goal.data.target.amountMinor);
      setPeriod(goal.data.period);
    }
  }, [goal.data]);

  async function save() {
    if (amount === null || amount <= 0) return;
    setBusy(true);
    setNotice(undefined);
    const forInput = JSON.stringify([amount, currency, period]);
    if (key.current?.forInput !== forInput) key.current = { forInput, key: newIdempotencyKey() };
    try {
      await providerToolsRepository.setEarningsGoal({ amountMinor: amount, currency }, period, key.current.key);
      key.current = undefined;
      setNotice({ text: t.goalSaved, tone: 'success' });
      await queryClient.invalidateQueries({ queryKey: ['provider', 'goal'] });
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  const data = goal.data;
  const progress = data && data.target.amountMinor > 0 ? Math.min(1, data.progress.amountMinor / data.target.amountMinor) : 0;
  return (
    <section className={`${card} flex flex-col gap-md`} data-testid="tools-goal">
      <h2 className={sectionTitle}>{t.goal}</h2>
      {data ? (
        <div className="flex flex-col gap-xs">
          <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">
            {fill(t.goalProgress, { progress: formatMoney(data.progress), target: formatMoney(data.target) })}
          </p>
          <div className="h-2 w-full overflow-hidden rounded-pill bg-surface-muted dark:bg-surface-dark-muted" aria-hidden>
            <div className="h-full bg-brand-primary dark:bg-brand-secondary" style={{ width: `${Math.round(progress * 100)}%` }} />
          </div>
        </div>
      ) : (
        <p className={mutedText}>{t.goalEmpty}</p>
      )}
      <div className="grid gap-md sm:grid-cols-2">
        <MoneyField label={t.goalAmount} currency={currency} valueMinor={amount} onChange={setAmount} />
        <fieldset className="flex flex-col gap-xs">
          <legend className={labelClass}>{t.goal}</legend>
          <div className="flex gap-md">
            {(['weekly', 'monthly'] as const).map((p) => (
              <label key={p} className="flex items-center gap-xs text-body-medium">
                <input type="radio" name="goal-period" checked={period === p} onChange={() => setPeriod(p)} />
                {t[p]}
              </label>
            ))}
          </div>
        </fieldset>
      </div>
      <div>
        <button type="button" disabled={busy || amount === null || amount <= 0} onClick={() => void save()} className={btnPrimary}>
          {t.goalSave}
        </button>
      </div>
      <Notice text={notice?.text} tone={notice?.tone} />
    </section>
  );
}

function Heatmap({ dict }: { dict: Dictionary }) {
  const t = dict.provider.tools;
  const zones = useQuery({ queryKey: ['provider', 'heatmap'], queryFn: () => providerToolsRepository.getDemandHeatmap() });
  return (
    <section className={`${card} flex flex-col gap-md`} data-testid="tools-heatmap">
      <h2 className={sectionTitle}>{t.heatmap}</h2>
      {zones.isPending ? (
        <StateBlock variant="loading" />
      ) : zones.isLoadingError ? (
        <StateBlock variant="error" errorMessage={errorText(dict, zones.error)} retryLabel={dict.common.retry} onRetry={() => void zones.refetch()} />
      ) : zones.data.length === 0 ? (
        <p className={mutedText}>{t.heatmapEmpty}</p>
      ) : (
        <ul className="flex flex-col gap-sm">
          {zones.data.map((zone) => (
            <li key={zone.id} className="flex flex-col gap-xs">
              <div className="flex flex-wrap justify-between gap-sm text-body-medium">
                <span className="text-ink-primary dark:text-ink-dark-primary">{zone.label}</span>
                <span className={mutedText}>{fill(t.heatmapRequests, { count: zone.openRequests })}</span>
              </div>
              <div className="h-2 w-full overflow-hidden rounded-pill bg-surface-muted dark:bg-surface-dark-muted" aria-hidden>
                <div className="h-full bg-brand-primary dark:bg-brand-secondary" style={{ width: `${Math.round(zone.intensity * 100)}%` }} />
              </div>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
