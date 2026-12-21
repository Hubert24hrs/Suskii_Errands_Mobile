import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_auth_repository.dart' show profileRowColumns;
import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// UserRepository over Supabase: the caller's own `profiles` row (RLS-scoped)
/// merged with the GoTrue identity for phone/email, and `set_active_mode`
/// for the customer/provider switch — the server enforces provider KYC
/// (`ERR_PROVIDER_NOT_VERIFIED`). The RPC takes no idempotency key (the mode
/// switch is naturally idempotent — same input, same state).
class SupabaseUserRepository implements UserRepository {
  SupabaseUserRepository(this._gateway);

  final SupabaseGateway _gateway;

  @override
  Future<AppUser> getProfile() async {
    final authUser = _gateway.auth.currentUser;
    if (authUser == null) throw const AppError(ErrorCodes.unauthenticated);
    final row = await _gateway.selectSingle(
      'profiles',
      profileRowColumns,
      column: 'user_id',
      value: authUser.id,
    );
    if (row == null) throw const AppError(ErrorCodes.unauthenticated);
    return appUserFromProfileRow(
      row,
      phoneE164: authUser.phone,
      email: authUser.email,
    );
  }

  @override
  Stream<AppUser> watchProfile() async* {
    final authUser = _gateway.auth.currentUser;
    if (authUser == null) throw const AppError(ErrorCodes.unauthenticated);
    await for (final rows in _gateway.streamRows(
      'profiles',
      filterColumn: 'user_id',
      filterValue: authUser.id,
      every: const Duration(seconds: 30),
    )) {
      if (rows.isEmpty) continue;
      yield appUserFromProfileRow(
        rows.first,
        phoneE164: authUser.phone,
        email: authUser.email,
      );
    }
  }

  @override
  Future<AppUser> updateDisplayName(String displayName) async {
    final authUser = _gateway.auth.currentUser;
    if (authUser == null) throw const AppError(ErrorCodes.unauthenticated);
    final name = displayName.trim();
    if (name.isEmpty || name.length > 80) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    // `display_name` is one of the four columns the UPDATE grant covers.
    final rows = await _gateway.updateRows(
      'profiles',
      <String, Object?>{'display_name': name},
      column: 'user_id',
      value: authUser.id,
      columns: profileRowColumns,
    );
    if (rows.isEmpty) throw const AppError(ErrorCodes.unauthenticated);
    return appUserFromProfileRow(
      rows.first,
      phoneE164: authUser.phone,
      email: authUser.email,
    );
  }

  @override
  Future<UserMode> setActiveMode(
    UserMode mode, {
    required String idempotencyKey,
  }) async {
    final result = await _gateway.rpc('set_active_mode', <String, Object?>{
      'p_mode': mode == UserMode.provider ? 'provider' : 'customer',
    });
    return userModeFromWire(result);
  }

  @override
  Future<AppUser> selectInitialRole(
    UserMode role, {
    required String idempotencyKey,
  }) async {
    await _gateway.rpc('select_initial_role', <String, Object?>{
      'p_role': role == UserMode.provider ? 'provider' : 'customer',
      'p_idempotency_key': idempotencyKey,
    });
    return getProfile();
  }

  @override
  Future<ContactPhone> setContactPhone(
    String phoneE164, {
    required String idempotencyKey,
  }) async {
    final result = await _gateway.rpc('set_contact_phone', <String, Object?>{
      'p_phone': phoneE164,
      'p_idempotency_key': idempotencyKey,
    });
    if (result is! Map<String, dynamic>) {
      throw const AppError(ErrorCodes.unknown);
    }
    return contactPhoneFromJson(result);
  }

  @override
  Future<ContactPhone?> myContactPhone() async {
    final result = await _gateway.rpc('my_contact_phone');
    return result is Map<String, dynamic> ? contactPhoneFromJson(result) : null;
  }

  @override
  Future<AppUser> changeCountry(
    String countryCode, {
    required String idempotencyKey,
  }) async {
    await _gateway.rpc('change_my_country', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_country_code': countryCode,
    });
    return getProfile();
  }

  @override
  Future<String?> countryAtPoint(double latitude, double longitude) async {
    final code = await _gateway.rpc('country_at_point', <String, Object?>{
      'p_lat': latitude,
      'p_lng': longitude,
    });
    return code is String && code.trim().isNotEmpty ? code.trim() : null;
  }
}
