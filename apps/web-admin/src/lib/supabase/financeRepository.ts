// Finance on the real backend: admin_finance_summary for the per-country, per-currency
// totals, payment_exceptions (RLS: super admin and finance) for captures the webhook
// could not apply, resolve_payment_exception to close one with a note, and
// staff_release_payout for a payout on hold. All of them need an aal2 session and are
// scoped to the admin's countries by the server.

import { AppError } from '@/mocks/errors';
import {
  RESOLUTION_MAX,
  RESOLUTION_MIN,
  validateFinanceWindow,
  type FinanceFilter,
  type FinanceSummaryRow,
  type PaymentException,
} from '@/mocks/repos/finance';

import { problemPayoutId, type ProblemPlace } from '../paymentProblems';
import { SupabaseAdminRepo } from './base';
import { mapFinanceSummaryRow, mapPaymentException, sortPaymentExceptions } from './financeMappers';
import { readProblemPlaces } from './problemPlaces';

const EXCEPTION_COLUMNS =
  'id, payment_id, gateway, reference, kind, amount_minor, currency, detail, created_at, ' +
  'resolved_at, resolved_by, resolution';

export class SupabaseFinanceRepository extends SupabaseAdminRepo {
  async financeSummary(filter: FinanceFilter): Promise<FinanceSummaryRow[]> {
    validateFinanceWindow(filter);
    const rows = await this.gw.rpcRows('admin_finance_summary', {
      p_from: filter.from,
      p_to: filter.to,
      p_country: filter.country,
    });
    return rows.map(mapFinanceSummaryRow);
  }

  async listPaymentExceptions(): Promise<PaymentException[]> {
    const rows = await this.gw.selectList('payment_exceptions', EXCEPTION_COLUMNS, {
      orderBy: 'created_at',
      ascending: false,
      limit: 200,
    });
    const problems = rows.map(mapPaymentException);
    const open = problems.filter((p) => p.resolvedAt === undefined);
    const [names, places] = await Promise.all([
      this.names(rows.map((r) => r['resolved_by'])),
      // Without it every button stays, and the server says who may use it.
      readProblemPlaces(
        this.gw,
        open.map((p) => ({ id: p.id, payoutId: problemPayoutId(p.kind, p.detail), paymentId: p.paymentId })),
      ).catch(() => new Map<string, ProblemPlace>()),
    ]);
    return sortPaymentExceptions(
      problems.map((p) => ({
        ...p,
        place: places.get(p.id),
        resolvedBy: p.resolvedBy && SupabaseAdminRepo.nameOf(names, p.resolvedBy),
      })),
    );
  }

  async resolvePaymentException(exceptionId: string, resolution: string): Promise<boolean> {
    const note = resolution.trim();
    if (note.length < RESOLUTION_MIN || note.length > RESOLUTION_MAX) {
      throw new AppError('ERR_INVALID_ARGUMENT');
    }
    const result = await this.gw.rpc('resolve_payment_exception', {
      p_exception_id: exceptionId,
      p_resolution: note,
    });
    return result === true;
  }

  /**
   * Ends a payout that waits for staff, so that a new one is made for the same money (RB-04). The
   * server closes its problem with it.
   */
  async releasePayout(payoutId: string, note: string, idempotencyKey: string): Promise<void> {
    await this.requireRecentMfa('payments.approve');
    await this.gw.rpc('staff_release_payout', {
      p_idempotency_key: idempotencyKey,
      p_payout_id: payoutId,
      p_note: note,
    });
  }
}
