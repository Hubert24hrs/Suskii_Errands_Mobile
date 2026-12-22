// SafetyRepository over Supabase: `raise_sos` creates the incident
// server-side and tells the safety console; nothing messages a partner or
// the trusted contacts yet. The client renders the alert state from the
// RLS-scoped `sos_incidents` table. Mirrors
// packages/suskii_data/lib/src/supabase/supabase_safety_repository.dart.

import { AppError, ErrorCodes } from '@/mocks/errors';
import { newIdempotencyKey } from '@/lib/idempotency';
import type {
  ErrandReportReason,
  GeoPoint,
  JobStatus,
  SharedTrip,
  SosAlert,
  TripShare,
  UserReport,
} from '@/mocks/types';
import type { Unsubscribe } from '@/mocks/repos/base';

import { SupabaseGateway, type Row } from './gateway';
import { sosAlertFromRow } from './mappers';

const sosColumns =
  'id, request_id, raised_by, point, status, trusted_contacts_notified, ' +
  'created_at, resolved_at';

function pointFrom(lat: unknown, lng: unknown): GeoPoint | undefined {
  return typeof lat === 'number' && typeof lng === 'number'
    ? { latitude: lat, longitude: lng }
    : undefined;
}

export function sharedTripFromRow(row: Row): SharedTrip {
  const provider = pointFrom(row['provider_lat'], row['provider_lng']);
  return {
    status: String(row['status']) as JobStatus,
    provider,
    providerAt:
      provider && typeof row['updated_at'] === 'string'
        ? SupabaseGateway.asTimestamp(row['updated_at'])
        : undefined,
    destination: pointFrom(row['destination_lat'], row['destination_lng']),
    expiresAt: SupabaseGateway.asTimestamp(row['expires_at']),
  };
}

export class SupabaseSafetyRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  /** SOS is naturally idempotent: a second trigger while one is active
   * returns the same incident (server-side). */
  async triggerSos(options: {
    jobId: string;
    idempotencyKey: string;
    location?: GeoPoint;
  }): Promise<SosAlert> {
    const id = await this.gateway.rpc('raise_sos', {
      p_idempotency_key: options.idempotencyKey,
      p_request_id: options.jobId,
      p_lat: options.location?.latitude,
      p_lng: options.location?.longitude,
    });
    const row = await this.gateway.selectSingle(
      'sos_incidents',
      sosColumns,
      'id',
      SupabaseGateway.asId(id),
    );
    if (row === null) throw new AppError(ErrorCodes.unknown);
    return sosAlertFromRow(row);
  }

  /** Emits the person's own latest alert for the job when it is active (else undefined)
   * immediately, then on every change. The server sends `sos.raised` and `sos.updated` to the
   * raiser's own `user:` topic and nothing about an SOS on `job:` (20261220170000); RLS returns
   * nobody else's alert except to staff, so the rows are filtered by `raised_by` too. */
  watchActiveSos(
    jobId: string,
    onChange: (alert: SosAlert | undefined) => void,
  ): Unsubscribe {
    let active = true;
    let unsubscribe: Unsubscribe = () => {};
    void this.gateway.currentAuthUserId().then((me) => {
      if (!active) return;
      if (!me) {
        onChange(undefined);
        return;
      }
      unsubscribe = this.gateway.watchRows(
        'sos_incidents',
        sosColumns,
        (rows) => {
          const latestRow = rows
            .filter((row) => row['raised_by'] === me)
            .sort((a, b) =>
              String(a['created_at']).localeCompare(String(b['created_at'])),
            )
            .at(-1);
          if (latestRow === undefined) {
            onChange(undefined);
            return;
          }
          const alert = sosAlertFromRow(latestRow);
          onChange(alert.status === 'active' ? alert : undefined);
        },
        {
          column: 'request_id',
          value: jobId,
          filterColumn: 'request_id',
          filterValue: jobId,
          topics: [`user:${me}`],
        },
      );
    });
    return () => {
      active = false;
      unsubscribe();
    };
  }

  async createTripShareLink(jobId: string, idempotencyKey: string): Promise<TripShare> {
    // `{share_id, token, url, expires_at}` (CR-20260923-01, contracts 2.0.0).
    const ask = async (key: string) =>
      (await this.gateway.rpc('create_trip_share', {
        p_idempotency_key: key,
        p_request_id: jobId,
      })) as Row | null;
    let share = await ask(idempotencyKey);
    // A link is told once. When its answer was lost, nobody has it, so this makes another.
    if (share?.['share_id'] && !share['token']) share = await ask(newIdempotencyKey());
    // No url while the server has no address for the page: nothing to hand somebody.
    const url = share?.['url'];
    if (typeof url !== 'string' || url === '') {
      throw new AppError(ErrorCodes.featureUnavailable);
    }
    return {
      id: SupabaseGateway.asId(share?.['share_id']),
      url,
      expiresAt: SupabaseGateway.asTimestamp(share?.['expires_at']),
    };
  }

  /** The link stops working at once, for everybody who has it. */
  async stopTripShare(shareId: string): Promise<void> {
    await this.gateway.rpc('revoke_trip_share', { p_share_id: shareId });
  }

  /**
   * What a trip link shows, asked without an account. Null for every link that shows nothing: not
   * started, ended, expired, stopped or never made. The server does not say which, so that a guess
   * learns nothing.
   */
  async getSharedTrip(token: string): Promise<SharedTrip | null> {
    const rows = await this.gateway.rpc('get_shared_trip', { p_token: token });
    const row = Array.isArray(rows) ? (rows[0] as Row | undefined) : undefined;
    return row ? sharedTripFromRow(row) : null;
  }

  /** Tells staff about somebody, naming the errand it happened on. That person is never told. */
  async reportUser(report: UserReport & { idempotencyKey: string }): Promise<void> {
    await this.gateway.rpc('report_user', {
      p_idempotency_key: report.idempotencyKey,
      p_reason_code: report.reason,
      p_subject_user_id: report.userId,
      p_request_id: report.requestId,
      p_details: report.details,
    });
  }

  /** No message and no offer passes between the two any more, in either direction, and they are not
   * matched again. Asking twice changes nothing, so it takes no key. */
  async blockUser(userId: string, reason?: ErrandReportReason): Promise<void> {
    await this.gateway.rpc('block_user', { p_user_id: userId, p_reason_code: reason });
  }

  async unblockUser(userId: string): Promise<void> {
    await this.gateway.rpc('unblock_user', { p_user_id: userId });
  }

  /** Whether the signed-in person has blocked `userId`. That somebody has blocked them is not
   * something the server tells. */
  async hasBlocked(userId: string): Promise<boolean> {
    const me = await this.gateway.currentAuthUserId();
    if (!me) return false;
    // Named by the blocker as well: staff may read other people's blocks.
    const rows = await this.gateway.selectList('blocks', 'blocked_id', {
      column: 'blocker_id',
      value: me,
      inColumn: 'blocked_id',
      inValues: [userId],
      limit: 1,
    });
    return rows.length > 0;
  }
}
