// The rows behind the Payments page: the newest of each kind, or one of them by its id. Pure
// and import-free at runtime (type imports only), so `node --test` can load it.

import type { PaymentAdminKind } from '../../mocks/types';
import type { Row, SelectListOptions } from './gateway';

/** The one gateway method this needs. */
export interface ListReader {
  selectList(table: string, columns: string, options?: SelectListOptions): Promise<Row[]>;
}

export interface PaymentRow {
  kind: PaymentAdminKind;
  row: Row;
  /** Whose money it is. */
  profile?: Row;
  /** The signatures on a withdrawal, first to last. */
  approvals: Row[];
}

interface Source {
  kind: PaymentAdminKind;
  table: string;
  person: string;
  columns: string;
}

const SOURCES: Source[] = [
  {
    kind: 'hold',
    table: 'payments',
    person: 'payer_id',
    columns:
      'id, request_id, payer_id, kind, amount_minor, job_amount_minor, discount_minor, service_charge_bps, service_charge_minor, float_minor, float_surcharge_minor, fee_minor, currency, status, created_at',
  },
  {
    kind: 'payout',
    table: 'payouts',
    person: 'beneficiary_id',
    columns: 'id, beneficiary_id, amount_minor, fee_minor, currency, status, created_at',
  },
  {
    kind: 'withdrawal',
    table: 'withdrawals',
    person: 'user_id',
    columns:
      'id, user_id, amount_minor, currency, status, approvals_required, created_at, decided_at',
  },
];

/** Everything the page can list. */
export const PAYMENT_KINDS = SOURCES.map((s) => s.kind);

const NEWEST = 200;

/**
 * With an id, the one row it names, however old it is and whichever table it is in. Without
 * one, the newest rows of the kind asked for, or of every kind.
 */
export async function readPaymentRows(
  db: ListReader,
  { id, kind }: { id?: string; kind?: PaymentAdminKind },
): Promise<PaymentRow[]> {
  const sources = kind === undefined ? SOURCES : SOURCES.filter((s) => s.kind === kind);
  const found = (
    await Promise.all(
      sources.map(async (source) => {
        const rows = await db.selectList(
          source.table,
          source.columns,
          id === undefined
            ? { orderBy: 'created_at', ascending: false, limit: NEWEST }
            : { column: 'id', value: id },
        );
        return rows.map((row) => ({ kind: source.kind, row, person: String(row[source.person]) }));
      }),
    )
  ).flat();

  const [profiles, approvals] = await Promise.all([
    db.selectList('profiles', 'user_id, display_name, country_code', {
      inColumn: 'user_id',
      inValues: [...new Set(found.map((f) => f.person))],
    }),
    db.selectList(
      'approvals',
      'subject_id, approved_by, status, level, created_at, decided_at',
      {
        column: 'subject_kind',
        value: 'withdrawal',
        inColumn: 'subject_id',
        inValues: found.filter((f) => f.kind === 'withdrawal').map((f) => String(f.row['id'])),
        orderBy: 'level',
      },
    ),
  ]);
  const profileOf = new Map(profiles.map((p) => [String(p['user_id']), p]));

  return found.map(({ person, ...entry }) => ({
    ...entry,
    profile: profileOf.get(person),
    approvals: approvals.filter((a) => String(a['subject_id']) === String(entry.row['id'])),
  }));
}
