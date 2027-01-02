import 'dart:async';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

const KycStepKind _number = KycStepKind.governmentId;
const KycStepKind _photo = KycStepKind.idDocumentCapture;

const String _wrongKind = 'ERR_INVALID_ARGUMENT (id_type)';
const String _wrongNumber = 'ERR_INVALID_ARGUMENT (id_number)';
const String _noPhoto = 'ERR_INVALID_ARGUMENT (photo_path)';
const String _wrongCountry = 'ERR_INVALID_ARGUMENT (issuing_country)';

/// A NIN by its last digits.
String _nin(int n) => '186${n.toString().padLeft(8, '0')}';

/// The mock's half of `supabase/tests/database/186_id_in_one_form_test.sql`:
/// the same calls get the same answers, so a screen that works on the mock
/// works on the server.
void main() {
  late MockDatabase db;
  late MockBehavior behavior;
  late MockProviderKycRepository kyc;

  void start() {
    db = MockDatabase();
    behavior = MockBehavior(
      latency: Duration.zero,
      // An officer looks at it when the test says so.
      kycReviewDelay: const Duration(days: 1),
      // Verified as nothing, and nothing of theirs is on file.
      currentUserId: 'user-chidi',
    );
    kyc = MockProviderKycRepository(db, behavior);
  }

  setUp(start);

  /// Signs in as somebody else, who lives in [country].
  void become(String userId, {String country = 'NG'}) {
    behavior.currentUserId = userId;
    db.users[userId] = db.users[userId]!.copyWith(countryCode: country);
    if (country == 'RW') db.countryPacks['RW'] = kMockRwandaPack;
  }

  ProviderKycProfile profile() => db.kycProfiles[behavior.currentUserId]!;
  KycStep step(KycStepKind kind) =>
      profile().steps.singleWhere((KycStep s) => s.kind == kind);
  IdState state() => profile().idState(
    db.countryPacks[db.users[behavior.currentUserId]!.countryCode],
  )!;

  /// How the two halves stand, or the code of the refusal with the answer it
  /// names.
  Future<String> answer(Future<ProviderKycProfile> Function() send) async {
    try {
      await send();
      return '${step(_number).status.name} / ${step(_photo).status.name}';
    } on AppError catch (refusal) {
      return <Object>[
        refusal.code,
        if (refusal.details != null) '(${refusal.details})',
      ].join(' ');
    }
  }

  String upload(String file) {
    final path = '${behavior.currentUserId}/$file';
    db.uploadedObjects[path] = 1;
    return path;
  }

  Future<String> send(IdentityInput input, {String? key}) => answer(
    () => kyc.submitIdentity(input, idempotencyKey: key ?? newIdempotencyKey()),
  );

  /// The whole form, with a picture that is uploaded first.
  Future<String> form(
    String idType,
    String number, {
    String? photo,
    String? key,
    String? country,
    String? first,
    String? last,
    DateTime? born,
  }) => send(
    IdentityInput(
      idType: idType,
      idNumber: number,
      photoPath: photo == null ? null : upload(photo),
      issuingCountry: country,
      firstName: first,
      lastName: last,
      dateOfBirth: born,
    ),
    key: key,
  );

  /// The two calls of an app that shows two tiles.
  Future<String> oldNumber(String idType, String number, {String? key}) =>
      answer(
        () => kyc.submitStep(
          _number,
          IdDocumentInput(idType: idType, idNumber: number),
          idempotencyKey: key ?? newIdempotencyKey(),
        ),
      );
  Future<String> photoAlone(String file, {String? key}) => answer(
    () => kyc.submitStep(
      _photo,
      IdPhotoInput(uploadRef: upload(file)),
      idempotencyKey: key ?? newIdempotencyKey(),
    ),
  );

  void decide(KycStepKind half, KycStepStatus outcome, {String? reason}) =>
      kyc.decideStep(
        half,
        outcome,
        reasonKey: outcome == KycStepStatus.rejected
            ? reason ?? 'kycRejectMismatch'
            : null,
      );
  void approve(KycStepKind half) => decide(half, KycStepStatus.verified);
  void refuse(KycStepKind half) => decide(half, KycStepStatus.rejected);

  /// Everything on file about the ID: the kind and the number, each half with
  /// how often it was sent, the picture, and the name with the birth date.
  String onFile() {
    final me = behavior.currentUserId;
    final document = db.identityDocuments[me];
    final details = document?.details;
    String half(KycStepKind kind) =>
        '${step(kind).status.name} x${step(kind).attemptCount}';
    return <String>[
      if (document == null)
        'no number'
      else
        '${document.idType} ${document.number}',
      half(_number),
      <String>[half(_photo), ?db.idPhotoFiles[me]?.split('/').last].join(' '),
      if (details != null)
        '${details.firstName} ${details.lastName} '
            '${details.dateOfBirth.year}',
    ].join('; ');
  }

  group('both halves in one call', () {
    test('take their place together', () async {
      expect(
        await form(
          'nin',
          '186 0000-0001',
          photo: 'front.jpg',
          first: 'Ngozi',
          last: 'Eze',
          born: DateTime(1990, 5, 4),
        ),
        'inReview / inReview',
      );
      // Nothing of the name and the birth date nobody was asked for.
      expect(onFile(), 'nin 18600000001; inReview x1; inReview x1 front.jpg');
      expect(step(_number).idType, 'nin');
      expect(step(_photo).idType, isNull);
      expect(state().stage, IdStage.waiting);
    });

    test('a repeat has the same answer and changes nothing', () async {
      final key = newIdempotencyKey();
      Future<String> again({
        String number = '18600000001',
        String kind = 'nin',
        String photo = 'front.jpg',
        String? country,
        String last = 'Eze',
      }) => form(
        kind,
        number,
        photo: photo,
        key: key,
        country: country,
        first: 'Ngozi',
        last: last,
        born: DateTime(1990, 5, 4),
      );

      expect(await again(), 'inReview / inReview');
      expect(await again(number: '186-0000-0001'), 'inReview / inReview');
      expect(onFile(), 'nin 18600000001; inReview x1; inReview x1 front.jpg');

      const reused = ErrorCodes.idempotencyKeyReused;
      expect(await again(number: _nin(2)), reused);
      expect(await again(kind: 'passport'), reused);
      expect(await again(photo: 'second.jpg'), reused);
      expect(await again(last: 'Bello'), reused);
      expect(
        await form('nin', _nin(1), key: 'too-short', photo: 'front.jpg'),
        ErrorCodes.idempotencyKeyInvalid,
      );
      expect(onFile(), 'nin 18600000001; inReview x1; inReview x1 front.jpg');
    });

    test('the same answers under a new key move nothing', () async {
      await form('nin', _nin(1), photo: 'front.jpg');
      expect(
        await form('nin', _nin(1), photo: 'front.jpg'),
        'inReview / inReview',
      );
      expect(onFile(), 'nin 18600000001; inReview x1; inReview x1 front.jpg');
    });

    test('another ID takes the place of one that waits', () async {
      final first = newIdempotencyKey();
      await form('nin', _nin(1), photo: 'front.jpg', key: first);
      expect(
        await form('passport', 'a 1234567', photo: 'second.jpg'),
        'inReview / inReview',
      );
      const second = 'passport A1234567; inReview x2; inReview x2 second.jpg';
      expect(onFile(), second);
      expect(step(_number).idType, 'passport');

      // A retry that comes late does not bring the first number back.
      expect(
        await form('nin', _nin(1), photo: 'front.jpg', key: first),
        'inReview / inReview',
      );
      expect(onFile(), second);
    });

    test('an answer that got lost can be asked for again', () async {
      final key = newIdempotencyKey();
      behavior.loseNextAnswer = true;
      expect(
        await form('nin', _nin(1), photo: 'front.jpg', key: key),
        ErrorCodes.network,
      );
      expect(onFile(), 'nin 18600000001; inReview x1; inReview x1 front.jpg');
      expect(
        await form('nin', _nin(1), photo: 'front.jpg', key: key),
        'inReview / inReview',
      );
      expect(onFile(), 'nin 18600000001; inReview x1; inReview x1 front.jpg');
    });
  });

  test('both halves or neither: after a refusal nothing is on file', () async {
    // Somebody else's folder, a file that is not there, no file.
    db.uploadedObjects['user-ada/front.jpg'] = 1;
    for (final (path, refusal) in <(String, String)>[
      ('user-ada/front.jpg', ErrorCodes.invalidArgument),
      ('user-chidi/nothing.jpg', ErrorCodes.uploadNotFound),
      ('user-chidi/../user-ada/front.jpg', ErrorCodes.uploadNotFound),
      ('', ErrorCodes.invalidArgument),
    ]) {
      expect(
        await send(
          IdentityInput(idType: 'nin', idNumber: _nin(2), photoPath: path),
        ),
        refusal,
        reason: path,
      );
    }
    expect(await form('nin', _nin(2)), _noPhoto);
    // The NIN of somebody who is on file, however it is typed.
    for (final taken in <String>['11111111111', '1111 111-1111\u200B']) {
      expect(
        await form('nin', taken, photo: 'front.jpg'),
        ErrorCodes.identityAlreadyRegistered,
      );
    }
    // The answers themselves. The kinds are Nigeria's three and no other.
    for (final kind in <String>['library_card', 'bvn', 'voters_card', '']) {
      expect(await form(kind, _nin(2), photo: 'front.jpg'), _wrongKind);
    }
    for (final number in <String>['1860000000', '1860000000O', '', '../']) {
      expect(await form('nin', number, photo: 'front.jpg'), _wrongNumber);
    }
    expect(await form('passport', 'B12', photo: 'front.jpg'), _wrongNumber);
    expect(await form('passport', 'B12_4', photo: 'front.jpg'), _wrongNumber);
    expect(await form('passport', 'B' * 41, photo: 'front.jpg'), _wrongNumber);

    expect(db.identityDocuments, isNot(contains('user-chidi')));
    expect(db.idPhotoFiles, isEmpty);
    expect(db.idFormsTaken, isEmpty);
    expect(
      db.idempotentResults.keys.where((key) => key.startsWith('user-chidi')),
      isEmpty,
    );
    expect(step(_number).status, KycStepStatus.notStarted);
    expect(step(_photo).status, KycStepStatus.notStarted);
  });

  test('a kind is recognised by its letters, and filed under the '
      "pack's own word", () async {
    for (final (typed, kind) in <(String, String)>[
      ('NIN', 'nin'),
      ('national_id', 'nin'),
      ('International Passport', 'passport'),
      ("Driver's License", 'drivers_licence'),
    ]) {
      expect(
        await form(typed, '18600000001', photo: 'front.jpg'),
        'inReview / inReview',
        reason: typed,
      );
      expect(step(_number).idType, kind);
    }
  });

  test('an account without a country has no list to choose from', () async {
    become('user-chidi', country: '');
    expect(
      await form('nin', _nin(1), photo: 'front.jpg'),
      ErrorCodes.profileNotFound,
    );
  });

  group('somebody who has one half on file', () {
    test('a number alone waits for its photo', () async {
      expect(await oldNumber('nin', _nin(3)), 'inProgress / notStarted');
      expect(step(_number).idType, 'nin');
      expect(state().stage, IdStage.photoMissing);
      expect(state().sending, IdSending.photoOnly);

      // The form takes the same number with its photo, and only that is new.
      expect(
        await form('nin', _nin(3), photo: 'front.jpg'),
        'inReview / inReview',
      );
      expect(onFile(), 'nin 18600000003; inReview x1; inReview x1 front.jpg');
    });

    test('and the photo alone completes it', () async {
      await oldNumber('nin', _nin(3));
      expect(await photoAlone('front.jpg'), 'inReview / inReview');
      expect(onFile(), 'nin 18600000003; inReview x1; inReview x1 front.jpg');
    });

    test('a photo alone waits for its number', () async {
      expect(await photoAlone('front.jpg'), 'notStarted / inReview');
      expect(step(_number).idType, isNull);
      expect(state().stage, IdStage.numberMissing);
      expect(state().sending, IdSending.numberOnly);

      expect(await form('drivers_licence', 'ABC186004'), 'inReview / inReview');
      expect(
        onFile(),
        'drivers_licence ABC186004; inReview x1; inReview x1 front.jpg',
      );
    });

    test('a photo step without a file does not stand in for a photo', () async {
      await photoAlone('front.jpg');
      db.idPhotoFiles[behavior.currentUserId] = null;
      // The statuses do not show it, so the form is told: it has to ask for
      // the picture after all.
      expect(state().sending, IdSending.numberOnly);
      expect(await form('nin', _nin(5)), _noPhoto);
      expect(
        await form('nin', _nin(5), photo: 'front.jpg'),
        'inReview / inReview',
      );
      expect(onFile(), 'nin 18600000005; inReview x1; inReview x2 front.jpg');
    });
  });

  group('an approved number', () {
    setUp(() async {
      await form('nin', _nin(3), photo: 'front.jpg');
      approve(_number);
    });

    test('is not swapped, and nothing that came with the swap stays', () async {
      const invalid = ErrorCodes.kycStepInvalid;
      expect(await form('nin', _nin(33), photo: 'second.jpg'), invalid);
      expect(await form('passport', 'B186', photo: 'second.jpg'), invalid);
      // Nobody is asked for a photo of an ID that is refused anyway.
      expect(await form('passport', 'B1860003'), invalid);
      expect(await oldNumber('nin', _nin(33)), invalid);
      // Also not to a number that is somebody else's: the same answer.
      expect(await form('nin', '11111111111', photo: 'second.jpg'), invalid);
      expect(onFile(), 'nin 18600000003; verified x1; inReview x1 front.jpg');
    });

    test('takes a better photo', () async {
      expect(
        await form('nin', _nin(3), photo: 'second.jpg'),
        'verified / inReview',
      );
      expect(onFile(), 'nin 18600000003; verified x1; inReview x2 second.jpg');
    });

    test('wants a new photo once its photo was refused', () async {
      refuse(_photo);
      expect(
        (state().stage, state().sending, state().idType),
        (IdStage.photoRefused, IdSending.photoOnly, 'nin'),
      );
      expect(await form('nin', _nin(3)), _noPhoto);
      // Even the same file is a new submission then.
      expect(
        await form('nin', _nin(3), photo: 'front.jpg'),
        'verified / inReview',
      );
      expect(onFile(), 'nin 18600000003; verified x1; inReview x2 front.jpg');
    });

    test('with an approved photo takes no form at all', () async {
      approve(_photo);
      expect(state().stage, IdStage.verified);
      const invalid = ErrorCodes.kycStepInvalid;
      expect(await form('nin', _nin(3), photo: 'second.jpg'), invalid);
      expect(await form('nin', _nin(3)), invalid);
      expect(onFile(), 'nin 18600000003; verified x1; verified x1 front.jpg');
    });
  });

  group('a refused number', () {
    setUp(() async {
      await form('drivers_licence', 'ABC186004', photo: 'front.jpg');
    });

    test('goes off file with its kind, and the photo stays', () async {
      refuse(_number);
      expect(onFile(), 'no number; rejected x1; inReview x1 front.jpg');
      expect(step(_number).idType, isNull);
      expect(step(_number).rejectionReasonKey, 'kycRejectMismatch');
      expect(state().stage, IdStage.numberRefused);
      expect(state().sending, IdSending.numberOnly);
      expect(state().kindRule, IdKindRule.ask);
    });

    test('is typed again without another picture', () async {
      approve(_photo);
      refuse(_number);
      expect(await form('drivers_licence', 'ABC186044'), 'inReview / verified');
      expect(step(_number).rejectionReasonKey, isNull);
      expect(
        onFile(),
        'drivers_licence ABC186044; inReview x2; verified x1 front.jpg',
      );
    });

    test('another ID comes with its own photo and is judged whole', () async {
      approve(_photo);
      refuse(_number);
      expect(
        await form('passport', 'B1860004', photo: 'second.jpg'),
        'inReview / inReview',
      );
      expect(
        onFile(),
        'passport B1860004; inReview x2; inReview x2 second.jpg',
      );
    });

    test('is free for the person it belongs to', () async {
      refuse(_number);
      become('user-kofi');
      expect(
        await form('drivers_licence', 'ABC186004', photo: 'front.jpg'),
        'inReview / inReview',
      );
    });

    test('a photo that is refused with it has to come again', () async {
      refuse(_number);
      refuse(_photo);
      expect(state().stage, IdStage.bothRefused);
      expect(await form('drivers_licence', 'ABC186004'), _noPhoto);
      expect(
        await form('drivers_licence', 'ABC186004', photo: 'second.jpg'),
        'inReview / inReview',
      );
    });
  });

  test('a refused photo is sent again alone, and the number comes back to '
      'the officer with it', () async {
    await form('nin', _nin(3), photo: 'front.jpg');
    refuse(_photo);
    expect(onFile(), 'nin 18600000003; inProgress x1; rejected x1 front.jpg');
    expect(state().stage, IdStage.photoRefused);
    expect(await photoAlone('second.jpg'), 'inReview / inReview');
    expect(onFile(), 'nin 18600000003; inReview x1; inReview x2 second.jpg');
  });

  group('the photo on file is the photo of the ID it was sent with', () {
    setUp(() => form('nin', _nin(15), photo: 'front.jpg'));

    test('another kind does not go under it', () async {
      expect(await form('passport', 'B1860015'), _noPhoto);
      expect(onFile(), 'nin 18600000015; inReview x1; inReview x1 front.jpg');
    });

    test('a mistake in the number is put right without it', () async {
      expect(await form('nin', _nin(51)), 'inReview / inReview');
      expect(onFile(), 'nin 18600000051; inReview x2; inReview x1 front.jpg');
    });

    test('approved as a NIN, it is looked at again as a passport', () async {
      approve(_photo);
      expect(
        await form('passport', 'B1860015', photo: 'front.jpg'),
        'inReview / inReview',
      );
      expect(onFile(), 'passport B1860015; inReview x2; inReview x2 front.jpg');
    });

    test('the two calls of an older app ask for nothing new', () async {
      expect(await oldNumber('passport', 'B1860015'), 'inReview / inReview');
      expect(onFile(), 'passport B1860015; inReview x2; inReview x1 front.jpg');
    });
  });

  group('a kind of ID from before', () {
    /// Somebody whose BVN is on file since the list still had it.
    void onFileBefore(KycStepStatus number, KycStepStatus photo) {
      final me = behavior.currentUserId;
      db.kycProfiles[me] = ProviderKycProfile(
        userId: me,
        kind: ProviderKind.individual,
        serviceCategoryIds: const <String>[],
        serviceAreaIds: const <String>[],
        overallStatus: KycStepStatus.inProgress,
        steps: <KycStep>[
          KycStep(
            kind: _number,
            status: number,
            attemptCount: 1,
            idType: 'bvn',
          ),
          KycStep(kind: _photo, status: photo, attemptCount: 0),
        ],
      );
    }

    test('gets its photo, and is not asked for again', () async {
      onFileBefore(KycStepStatus.inProgress, KycStepStatus.notStarted);
      expect(state().idType, 'bvn');
      expect(state().kindRule, IdKindRule.fixed);
      expect(await photoAlone('front.jpg'), 'inReview / inReview');
      expect(step(_number).idType, 'bvn');
    });

    test('is not taken as a new one', () async {
      onFileBefore(KycStepStatus.inReview, KycStepStatus.inReview);
      expect(await form('bvn', _nin(1), photo: 'front.jpg'), _wrongKind);
      expect(step(_number).idType, 'bvn');
    });
  });

  group('while the name and the birth date are asked', () {
    setUp(() => behavior.idDetailsAsked = true);

    Future<String> ngozi({
      String number = '18600000006',
      String? photo = 'front.jpg',
      String? first = 'Ngozi',
      String? last = 'Eze',
      DateTime? born,
      bool unborn = false,
      String? key,
    }) => form(
      'nin',
      number,
      photo: photo,
      first: first,
      last: last,
      born: unborn ? null : born ?? DateTime(1990, 5, 4),
      key: key,
    );

    test('the app is told so, and otherwise not', () async {
      Future<bool?> told() async => (await MockBootstrapRepository(
        db,
        behavior,
      ).getBootstrap()).featureFlags['kyc.id_details'];
      expect(await told(), isTrue);
      behavior.idDetailsAsked = false;
      expect(await told(), isFalse);
    });

    test('all three are needed, and the refusal names the first', () async {
      String wrong(String name) => 'ERR_INVALID_ARGUMENT ($name)';
      expect(await ngozi(first: null), wrong('first_name'));
      expect(await ngozi(first: '<b>Ngozi</b>'), wrong('first_name'));
      expect(await ngozi(last: '  '), wrong('last_name'));
      expect(await ngozi(last: 'Eze2'), wrong('last_name'));
      expect(await ngozi(unborn: true), wrong('date_of_birth'));
      expect(await ngozi(first: null, unborn: true), wrong('first_name'));
      expect(db.identityDocuments, isNot(contains('user-chidi')));
      expect(db.idFormsTaken, isEmpty);
    });

    test(
      'a provider is 18 to 100 years old',
      () => withClock(Clock.fixed(DateTime.utc(2026, 12, 31, 12)), () async {
        for (final born in <DateTime>[
          DateTime(2009),
          DateTime(1925, 12, 31),
          DateTime(2027),
        ]) {
          expect(
            await ngozi(born: born),
            'ERR_INVALID_ARGUMENT (date_of_birth)',
            reason: '$born',
          );
        }
        for (final born in <DateTime>[DateTime(2008, 12, 31), DateTime(1926)]) {
          expect(
            await ngozi(born: born),
            'inReview / inReview',
            reason: '$born',
          );
        }
      }),
    );

    test('names of any language are kept as they read', () async {
      for (final (typed, kept) in <(String, String)>[
        ('  Ngozi   Ada ', 'Ngozi Ada'),
        ('O\u2019Neil\u2010Ade', "O'Neil-Ade"),
        ('J', 'J'),
        ('\u738B\u5C0F\u660E', '\u738B\u5C0F\u660E'),
        (
          '\u0645\u064F\u062D\u064E\u0645\u0651',
          '\u0645\u064F\u062D\u064E\u0645\u0651',
        ),
        ('Ng\u200Bozi', 'Ngozi'),
      ]) {
        expect(await ngozi(first: typed), 'inReview / inReview');
        expect(db.identityDocuments['user-chidi']!.details!.firstName, kept);
      }
      for (final none in <String>['Ngozi1', 'a_b', '-', "'", '\u200B', '@']) {
        expect(await ngozi(first: none), endsWith('(first_name)'));
      }
      expect(await ngozi(first: 'a' * 80), 'inReview / inReview');
      expect(await ngozi(first: 'a' * 81), endsWith('(first_name)'));
    });

    test('they are kept beside the number, and never shown', () async {
      await ngozi();
      expect(
        onFile(),
        'nin 18600000006; inReview x1; inReview x1 front.jpg; Ngozi Eze 1990',
      );
      // Without the time of day: its fraction of a second can read 1990 too.
      final shown = profile().toString().replaceAll(
        RegExp(r'\d\d:\d\d:\d\d\.\d+'),
        '',
      );
      expect(shown, contains('submittedAt: '));
      expect(shown, isNot(matches('Ngozi|Eze|1990|18600000006')));
    });

    test('a correction is for an officer, and the photo stays', () async {
      await ngozi();
      expect(await ngozi(photo: null, last: 'Bello'), 'inReview / inReview');
      expect(
        onFile(),
        'nin 18600000006; inReview x2; inReview x1 front.jpg; '
        'Ngozi Bello 1990',
      );
      // An older app cannot ask, and what was told about the number stays.
      await oldNumber('nin', '18600000006');
      expect(onFile(), endsWith('Ngozi Bello 1990'));
      // It was told about this number and goes with another.
      await oldNumber('nin', _nin(66));
      expect(onFile(), 'nin 18600000066; inReview x3; inReview x1 front.jpg');
    });

    test('approved with them, nobody changes them', () async {
      await ngozi();
      approve(_number);
      const invalid = ErrorCodes.kycStepInvalid;
      expect(await ngozi(photo: 'second.jpg', first: 'Amaka'), invalid);
      expect(
        await ngozi(photo: 'second.jpg', born: DateTime(1991, 5, 4)),
        invalid,
      );
      expect(await ngozi(photo: 'second.jpg'), 'verified / inReview');
      expect(onFile(), endsWith('Ngozi Eze 1990'));
    });

    test('approved without them, they are not added', () async {
      behavior.idDetailsAsked = false;
      await form('nin', _nin(5), photo: 'front.jpg');
      approve(_number);
      behavior.idDetailsAsked = true;
      expect(
        await ngozi(number: _nin(5), photo: 'second.jpg'),
        'verified / inReview',
      );
      expect(onFile(), 'nin 18600000005; verified x1; inReview x2 second.jpg');
    });

    test('turned off again, a repeat is still a repeat', () async {
      final key = newIdempotencyKey();
      await ngozi(key: key);
      behavior.idDetailsAsked = false;
      expect(await ngozi(key: key), 'inReview / inReview');
      expect(await ngozi(first: 'Another'), 'inReview / inReview');
      expect(
        onFile(),
        'nin 18600000006; inReview x1; inReview x1 front.jpg; Ngozi Eze 1990',
      );
    });
  });

  test('ten forms a day, by both calls together', () async {
    final lastDay = Clock.fixed(DateTime.utc(2026, 12, 31, 12));
    await withClock(lastDay, () async {
      final ninth = newIdempotencyKey();
      for (var n = 1; n <= 8; n++) {
        expect(
          n.isEven
              ? await form('nin', _nin(1000 + n), photo: 'front.jpg')
              : await oldNumber('nin', _nin(1000 + n)),
          startsWith('in'),
        );
      }
      await form('nin', _nin(1009), photo: 'front.jpg', key: ninth);

      // Refused, repeated and a photo alone: none of them counts.
      expect(
        await form('nin', '11111111111', photo: 'front.jpg'),
        ErrorCodes.identityAlreadyRegistered,
      );
      expect(
        await form('nin', _nin(1009), photo: 'front.jpg', key: ninth),
        'inReview / inReview',
      );
      expect(await photoAlone('second.jpg'), 'inReview / inReview');

      final tenth = newIdempotencyKey();
      expect(
        await form('nin', _nin(1010), photo: 'front.jpg', key: tenth),
        'inReview / inReview',
      );
      expect(
        await form('nin', _nin(1011), photo: 'front.jpg'),
        ErrorCodes.rateLimited,
      );
      expect(await oldNumber('nin', _nin(1011)), ErrorCodes.rateLimited);
      expect(onFile(), 'nin 18600001010; inReview x10; inReview x3 front.jpg');

      // A wrong number is told before the limit, and a repeat has its answer.
      expect(await form('nin', '123', photo: 'front.jpg'), _wrongNumber);
      expect(
        await form('nin', _nin(1010), photo: 'front.jpg', key: tenth),
        'inReview / inReview',
      );
      // Its photo can still be put right.
      expect(await photoAlone('second.jpg'), 'inReview / inReview');

      become('user-kofi');
      expect(
        await form('nin', _nin(1101), photo: 'front.jpg'),
        'inReview / inReview',
      );
      become('user-chidi');
    });
    await withClock(Clock.fixed(DateTime.utc(2027, 1, 1, 0, 1)), () async {
      expect(
        await form('nin', _nin(1011), photo: 'front.jpg'),
        'inReview / inReview',
      );
    });
  });

  group('the country that issued it', () {
    String country() {
      final document = db.identityDocuments[behavior.currentUserId]!;
      return <String>[
        document.idType,
        document.issuingCountry,
        if (document.issuingCountryGiven) 'named' else 'not named',
      ].join(' ');
    }

    test('is kept for a passport and a licence', () async {
      await form('passport', 'U1860017', photo: 'front.jpg', country: ' ug ');
      expect(country(), 'passport UG named');
      for (final (n, blank) in <String?>[null, '', '  '].indexed) {
        await form('passport', 'U186001$n', photo: 'front.jpg', country: blank);
        expect(country(), 'passport NG not named');
      }
      for (final none in <String>['XX', 'EU', 'UK', 'UGA', 'U', 'Uganda']) {
        expect(
          await form(
            'drivers_licence',
            'R1860018',
            photo: 'front.jpg',
            country: none,
          ),
          _wrongCountry,
          reason: none,
        );
      }
      // A NIN is Nigeria's, whatever is sent for it.
      await form('nin', _nin(19), photo: 'front.jpg', country: 'XX');
      expect(country(), 'nin NG not named');
    });

    test('says whether two numbers are one ID', () async {
      await form('passport', 'U1860017', photo: 'front.jpg', country: 'UG');
      const taken = ErrorCodes.identityAlreadyRegistered;

      become('user-kofi');
      // Of another country it is another passport.
      expect(
        await form('passport', 'U1860017', photo: 'front.jpg', country: 'KE'),
        'inReview / inReview',
      );
      expect(
        await form('passport', 'U1860017', photo: 'front.jpg', country: 'UG'),
        taken,
      );
      // Sent again by an older app, their own is still their own.
      expect(await oldNumber('passport', 'U1860017'), 'inReview / inReview');
      expect(country(), 'passport KE named');

      // For anybody else, an app that names no country is no way round it.
      become('user-ke-1');
      expect(await oldNumber('passport', 'U1860017'), taken);
      // Nor does naming one free a passport that is on file without.
      await oldNumber('passport', 'P1860021');
      become('user-za-1');
      expect(
        await form('passport', 'P1860021', photo: 'front.jpg', country: 'GH'),
        taken,
      );
    });

    test('can be named later, until the ID is approved', () async {
      await oldNumber('passport', 'P1860021');
      expect(
        await form('passport', 'P1860021', photo: 'front.jpg', country: 'UG'),
        'inReview / inReview',
      );
      expect(country(), 'passport UG named');
      expect(onFile(), 'passport P1860021; inReview x2; inReview x1 front.jpg');
      // Another tile of an older app leaves it there.
      await oldNumber('passport', 'P1860021');
      expect(country(), 'passport UG named');

      approve(_number);
      expect(
        await form('passport', 'P1860021', photo: 'second.jpg', country: 'TZ'),
        ErrorCodes.kycStepInvalid,
      );
    });

    test(
      'approved without one, the form takes the photo and no more',
      () async {
        await form('passport', 'P1860023', photo: 'front.jpg');
        approve(_number);
        expect(
          await form(
            'passport',
            'P1860023',
            photo: 'second.jpg',
            country: 'UG',
          ),
          'verified / inReview',
        );
        expect(country(), 'passport NG not named');
      },
    );

    test('a number is not moved to where somebody has it', () async {
      // Of Uganda, and sent there.
      await form('passport', 'U1860017', photo: 'front.jpg', country: 'UG');
      become('user-kofi', country: 'GH');
      // An older app, in a country where nobody has that number.
      expect(
        await oldNumber('passport', 'U1860017'),
        'inProgress / notStarted',
      );
      expect(country(), 'passport GH not named');
      expect(
        await form('passport', 'U1860017', photo: 'front.jpg', country: 'UG'),
        ErrorCodes.identityAlreadyRegistered,
      );
      expect(country(), 'passport GH not named');
    });
  });

  group('Rwanda', () {
    setUp(() => become('user-chidi', country: 'RW'));

    test('its five kinds, in its own order', () async {
      final pack = (await MockBootstrapRepository(
        db,
        behavior,
      ).getBootstrap()).countryPack;
      expect(pack.countryCode, 'RW');
      expect(pack.offeredIdTypes, <String>[
        'national_id',
        'passport',
        'drivers_licence',
        'resident_id',
        'refugee_id',
      ]);
      expect(await form('bvn', '12345678901', photo: 'front.jpg'), _wrongKind);
    });

    test('no number is refused for its length', () async {
      for (final number in <String>['1', '1 1986 8 0000000 0 25', 'A' * 200]) {
        expect(
          await form('national_id', number, photo: 'front.jpg'),
          'inReview / inReview',
          reason: number,
        );
      }
      for (final none in <String>['', ' - ', 'A' * 201, '12#4']) {
        expect(
          await form('national_id', none, photo: 'front.jpg'),
          _wrongNumber,
          reason: none,
        );
      }
      // The rule is the one of the country the ID is from.
      expect(
        await form('passport', 'R12', photo: 'front.jpg', country: 'RW'),
        'inReview / inReview',
      );
      expect(
        await form('passport', 'R13', photo: 'front.jpg', country: 'UG'),
        _wrongNumber,
      );
    });

    test('its three cards are one register of numbers', () async {
      await form('resident_id', '1199800000000001', photo: 'front.jpg');
      become('user-kofi', country: 'RW');
      for (final card in <String>['national_id', 'refugee_id', 'resident_id']) {
        expect(
          await form(card, '1199800000000001', photo: 'front.jpg'),
          ErrorCodes.identityAlreadyRegistered,
        );
      }
      // The same digits on another kind of document are another document.
      expect(
        await form('passport', '1199800000000001', photo: 'front.jpg'),
        'inReview / inReview',
      );

      become('user-chidi', country: 'RW');
      // Its holder may say which of the three it is, until it is approved.
      expect(
        await form('refugee_id', '1199800000000001', photo: 'second.jpg'),
        'inReview / inReview',
      );
      approve(_number);
      expect(
        await form('national_id', '1199800000000001', photo: 'front.jpg'),
        ErrorCodes.kycStepInvalid,
      );
    });
  });

  group('the review', () {
    test('comes for both halves together', () {
      fakeAsync((time) {
        behavior.kycReviewDelay = const Duration(seconds: 4);
        unawaited(form('nin', _nin(1), photo: 'front.jpg'));
        time.elapse(const Duration(seconds: 3));
        expect(onFile(), 'nin 18600000001; inReview x1; inReview x1 front.jpg');
        time.elapse(const Duration(seconds: 2));
        expect(onFile(), 'nin 18600000001; verified x1; verified x1 front.jpg');
        expect(step(_number).idType, 'nin');
        expect(state().stage, IdStage.verified);
      });
    });

    test('never of a number whose photo is not there', () {
      fakeAsync((time) {
        behavior.kycReviewDelay = const Duration(seconds: 4);
        unawaited(oldNumber('nin', _nin(1)));
        time.elapse(const Duration(minutes: 1));
        expect(step(_number).status, KycStepStatus.inProgress);
        expect(
          () => approve(_number),
          throwsA(
            isA<AppError>().having(
              (AppError e) => e.code,
              'code',
              ErrorCodes.kycIncomplete,
            ),
          ),
        );
        unawaited(photoAlone('front.jpg'));
        time.elapse(const Duration(minutes: 1));
        expect(state().stage, IdStage.verified);
      });
    });

    test('is about the person who sent it, also after somebody else '
        'signed in', () {
      fakeAsync((time) {
        behavior.kycReviewDelay = const Duration(seconds: 4);
        unawaited(form('nin', _nin(1), photo: 'front.jpg'));
        time.elapse(const Duration(seconds: 1));
        become('user-kofi');
        unawaited(form('nin', _nin(2), photo: 'front.jpg'));
        time.elapse(const Duration(seconds: 5));
        expect(state().stage, IdStage.verified);
        become('user-chidi');
        expect(state().stage, IdStage.verified);
      });
    });

    test('a decision reaches a page that is open', () async {
      final stages = <IdStage>[];
      final open = kyc
          .watchKycProfile()
          .map((ProviderKycProfile p) => p.idState(null)!.stage)
          .listen(stages.add);
      addTearDown(open.cancel);
      await form('nin', _nin(1), photo: 'front.jpg');
      refuse(_photo);
      await pumpEventQueue();
      expect(stages, contains(IdStage.waiting));
      expect(stages.last, IdStage.photoRefused);
    });
  });

  group("the account's standing", () {
    /// Somebody whose country asks for an ID and nothing else.
    void idOnly({KycStepStatus status = KycStepStatus.notStarted}) {
      final me = behavior.currentUserId;
      db.kycProfiles[me] = ProviderKycProfile(
        userId: me,
        kind: ProviderKind.individual,
        serviceCategoryIds: const <String>[],
        serviceAreaIds: const <String>[],
        overallStatus: status,
        steps: <KycStep>[
          KycStep(kind: _number, status: status, attemptCount: 0),
          KycStep(kind: _photo, status: status, attemptCount: 0),
        ],
      );
    }

    VerificationStatus standing() =>
        db.users[behavior.currentUserId]!.providerVerification;

    test('follows what an officer decides', () async {
      idOnly();
      await form('nin', _nin(1), photo: 'front.jpg');
      // The person has not said that they are ready.
      expect(standing(), VerificationStatus.unverified);
      approve(_number);
      expect(standing(), VerificationStatus.inReview);
      approve(_photo);
      expect(standing(), VerificationStatus.verified);
      expect(profile().overallStatus, KycStepStatus.verified);
    });

    test('an approval that is taken back asks for the number again', () async {
      idOnly();
      await form('nin', _nin(1), photo: 'front.jpg');
      approve(_number);
      approve(_photo);
      refuse(_number);
      expect(standing(), VerificationStatus.rejected);
      expect(profile().overallStatus, KycStepStatus.rejected);
      expect(state().stage, IdStage.numberRefused);

      // The one that is sent ends that at once.
      expect(await form('nin', _nin(1)), 'inReview / verified');
      expect(standing(), VerificationStatus.inReview);
      expect(profile().overallStatus, KycStepStatus.inReview);
    });

    test('one that ran out is sent whole', () async {
      idOnly();
      await form('nin', _nin(1), photo: 'front.jpg');
      approve(_number);
      approve(_photo);
      decide(_number, KycStepStatus.expired);
      expect(standing(), VerificationStatus.expired);
      expect(profile().overallStatus, KycStepStatus.expired);
      expect(
        (state().stage, state().sending, state().idType),
        (IdStage.expired, IdSending.numberAndPhoto, 'nin'),
      );
      expect(
        await form('nin', _nin(1), photo: 'second.jpg'),
        'inReview / inReview',
      );
      expect(standing(), VerificationStatus.inReview);
    });
  });

  test('a pack that lets a kind go without a photo is believed', () async {
    // No server does that yet. The app must not need a new version then.
    db.countryPacks['NG'] = db.countryPacks['NG']!.copyWith(
      idTypeDetails: const <String, IdTypeDetails>{
        'nin': IdTypeDetails(needsPhoto: false),
      },
    );
    expect(await form('nin', _nin(1)), 'inReview / notStarted');
    expect(state().stage, IdStage.waiting);
    expect(await form('passport', 'A1234567'), _noPhoto);
    approve(_number);
    expect(state().stage, IdStage.verified);
  });

  /// `idStateOf` tells the screens which call sends what is missing. Here
  /// every state somebody can get into is sent on exactly as it says.
  group('what the app sends next is taken', () {
    const halves = <(KycStepStatus, String?)>[
      (KycStepStatus.notStarted, null),
      (KycStepStatus.inReview, null),
      (KycStepStatus.verified, null),
      (KycStepStatus.rejected, 'kycRejectMismatch'),
      // These two ask for a new photo, and the second for another ID.
      (KycStepStatus.rejected, 'kycRejectDocUnreadable'),
      (KycStepStatus.rejected, 'kycRejectDocExpired'),
      (KycStepStatus.expired, null),
    ];
    for (final (KycStepStatus number, String? numberReason) in halves) {
      for (final (KycStepStatus photo, String? photoReason) in halves) {
        // No officer approves a number without its photo.
        if (photo == KycStepStatus.notStarted &&
            number == KycStepStatus.verified) {
          continue;
        }
        Future<IdState> reach() async {
          start();
          if (number != KycStepStatus.notStarted) {
            await oldNumber('passport', 'A1234567');
          }
          if (photo != KycStepStatus.notStarted) await photoAlone('front.jpg');
          await kyc.getKycProfile();
          if (number != KycStepStatus.notStarted &&
              number != KycStepStatus.inReview) {
            decide(_number, number, reason: numberReason);
          }
          if (photo != KycStepStatus.notStarted &&
              photo != KycStepStatus.inReview) {
            decide(_photo, photo, reason: photoReason);
          }
          return state();
        }

        test('number ${numberReason ?? number.name}, '
            'photo ${photoReason ?? photo.name}', () async {
          final now = await reach();
          final idType = now.idType ?? 'passport';
          final sent = switch (now.sending) {
            IdSending.nothing => null,
            // The whole form is for the next ID too, which has a new number.
            IdSending.numberAndPhoto => await form(
              idType,
              'B7654321',
              photo: 'second.jpg',
            ),
            IdSending.numberOnly => await form(idType, 'A1234567'),
            IdSending.photoOnly => await photoAlone('second.jpg'),
          };
          if (sent != null) {
            expect(sent, isNot(startsWith('ERR_')));
            expect(state().sending, IdSending.nothing);
            expect(state().stage, IdStage.waiting);
          }

          // Where another ID is offered instead, that one is taken.
          if ((await reach()).anotherIdAllowed) {
            expect(
              await form('nin', _nin(1), photo: 'third.jpg'),
              'inReview / inReview',
            );
          }

          // And where somebody is sent to Help & support for their new number,
          // it is taken once staff have taken the approval back.
          if ((await reach()).newNumberNeedsStaff) {
            expect(
              await form('passport', 'B7654321', photo: 'third.jpg'),
              ErrorCodes.kycStepInvalid,
            );
            decide(
              _number,
              KycStepStatus.rejected,
              reason: 'kycRejectDocExpired',
            );
            expect(state().sending, IdSending.numberAndPhoto);
            expect(
              await form('passport', 'B7654321', photo: 'third.jpg'),
              'inReview / inReview',
            );
          }
        });
      }
    }
  });
}
