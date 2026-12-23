// The country each payment problem belongs to, as far as the signed-in person covers it. The list
// itself is not limited by country, and the two functions behind its buttons are: the payment's
// errand decides who closes a problem, the person paid decides who releases a payout. Row security
// asks `payments` and `payouts` the same questions, so a row that comes back is theirs to act on.
//
// Pure and import-free at runtime (type imports only), so `node --test` can load it.

import type { ProblemPlace } from '../paymentProblems';
import type { ListReader } from './paymentRows';

export interface ProblemSource {
  id: string;
  /** The payout its button releases. It goes before the payment, as on the server. */
  payoutId?: string;
  paymentId?: string;
}

/** Whose money each row is. */
const PERSON = { payouts: 'beneficiary_id', payments: 'payer_id' } as const;

export async function readProblemPlaces(
  db: ListReader,
  problems: readonly ProblemSource[],
): Promise<Map<string, ProblemPlace>> {
  const people = async (table: keyof typeof PERSON, ids: (string | undefined)[]) => {
    const rows = await db.selectList(table, `id, ${PERSON[table]}`, {
      inColumn: 'id',
      inValues: [...new Set(ids.filter((id) => id !== undefined))],
    });
    return new Map(rows.map((row) => [String(row['id']), String(row[PERSON[table]])]));
  };
  const [payouts, payments] = await Promise.all([
    people('payouts', problems.map((p) => p.payoutId)),
    people('payments', problems.map((p) => (p.payoutId === undefined ? p.paymentId : undefined))),
  ]);

  const profiles = await db.selectList('profiles', 'user_id, country_code', {
    inColumn: 'user_id',
    inValues: [...new Set([...payouts.values(), ...payments.values()])],
  });
  const countries = new Map(
    profiles.map((p) => [String(p['user_id']), String(p['country_code']).trim()]),
  );

  const placeOf = ({ payoutId, paymentId }: ProblemSource): ProblemPlace => {
    if (payoutId === undefined && paymentId === undefined) return { kind: 'nowhere' };
    const person =
      payoutId === undefined ? payments.get(String(paymentId)) : payouts.get(payoutId);
    return person === undefined
      ? { kind: 'elsewhere' }
      : { kind: 'yours', country: countries.get(person) };
  };
  return new Map(problems.map((p) => [p.id, placeOf(p)]));
}
