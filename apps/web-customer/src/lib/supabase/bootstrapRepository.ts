// BootstrapRepository over Supabase: the cold-start payload from the
// `get_bootstrap` RPC (anon-callable, so a visitor's pages open)
// plus the unread-notification count, and live notifications from the
// `notifications` table (RLS scopes rows to the signed-in user). Mirrors
// packages/suskii_data/lib/src/supabase/supabase_bootstrap_repository.dart.

import { visitorCountry } from '@/lib/deviceCountry';
import { syncServerClock } from '@/lib/serverClock';
import { AppError, ErrorCodes } from '@/mocks/errors';
import type { AppBootstrap, AppNotification } from '@/mocks/types';
import type { Unsubscribe } from '@/mocks/repos/base';

import { bootstrapWithCountry } from './bootstrapCountry';
import { SupabaseGateway, type Row } from './gateway';
import {
  appNotificationFromRow,
  appUserFromProfileRow,
  countryPackFromBootstrap,
  serviceAreasFromRows,
} from './mappers';

/** Explicit column list — a `*` naming an ungranted column fails the query. */
const notificationColumns =
  'id, kind, title_key, body_key, read_at, created_at, deep_link';

/** `feature_flags` / `remote_config.voice_languages` are jsonb key → bool. */
function boolRecord(value: unknown): Record<string, boolean> {
  const out: Record<string, boolean> = {};
  if (value !== null && typeof value === 'object' && !Array.isArray(value)) {
    for (const [key, v] of Object.entries(value as Row)) out[key] = v === true;
  }
  return out;
}

export class SupabaseBootstrapRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getBootstrap(): Promise<AppBootstrap> {
    const start = await bootstrapWithCountry(
      async (countryCode) =>
        (await this.gateway.rpc('get_bootstrap', { p_country_code: countryCode })) as Row,
      visitorCountry(),
    );
    if (start === null) throw new AppError(ErrorCodes.countryDisabled);
    const { payload, closedCountry } = start;
    const config = (payload['remote_config'] as Row | null) ?? {};
    const packMap = payload['country_pack'] as Row;
    const cities = await this.gateway.selectList('cities', 'code, name', {
      column: 'country_code',
      value: packMap['code'] as string,
    });
    const userMap = payload['user'] as Row | null;
    const serverTime = SupabaseGateway.asTimestamp(payload['server_time']);
    // Feed the simulated server clock — every TTL renders against it. The
    // mock bootstrap does the same and no screen syncs the clock itself.
    syncServerClock(serverTime);
    return {
      countryPack: countryPackFromBootstrap(
        packMap,
        cities.map((row) => row['name'] as string),
        serviceAreasFromRows(cities),
      ),
      openCountries: ((payload['countries'] as Row[] | null) ?? []).map((c) => c['code'] as string),
      closedCountry,
      featureFlags: boolRecord(payload['feature_flags']),
      voiceLanguages: boolRecord(config['voice_languages']),
      minSupportedAppVersion:
        (payload['min_supported_app_version'] as string | null) ?? '0.0.0',
      // A visitor has no notifications, and the server refuses them the question.
      unreadNotifications: (await this.gateway.currentAuthUserId())
        ? await this.gateway.countRows('notifications', { isNullColumn: 'read_at' })
        : 0,
      floatAutoApproveHours:
        typeof config['float_auto_approve_hours'] === 'number'
          ? config['float_auto_approve_hours']
          : undefined,
      floatTopUpMaxBps:
        typeof config['float_top_up_max_bps'] === 'number'
          ? config['float_top_up_max_bps']
          : undefined,
      serverTime,
      user: userMap == null ? undefined : appUserFromProfileRow(userMap),
      accountDeletionScheduledFor:
        userMap?.['deletion_scheduled_for'] == null
          ? undefined
          : SupabaseGateway.asTimestamp(userMap['deletion_scheduled_for']),
      // No server source yet for the active-job banner without an N+1 over
      // requests (HANDOFF M9.1 follow-up: candidate change request for an
      // active_job_banner field in get_bootstrap) — the banner stays absent.
    };
  }

  /** Emits each current notification immediately, then every change. */
  watchNotifications(
    onChange: (notification: AppNotification) => void,
  ): Unsubscribe {
    let active = true;
    let unsubscribe: Unsubscribe = () => {};
    void this.gateway.currentAuthUserId().then((me) => {
      if (!active || !me) return;
      unsubscribe = this.gateway.watchRows(
        'notifications',
        notificationColumns,
        (rows) => {
          for (const row of rows) onChange(appNotificationFromRow(row));
        },
        { topics: [`user:${me}`], everyMs: 30_000 },
      );
    });
    return () => {
      active = false;
      unsubscribe();
    };
  }
}
