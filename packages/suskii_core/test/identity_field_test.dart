import 'package:suskii_core/suskii_core.dart';
import 'package:test/test.dart';

AppError _refused(Object? details) =>
    AppError(ErrorCodes.invalidArgument, details: details);

/// A refused form names the answer to change, and the message belongs under
/// that answer.
void main() {
  test('every answer the server can name is found', () {
    expect(
      <String, IdentityField?>{
        for (final name in <String>[
          'id_type',
          'issuing_country',
          'id_number',
          'first_name',
          'last_name',
          'date_of_birth',
          'photo_path',
        ])
          name: IdentityField.of(_refused(name)),
      },
      <String, IdentityField>{
        'id_type': IdentityField.idType,
        'issuing_country': IdentityField.issuingCountry,
        'id_number': IdentityField.idNumber,
        'first_name': IdentityField.firstName,
        'last_name': IdentityField.lastName,
        'date_of_birth': IdentityField.dateOfBirth,
        'photo_path': IdentityField.photoPath,
      },
    );
  });

  test('a refusal that names nothing, or something else, points nowhere', () {
    for (final details in <Object?>[
      null,
      '',
      'reason_key',
      'ID_NUMBER',
      12,
      <String, Object?>{'field': 'id_number'},
    ]) {
      expect(IdentityField.of(_refused(details)), isNull, reason: '$details');
    }
  });

  test('only the refusal of an answer counts', () {
    expect(
      IdentityField.of(
        const AppError(ErrorCodes.rateLimited, details: 'id_number'),
      ),
      isNull,
    );
    expect(IdentityField.of(StateError('id_number')), isNull);
    expect(IdentityField.of(null), isNull);
  });

  test('the codes of the ID form are the ones the server raises', () {
    expect(
      ErrorCodes.identityAlreadyRegistered,
      'ERR_IDENTITY_ALREADY_REGISTERED',
    );
    expect(ErrorCodes.profileNotFound, 'ERR_PROFILE_NOT_FOUND');
    expect(ErrorCodes.idempotencyKeyInvalid, 'ERR_IDEMPOTENCY_KEY_INVALID');
  });
}
