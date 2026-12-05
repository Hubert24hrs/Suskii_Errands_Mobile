import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// PayoutAccountRepository over Supabase: the owner's rows of
/// `payout_accounts` (masked, never the number), `add_payout_account` /
/// `archive_payout_account` / `set_default_payout_account`, and the country's
/// banks and operators from the `payments-client` Edge Function.
class SupabasePayoutAccountRepository implements PayoutAccountRepository {
  SupabasePayoutAccountRepository(this._gateway);

  final SupabaseGateway _gateway;

  @override
  Future<List<PayoutAccount>> getMyAccounts() async {
    // RLS limits the rows to the caller's own (a handful at most: five live,
    // three new a day); archived ones are history and not listed.
    final rows = await _gateway.selectList(
      'payout_accounts',
      payoutAccountColumns,
    );
    return liveFirstPayoutAccounts(rows.map(payoutAccountFromRow));
  }

  @override
  Future<List<PayoutInstitution>> getInstitutions(String countryCode) async {
    final body = await _gateway.invokeFunction(
      'payments-client',
      <String, Object?>{
        'action': 'institutions',
        'country_code': countryCode.toUpperCase(),
      },
    );
    return payoutInstitutionsFromJson(body);
  }

  @override
  Future<String> addAccount(
    NewPayoutAccount input, {
    required String idempotencyKey,
  }) async {
    final id = await _gateway.rpc('add_payout_account', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_rail': payoutRailToWire(input.rail),
      'p_institution_code': input.institutionCode,
      'p_institution_name': input.institutionName,
      // As typed: the server normalizes and validates it, and seals it
      // before anything is stored.
      'p_account_number': input.accountNumber,
      'p_holder_name': input.holderName.trim(),
      'p_make_default': input.makeDefault,
    });
    return SupabaseGateway.asId(id);
  }

  @override
  Future<void> archiveAccount(String accountId) async {
    await _gateway.rpc('archive_payout_account', <String, Object?>{
      'p_payout_account_id': accountId,
    });
  }

  @override
  Future<void> setDefaultAccount(String accountId) async {
    await _gateway.rpc('set_default_payout_account', <String, Object?>{
      'p_payout_account_id': accountId,
    });
  }
}
