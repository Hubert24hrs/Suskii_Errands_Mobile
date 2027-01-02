import 'errors.dart';

/// One answer of the ID form, as the server names it when it refuses the
/// form. `submit_identity` and `submit_identity_document` then raise
/// ERR_INVALID_ARGUMENT with the name in the DETAIL of the answer, which
/// arrives as [AppError.details].
enum IdentityField {
  idType('id_type'),
  issuingCountry('issuing_country'),
  idNumber('id_number'),
  firstName('first_name'),
  lastName('last_name'),
  dateOfBirth('date_of_birth'),
  photoPath('photo_path');

  const IdentityField(this.wire);

  /// The server's name for it, which is also the name of the parameter
  /// without its `p_`.
  final String wire;

  /// The answer [error] turns away, or null when the refusal is about
  /// something else or does not say.
  static IdentityField? of(Object? error) {
    if (error is! AppError || error.code != ErrorCodes.invalidArgument) {
      return null;
    }
    for (final field in values) {
      if (field.wire == error.details) return field;
    }
    return null;
  }
}
