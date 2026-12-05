// Finance on the real backend: admin_finance_summary for the per-country, per-currency
// totals, payment_exceptions (RLS: super admin and finance) for captures the webhook
// could not apply, and resolve_payment_exception to close one with a note. All three
// need an aal2 session and are scoped to the admin's countries by the server.

import { AppError } from '@/mocks/errors';
import {
  RESOLUTION_MAX,
  RESOLUTION_MIN,
  validateFinanceWindow,
  type FinanceFilter,
  type FinanceSummaryRow,
  type PaymentException,
} from '@/mocks/repos/finance';

import { SupabaseAdminRepo } from './base';
import { mapFinanceSummaryRow, mapPaymentException, sortPaymentExceptions } from './financeMappers';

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
    const names = await this.names(rows.map((r) => r['resolved_by']));
    return sortPaymentExceptions(
      rows.map((row) => {
        const view = mapPaymentException(row);
        return view.resolvedBy
          ? { ...view, resolvedBy: SupabaseAdminRepo.nameOf(names, view.resolvedBy) }
          : view;
      }),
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
}
