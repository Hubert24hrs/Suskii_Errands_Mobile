import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The server functions the team page calls, as they answer.
class _Gateway implements SupabaseGateway {
  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    calls.add((function, args));
    return switch (function) {
      'my_organization' => <Map<String, dynamic>>[
        <String, dynamic>{'id': 'org-1'},
      ],
      'invite_member_by_email' => 'invitation-1',
      'my_organization_members' => <Map<String, dynamic>>[
        <String, dynamic>{
          'user_id': 'invitation-1',
          'display_name': 'f***@e***.com',
          'role': 'worker',
          'status': 'invited',
          'verification_status': 'pending',
          'jobs_completed': 0,
          'earnings_minor': 0,
          'currency': 'NGN',
        },
      ],
      _ => throw AppError('unexpected call $function'),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// C16, D6: an invitation by phone was matched to a sign-in number nobody has,
/// so it never reached anybody.
void main() {
  test('a member is invited by email address', () async {
    final gateway = _Gateway();
    final invited = await SupabaseOrganizationRepository(gateway).inviteMember(
      email: 'femi@example.com',
      role: BusinessRole.worker,
      idempotencyKey: 'k1',
    );
    expect(
      gateway.calls.singleWhere((c) => c.$1 == 'invite_member_by_email').$2,
      <String, Object?>{
        'p_idempotency_key': 'k1',
        'p_organization_id': 'org-1',
        'p_email': 'femi@example.com',
        'p_role': 'worker',
      },
    );
    expect(invited.userId, 'invitation-1');
    expect(invited.displayName, 'f***@e***.com');
    expect(invited.verificationStatus, VerificationStatus.pending);
  });
}
