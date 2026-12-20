// SafetyRepository over Supabase: `raise_sos` creates the incident
// server-side and tells the safety console; nothing messages a partner or
// the trusted contacts yet. The client renders the alert state from the
// RLS-scoped `sos_incidents` table. Mirrors
// packages/suskii_data/lib/src/supabase/supabase_safety_repository.dart.

import { AppError, ErrorCodes } from '@/mocks/errors';
import type { GeoPoint, SosAlert, TripShare } from '@/mocks/types';
import type { Unsubscribe } from '@/mocks/repos/base';

import { SupabaseGateway, type Row } from './gateway';
import { sosAlertFromRow } from './mappers';

const sosColumns =
  'id, request_id, raised_by, point, status, trusted_contacts_notified, ' +
  'created_at, resolved_at';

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
    // `url` is null when the server has no share base configured, and on a
    // replay, which never returns the token again: either way there is no
    // link to hand somebody, so say so rather than share a broken one.
    const share = (await this.gateway.rpc('create_trip_share', {
      p_idempotency_key: idempotencyKey,
      p_request_id: jobId,
    })) as Row | null;
    const url = share?.['url'];
    if (typeof url !== 'string' || url === '') {
      throw new AppError(ErrorCodes.featureUnavailable);
    }
    return { url, expiresAt: SupabaseGateway.asTimestamp(share?.['expires_at']) };
  }

}
