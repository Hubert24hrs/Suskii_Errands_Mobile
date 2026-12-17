// The item float's receipt and its top-up (OD-04, money-flows 3b and 3d): the
// provider files what the goods cost (submit_float_receipt) or asks for the
// difference (request_float_top_up); the customer approves the receipt
// (approve_float_receipt) and answers a top-up (respond_float_top_up). The
// figures arrive on the job row (jobs.item_float_*, the float_top_ups embed),
// so each call returns the job reloaded. Mirrors the app's ItemFloatRepository
// (packages/suskii_data/lib/src/supabase/supabase_item_float_repository.dart).

import { AppError, ErrorCodes } from '@/mocks/errors';
import type { JobRequest, Money } from '@/mocks/types';

import type { SupabaseGateway } from './gateway';
import { loadJobRequestRow } from './requestRepository';

export class SupabaseItemFloatRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  /** The RPCs return a scalar; the screens need the whole job back. */
  private async reload(jobId: string): Promise<JobRequest> {
    const updated = await loadJobRequestRow(this.gateway, jobId);
    if (updated === null) throw new AppError(ErrorCodes.unknown);
    return updated;
  }

  /**
   * The provider files what they spent of the item float, at most the float
   * itself, with the receipt already uploaded under the job's folder in
   * `receipts`. Nothing bought needs no photo (`storagePath` undefined, sent
   * as null). Filing again replaces it until the customer approves.
   */
  async submitReceipt(options: {
    jobId: string;
    spent: Money;
    storagePath?: string;
    idempotencyKey: string;
  }): Promise<JobRequest> {
    // p_storage_path has no default, so a receipt of nothing sends its null.
    await this.gateway.rpc(
      'submit_float_receipt',
      {
        p_idempotency_key: options.idempotencyKey,
        p_request_id: options.jobId,
        p_spent_minor: options.spent.amountMinor,
        p_storage_path: options.storagePath,
      },
      { sendNull: ['p_storage_path'] },
    );
    return this.reload(options.jobId);
  }

  /**
   * The goods cost more than the float: the provider asks the customer for
   * the difference, once per job. Nothing is charged until the customer
   * approves it (respondToTopUp).
   */
  async requestTopUp(options: {
    jobId: string;
    spent: Money;
    storagePath: string;
    idempotencyKey: string;
  }): Promise<JobRequest> {
    await this.gateway.rpc('request_float_top_up', {
      p_idempotency_key: options.idempotencyKey,
      p_request_id: options.jobId,
      p_spent_minor: options.spent.amountMinor,
      p_receipt_path: options.storagePath,
    });
    return this.reload(options.jobId);
  }

  /** The customer approves the receipt: the provider is paid back what they
   * spent and the rest of the float is refunded (money-flows 3b). */
  async approveReceipt(jobId: string, idempotencyKey: string): Promise<JobRequest> {
    await this.gateway.rpc('approve_float_receipt', {
      p_idempotency_key: idempotencyKey,
      p_request_id: jobId,
    });
    return this.reload(jobId);
  }

  /** The customer answers a top-up. Approving creates its payment, which the
   * pay page checks out; declining settles it at the float. */
  async respondToTopUp(options: {
    jobId: string;
    topUpId: string;
    approve: boolean;
    idempotencyKey: string;
  }): Promise<JobRequest> {
    await this.gateway.rpc('respond_float_top_up', {
      p_idempotency_key: options.idempotencyKey,
      p_top_up_id: options.topUpId,
      p_approve: options.approve,
    });
    return this.reload(options.jobId);
  }
}
