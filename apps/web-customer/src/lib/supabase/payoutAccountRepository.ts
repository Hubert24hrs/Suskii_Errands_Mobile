// PayoutAccountRepository over Supabase: the owner's rows of
// `payout_accounts` (masked, never the number), `add_payout_account` /
// `archive_payout_account` / `set_default_payout_account`, and the country's
// banks and operators from the `payments-client` Edge Function. Mirrors
// packages/suskii_data/lib/src/supabase/supabase_payout_account_repository.dart.

import { liveFirstPayoutAccounts } from '@/lib/payoutAccounts';
import type { NewPayoutAccount, PayoutAccount, PayoutInstitution } from '@/mocks/types';

import { SupabaseGateway } from './gateway';
import { payoutAccountFromRow, payoutInstitutionsFromJson, payoutRailToWire } from './mappers';

/** The columns the owner may select, on one line so the contract check reads
 * all of them. The ciphertext and blind index are granted to nobody. */
const payoutAccountColumns = 'id, country_code, rail, institution_code, institution_name, holder_name, account_masked, is_default, verified_at, name_check, archived_at, created_at';

export class SupabasePayoutAccountRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getMyAccounts(): Promise<PayoutAccount[]> {
    // RLS limits the rows to the caller's own (a handful at most: five live,
    // three new a day); archived ones are history and not listed.
    const rows = await this.gateway.selectList('payout_accounts', payoutAccountColumns);
    return liveFirstPayoutAccounts(rows.map(payoutAccountFromRow));
  }

  async getInstitutions(countryCode: string): Promise<PayoutInstitution[]> {
    const body = await this.gateway.invokeFunction('payments-client', {
      action: 'institutions',
      country_code: countryCode.toUpperCase(),
    });
    return payoutInstitutionsFromJson(body);
  }

  async addAccount(input: NewPayoutAccount, idempotencyKey: string): Promise<string> {
    const id = await this.gateway.rpc('add_payout_account', {
      p_idempotency_key: idempotencyKey,
      p_rail: payoutRailToWire(input.rail),
      p_institution_code: input.institutionCode,
      p_institution_name: input.institutionName,
      // As typed: the server normalizes and validates it, and seals it
      // before anything is stored.
      p_account_number: input.accountNumber,
      p_holder_name: input.holderName.trim(),
      p_make_default: input.makeDefault ?? true,
    });
    return SupabaseGateway.asId(id);
  }

  async archiveAccount(accountId: string): Promise<void> {
    await this.gateway.rpc('archive_payout_account', { p_payout_account_id: accountId });
  }

  async setDefaultAccount(accountId: string): Promise<void> {
    await this.gateway.rpc('set_default_payout_account', { p_payout_account_id: accountId });
  }
}
