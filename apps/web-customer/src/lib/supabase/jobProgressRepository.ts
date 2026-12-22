// JobProgressRepository over Supabase (customer scope): completion
// confirmation goes through `confirm_completion` (the server owns the state
// machine), and handover PINs come from `reveal_job_pin` on demand — never
// stored on the entity. The provider-side verbs (set_job_status, verify_pin,
// submit_proof) stay out of the customer app, as on the mock. Mirrors
// packages/suskii_data/lib/src/supabase/supabase_job_progress_repository.dart.

import type { HandoverPinKind } from '@/mocks/types';

import type { SupabaseGateway } from './gateway';

export class SupabaseJobProgressRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  /** Customer confirms completion (customer-only, from
   * COMPLETED_BY_PROVIDER — the server enforces both). It answers nothing:
   * the page watches the errand, and a confirmation that was taken is not
   * reported as failed because the errand could not be read again. */
  async confirmCompletion(jobId: string, idempotencyKey: string): Promise<void> {
    await this.gateway.rpc('confirm_completion', {
      p_idempotency_key: idempotencyKey,
      p_request_id: jobId,
    });
  }

  /** Reveal-on-demand handover PIN. The server rotates on every reveal —
   * show it once, never cache it. */
  async revealHandoverPin(jobId: string, kind: HandoverPinKind): Promise<string> {
    const pin = await this.gateway.rpc('reveal_job_pin', {
      p_request_id: jobId,
      p_kind: kind,
    });
    return pin as string;
  }
}
