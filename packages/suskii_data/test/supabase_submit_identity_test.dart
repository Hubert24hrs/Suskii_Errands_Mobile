import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The server functions the ID form uses, as they answer.
class _Gateway implements SupabaseGateway {
  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];

  @override
  String? get currentAuthUserId => 'user-1';

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    calls.add((function, args));
    return switch (function) {
      'submit_identity' => <String, dynamic>{
        'document_id': 'document-1',
        'id_type': 'nin',
        'issuing_country': 'NG',
        'number_status': 'in_review',
        'photo_status': 'in_review',
      },
      'submit_kyc_step' => 'in_review',
      'get_my_kyc_profile' => <Map<String, dynamic>>[
        <String, dynamic>{
          'kind': 'government_id',
          'status': 'in_review',
          'attempt_count': 1,
          'required': true,
          'id_type': 'nin',
        },
        <String, dynamic>{
          'kind': 'id_document_capture',
          'status': 'in_review',
          'attempt_count': 1,
          'required': true,
          'id_type': null,
        },
      ],
      _ => throw AppError('unexpected call $function'),
    };
  }

  @override
  Future<Map<String, dynamic>?> selectSingle(
    String table,
    String columns, {
    required String column,
    required Object value,
  }) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.memberName == #selectList
      ? Future<List<Map<String, dynamic>>>.value(<Map<String, dynamic>>[])
      : super.noSuchMethod(invocation);
}

/// A server that turns every call away with [error], and what it was sent.
class _Refusing {
  _Refusing(this.error);

  final Map<String, Object?> error;
  Map<String, Object?>? sent;

  late final SupabaseProviderKycRepository kyc = SupabaseProviderKycRepository(
    SupabaseGateway(
      SupabaseClient(
        'https://project.supabase.co',
        'publishable',
        httpClient: MockClient((http.Request request) async {
          sent = jsonDecode(request.body) as Map<String, Object?>;
          return http.Response(
            jsonEncode(error),
            400,
            request: request,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }),
      ),
    ),
  );

  /// What the app gets for a form.
  Future<AppError> answer(IdentityInput input) async {
    try {
      await kyc.submitIdentity(input, idempotencyKey: 'a-key-for-this-form');
    } on AppError catch (refusal) {
      return refusal;
    }
    fail('nothing was refused');
  }
}

/// PostgREST's answer to `RAISE EXCEPTION`.
Map<String, Object?> _raised(String message, {String? detail}) =>
    <String, Object?>{
      'code': message == 'ERR_INVALID_ARGUMENT' ? '22023' : 'P0001',
      'details': detail,
      'hint': null,
      'message': message,
    };

const IdentityInput _form = IdentityInput(
  idType: 'nin',
  idNumber: '18600000001',
  photoPath: 'user-1/front.jpg',
);

void main() {
  test('the whole form goes in one call, and the list is read again', () async {
    final gateway = _Gateway();
    final profile = await SupabaseProviderKycRepository(gateway).submitIdentity(
      IdentityInput(
        idType: 'passport',
        idNumber: 'A 1234567',
        photoPath: 'user-1/front.jpg',
        issuingCountry: 'UG',
        firstName: ' Ngozi ',
        lastName: 'Eze',
        dateOfBirth: DateTime(1990, 5, 4),
      ),
      idempotencyKey: 'a-key-for-this-form',
    );
    expect(gateway.calls.map((call) => call.$1), <String>[
      'submit_identity',
      'get_my_kyc_profile',
    ]);
    expect(gateway.calls.first.$2, <String, Object?>{
      'p_idempotency_key': 'a-key-for-this-form',
      'p_id_type': 'passport',
      'p_id_number': 'A 1234567',
      'p_photo_path': 'user-1/front.jpg',
      'p_first_name': 'Ngozi',
      'p_last_name': 'Eze',
      // A date and no moment: nobody's birthday moves with a time zone.
      'p_date_of_birth': '1990-05-04',
      'p_issuing_country': 'UG',
    });

    final number = profile.steps.first;
    expect((number.kind, number.idType), (KycStepKind.governmentId, 'nin'));
    expect(profile.idState(null)?.stage, IdStage.waiting);
  });

  test('what is not there is left out and never sent empty', () async {
    for (final nothing in <String?>[null, '', '  ']) {
      final server = _Refusing(_raised('ERR_KYC_STEP_INVALID'));
      await server.answer(
        IdentityInput(
          idType: 'nin',
          idNumber: '18600000001',
          photoPath: nothing,
          issuingCountry: nothing,
          firstName: nothing,
          lastName: nothing,
        ),
      );
      expect(server.sent, <String, Object?>{
        'p_idempotency_key': 'a-key-for-this-form',
        'p_id_type': 'nin',
        'p_id_number': '18600000001',
      });
    }
  });

  test('the photo alone goes on file for the number that is there', () async {
    final gateway = _Gateway();
    await SupabaseProviderKycRepository(gateway).submitStep(
      KycStepKind.idDocumentCapture,
      const IdPhotoInput(uploadRef: 'user-1/front.jpg'),
      idempotencyKey: 'a-key-for-this-photo',
    );
    expect(gateway.calls.first.$1, 'submit_kyc_step');
    expect(gateway.calls.first.$2, <String, Object?>{
      'p_idempotency_key': 'a-key-for-this-photo',
      'p_kind': 'id_document_capture',
      'p_upload_refs': <String>['user-1/front.jpg'],
    });
  });

  group('a refusal', () {
    for (final field in IdentityField.values) {
      test('says that it is about ${field.wire}', () async {
        final refusal = await _Refusing(
          _raised('ERR_INVALID_ARGUMENT', detail: field.wire),
        ).answer(_form);
        expect(refusal.code, ErrorCodes.invalidArgument);
        expect(refusal.details, field.wire);
        expect(IdentityField.of(refusal), field);
      });
    }

    test('of a file that is not theirs names no field', () async {
      final refusal = await _Refusing(_raised('ERR_INVALID_ARGUMENT'))
          .answer(_form);
      expect(refusal.code, ErrorCodes.invalidArgument);
      expect(IdentityField.of(refusal), isNull);
    });

    test('of any other sort arrives under its own code', () async {
      for (final code in <String>[
        ErrorCodes.identityAlreadyRegistered,
        ErrorCodes.kycStepInvalid,
        ErrorCodes.rateLimited,
        ErrorCodes.uploadNotFound,
        ErrorCodes.idempotencyKeyReused,
        ErrorCodes.idempotencyKeyInvalid,
        ErrorCodes.profileNotFound,
      ]) {
        final refusal = await _Refusing(_raised(code)).answer(_form);
        expect(refusal.code, code);
        expect(IdentityField.of(refusal), isNull);
      }
    });
  });

  group('one key belongs to one filled form', () {
    test('a retry keeps it', () {
      final key = IntentKey();
      expect(key.of(_form), key.of(_form));
      // Also when the form is put together anew, as a screen does.
      IdentityInput filled() => IdentityInput(
        idType: 'passport',
        idNumber: 'A1234567',
        photoPath: 'user-1/front.jpg',
        issuingCountry: 'UG',
        firstName: 'Ngozi',
        lastName: 'Eze',
        dateOfBirth: DateTime(1990, 5, 4),
      );
      expect(key.of(filled()), key.of(filled()));
      expect(key.of(filled()), hasLength(inInclusiveRange(16, 128)));
    });

    test('every answer that changes gets a new one', () {
      IdentityInput form({
        String idType = 'passport',
        String idNumber = 'A1234567',
        String? photoPath = 'user-1/front.jpg',
        String? issuingCountry = 'UG',
        String? firstName = 'Ngozi',
        String? lastName = 'Eze',
        int birthDay = 4,
      }) => IdentityInput(
        idType: idType,
        idNumber: idNumber,
        photoPath: photoPath,
        issuingCountry: issuingCountry,
        firstName: firstName,
        lastName: lastName,
        dateOfBirth: DateTime(1990, 5, birthDay),
      );
      final key = IntentKey();
      final used = <String>{key.of(form())};
      for (final changed in <IdentityInput>[
        form(idType: 'drivers_licence'),
        form(idNumber: 'A1234568'),
        form(photoPath: 'user-1/second.jpg'),
        form(photoPath: null),
        form(issuingCountry: 'KE'),
        form(issuingCountry: null),
        form(firstName: 'Amaka'),
        form(lastName: 'Bello'),
        form(birthDay: 5),
        // Back to the first answers: it was another form in between.
        form(),
      ]) {
        final next = key.of(changed);
        expect(used, isNot(contains(next)), reason: '$changed');
        used.add(next);
      }
    });

    test('and the number is not readable in a log', () {
      expect(_form.toString(), isNot(contains('18600000001')));
      expect(
        const IdPhotoInput(uploadRef: 'user-1/front.jpg').toString(),
        isNot(contains('front')),
      );
    });
  });
}
