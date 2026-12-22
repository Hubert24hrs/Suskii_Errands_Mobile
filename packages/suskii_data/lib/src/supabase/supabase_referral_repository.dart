import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';
import 'supabase_wallet_repository.dart';

/// ReferralRepository over Supabase: the code, per-status commission totals
/// and the referral list come from the `my_referral_*` RPCs, a friend's code
/// goes to `claim_referral_code`; withdrawals go through `request_withdrawal`
/// with the referral-earnings source.
class SupabaseReferralRepository implements ReferralRepository {
  SupabaseReferralRepository(
    this._gateway, {
    this.siteOrigin = AppConfig.defaultPublicSiteOrigin,
  });

  final SupabaseGateway _gateway;

  /// The public website the invitation link points at (`AppConfig`).
  final String siteOrigin;

  @override
  Future<ReferralSummary> getSummary() async {
    final currency = await myCurrencyCode(_gateway);
    final code = await _gateway.rpc('my_referral_code');
    final summaryRows = List<Map<String, dynamic>>.from(
      await _gateway.rpc('my_referral_summary') as List<dynamic>,
    );
    final referrals = List<Map<String, dynamic>>.from(
      await _gateway.rpc('my_referrals') as List<dynamic>,
    );
    // Who invited this person. The server shows nobody a referral it holds
    // for a check, so this can miss one; entering a code then says that one
    // was already used.
    final me = _gateway.currentAuthUserId;
    final invitedBy = me == null
        ? const <Map<String, dynamic>>[]
        : await _gateway.selectList(
            'referrals',
            'id',
            column: 'referee_id',
            value: me,
            limit: 1,
          );
    final totals = referralTotalsFromRows(summaryRows, currency);
    final now = DateTime.now().toUtc();
    return ReferralSummary(
      code: code as String,
      shareLink: referralShareLink(code, origin: siteOrigin),
      invitedCount: referrals.length,
      activeReferrals: referrals.where((row) {
        final expiresAt = row['expires_at'] as String?;
        return expiresAt == null ||
            SupabaseGateway.asTimestamp(expiresAt).isAfter(now);
      }).length,
      earnedTotal: totals.earnedTotal,
      holding: totals.holding,
      available: totals.available,
      hasReferrer: invitedBy.isNotEmpty,
    );
  }

  @override
  Future<void> claimCode(String code, {required String idempotencyKey}) async {
    await _gateway.rpc('claim_referral_code', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_code': code,
    });
  }

  @override
  Future<WalletTransaction> requestWithdrawal(
    Money amount, {
    required String idempotencyKey,
  }) async {
    final accountId = await defaultPayoutAccountId(_gateway);
    await _gateway.rpc('request_withdrawal', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_source': 'referral_earnings',
      'p_amount_minor': amount.minorUnits,
      'p_payout_account_id': accountId,
    });
    final rows = await _gateway.selectList(
      'withdrawals',
      'id, amount_minor, currency, status, created_at',
      orderBy: 'created_at',
      ascending: false,
      limit: 1,
    );
    if (rows.isEmpty) throw const AppError(ErrorCodes.unknown);
    // A withdrawal is a payout whichever balance it draws on; `referral` is
    // the commission coming in (as `my_wallet_transactions` labels them).
    return withdrawalTransactionFromRow(
      rows.first,
      kind: WalletTransactionKind.payout,
    );
  }
}
