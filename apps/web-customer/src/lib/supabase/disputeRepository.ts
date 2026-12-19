// DisputeRepository over Supabase. Reads go through `my_disputes` and
// `get_my_dispute`, which answer either side of the job in that side's own
// terms: which amounts it may see, its own evidence and only a count of the
// other side's. `open_dispute` freezes the payout and starts the SLA
// server-side. Mirrors
// packages/suskii_data/lib/src/supabase/supabase_dispute_repository.dart.

import { AppError, ErrorCodes, isAppError } from '@/mocks/errors';
import type { Dispute } from '@/mocks/types';
import type { Unsubscribe } from '@/mocks/repos/base';

import { StorageRefusedError } from './errors';
import { SupabaseGateway, type Row } from './gateway';
import { disputeEvidenceKey, disputeEvidencePath, disputeFromPartyJson } from './mappers';

/** Private: each side uploads into its own folder and reads only that. */
export const DISPUTE_EVIDENCE_BUCKET = 'dispute-evidence';

/** What `submit_dispute_evidence` answers about a photo that a person can act on. */
const EVIDENCE_REFUSALS: ReadonlySet<string> = new Set<string>([
  ErrorCodes.evidenceWindowClosed,
  ErrorCodes.evidenceLimitReached,
  ErrorCodes.evidenceNotUploaded,
]);

export class SupabaseDisputeRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getMyDisputes(): Promise<Dispute[]> {
    const result = await this.gateway.rpc('my_disputes', { p_limit: 50 });
    return (Array.isArray(result) ? result : [])
      .filter((row): row is Row => row !== null && typeof row === 'object')
      .map(disputeFromPartyJson);
  }

  async getDispute(disputeId: string): Promise<Dispute> {
    const result = await this.gateway.rpc('get_my_dispute', { p_dispute_id: disputeId });
    if (result === null || typeof result !== 'object' || Array.isArray(result)) {
      throw new AppError(ErrorCodes.disputeNotFound);
    }
    return disputeFromPartyJson(result as Row);
  }

  /** Emits the job's latest dispute (or undefined) immediately, then on
   * every change. The table stream is only the tick: every participant may
   * read `disputes`, and the view itself comes from `get_my_dispute`. */
  watchDispute(jobId: string, onChange: (dispute: Dispute | undefined) => void): Unsubscribe {
    let active = true;
    const emit = async (rows: Row[]): Promise<void> => {
      const latest = rows
        .slice()
        .sort((a, b) => String(a['created_at']).localeCompare(String(b['created_at'])))
        .at(-1);
      if (latest === undefined) {
        if (active) onChange(undefined);
        return;
      }
      try {
        const dispute = await this.getDispute(SupabaseGateway.asId(latest['id']));
        if (active) onChange(dispute);
      } catch {
        // The next tick asks again; a failed read leaves what is shown.
      }
    };
    const unsubscribe = this.gateway.watchRows(
      'disputes',
      // updated_at moves when an officer asks this side a question, which changes nothing else.
      'id, created_at, status, updated_at',
      (rows) => void emit(rows),
      {
        column: 'request_id',
        value: jobId,
        filterColumn: 'request_id',
        filterValue: jobId,
        topics: [`job:${jobId}`],
      },
    );
    return () => {
      active = false;
      unsubscribe();
    };
  }

  async openDispute(options: {
    jobId: string;
    reasonKey: string;
    idempotencyKey: string;
    details?: string;
    evidencePaths?: string[];
  }): Promise<Dispute> {
    const id = await this.gateway.rpc('open_dispute', {
      p_idempotency_key: options.idempotencyKey,
      p_request_id: options.jobId,
      p_reason_code: options.reasonKey,
      p_description: options.details,
    });
    const disputeId = SupabaseGateway.asId(id);
    // Evidence uploads are separate rows (submit_dispute_evidence) — attach
    // any paths the caller already has.
    for (const path of options.evidencePaths ?? []) {
      await this.gateway.rpc('submit_dispute_evidence', {
        p_idempotency_key: `${options.idempotencyKey}:evidence:${path}`,
        p_dispute_id: disputeId,
        p_kind: 'photo',
        p_storage_path: path,
      });
    }
    return this.getDispute(disputeId);
  }

  /** Uploads one photo (already re-encoded, so stripped) into this person's
   * own folder and files it. `clientUuid` names both the object and the
   * filing: a retry with the same uuid uploads once and files once. */
  async submitEvidencePhoto(options: {
    disputeId: string;
    clientUuid: string;
    file: Blob;
    contentType: string;
  }): Promise<void> {
    const userId = await this.gateway.currentAuthUserId();
    if (!userId) throw new AppError(ErrorCodes.unauthenticated);
    const path = disputeEvidencePath(
      options.disputeId,
      userId,
      options.clientUuid,
      options.contentType,
    );
    const file = async () => {
      await this.gateway.rpc('submit_dispute_evidence', {
        p_idempotency_key: disputeEvidenceKey(options.disputeId, options.clientUuid),
        p_dispute_id: options.disputeId,
        p_kind: 'photo',
        p_storage_path: path,
      });
    };
    try {
      await this.gateway.uploadBinary(DISPUTE_EVIDENCE_BUCKET, path, options.file, options.contentType, {
        existingIsUploaded: true,
      });
    } catch (error) {
      if (!(error instanceof StorageRefusedError)) throw error;
      // The bucket refuses once this side's window has closed, its photos are all filed or this
      // person has stored too many files, and it refuses before it looks for a duplicate: a retry of
      // a photo filed on the last free slot, whose answer was lost, ends here too. The function
      // knows which it is, so it is asked once, under the same key and name.
      try {
        await file();
      } catch (fileError) {
        if (isAppError(fileError) && EVIDENCE_REFUSALS.has(fileError.code)) throw fileError;
        throw new AppError(ErrorCodes.unknown);
      }
      return;
    }
    await file();
  }

  async submitEvidenceNote(options: {
    disputeId: string;
    note: string;
    idempotencyKey: string;
  }): Promise<void> {
    await this.gateway.rpc('submit_dispute_evidence', {
      p_idempotency_key: options.idempotencyKey,
      p_dispute_id: options.disputeId,
      p_kind: 'note',
      p_note: options.note,
    });
  }

  async withdrawDispute(options: { disputeId: string; idempotencyKey: string }): Promise<void> {
    await this.gateway.rpc('withdraw_dispute', {
      p_idempotency_key: options.idempotencyKey,
      p_dispute_id: options.disputeId,
    });
  }
}
