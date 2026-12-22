// Provider tools over Supabase, as the mobile app reads them
// (packages/suskii_data/lib/src/supabase/supabase_provider_tools_repository.dart):
// the earnings goal (`my_earnings_goal` /
// `set_earnings_goal`, progress computed server-side), insights
// (`my_provider_insights`) and the demand heatmap (`provider_demand_heatmap`:
// coarse cells, never pickups, none below the k-anonymity floor).

import { AppError, ErrorCodes } from '@/mocks/errors';
import type {
  DemandZone,
  EarningsGoal,
  GoalPeriod,
  Money,
  ProviderInsights,
} from '@/mocks/types';

import { SupabaseGateway, type Row } from './gateway';

export function earningsGoalFromRow(row: Row): EarningsGoal {
  const currency = row['currency'] as string;
  return {
    target: { amountMinor: SupabaseGateway.asMinorUnits(row['target_minor']), currency },
    period: row['period'] === 'monthly' ? 'monthly' : 'weekly',
    progress: { amountMinor: SupabaseGateway.asMinorUnits(row['progress_minor']), currency },
  };
}

export function demandZoneFromRow(row: Row): DemandZone {
  const lat = Number(row['center_lat']);
  const lng = Number(row['center_lng']);
  const label = (row['label'] as string | null) ?? '';
  return {
    id: row['cell_id'] as string,
    // A cell outside any zone or city is labelled by its centre (about a kilometre).
    label: label === '' ? `${lat.toFixed(2)}, ${lng.toFixed(2)}` : label,
    center: { latitude: lat, longitude: lng },
    intensity: SupabaseGateway.asDecimal(row['intensity']),
    openRequests: Number(row['open_requests']),
  };
}

export function providerInsightsFromRow(row: Row): ProviderInsights {
  return {
    acceptanceRate: SupabaseGateway.asDecimal(row['acceptance_rate']),
    completionRate: SupabaseGateway.asDecimal(row['completion_rate']),
    avgRating: SupabaseGateway.asDecimal(row['avg_rating']),
    ratingCount: Number(row['rating_count'] ?? 0),
    fiveStarShare: SupabaseGateway.asDecimal(row['five_star_share']),
    avgResponseTimeSeconds: Number(row['avg_response_time_seconds'] ?? 0),
    periodDays: Number(row['period_days'] ?? 30),
  };
}

export class SupabaseProviderToolsRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getEarningsGoal(): Promise<EarningsGoal | undefined> {
    const rows = (await this.gateway.rpc('my_earnings_goal')) as Row[];
    return rows.length === 0 ? undefined : earningsGoalFromRow(rows[0]);
  }

  async setEarningsGoal(target: Money, period: GoalPeriod, idempotencyKey: string): Promise<EarningsGoal> {
    await this.gateway.rpc('set_earnings_goal', {
      p_idempotency_key: idempotencyKey,
      p_target_minor: target.amountMinor,
      p_period: period,
    });
    const goal = await this.getEarningsGoal();
    if (!goal) throw new AppError(ErrorCodes.unknown);
    return goal;
  }

  async getDemandHeatmap(): Promise<DemandZone[]> {
    const rows = (await this.gateway.rpc('provider_demand_heatmap')) as Row[];
    return rows.map(demandZoneFromRow);
  }

  async getInsights(): Promise<ProviderInsights> {
    const rows = (await this.gateway.rpc('my_provider_insights')) as Row[];
    if (rows.length === 0) throw new AppError(ErrorCodes.unknown);
    return providerInsightsFromRow(rows[0]);
  }
}
