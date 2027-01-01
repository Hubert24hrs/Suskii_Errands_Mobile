import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Every pair of statuses of the number and the photo: the stage, what is
/// sent next (`all` the whole form, `number` without a photo, `photo` alone,
/// `-` nothing), what happens to the kind of ID, and `another` where the
/// person may take another ID instead.
///
/// The last columns say it for a number step with a kind of ID on file and,
/// where that is something else, for one without.
///
/// A number that is refused here did not match, and a photo could not be read.
/// Where the reason makes a difference, [_reasons] says it.
const String _table = '''
notStarted     | notStarted     | notStarted    all    ask           |
notStarted     | consentPending | notStarted    all    ask           |
notStarted     | inProgress     | notStarted    all    ask           |
notStarted     | inReview       | numberMissing number ask another   |
notStarted     | verified       | numberMissing number ask another   |
notStarted     | rejected       | photoRefused  all    ask           |
notStarted     | expired        | expired       all    ask           |

consentPending | notStarted     | notStarted    all    ask           |
consentPending | consentPending | notStarted    all    ask           |
consentPending | inProgress     | notStarted    all    ask           |
consentPending | inReview       | numberMissing number ask another   |
consentPending | verified       | numberMissing number ask another   |
consentPending | rejected       | photoRefused  all    ask           |
consentPending | expired        | expired       all    ask           |

inProgress     | notStarted     | photoMissing  photo  fixed another | notStarted    all    ask
inProgress     | consentPending | photoMissing  photo  fixed another | notStarted    all    ask
inProgress     | inProgress     | photoMissing  photo  fixed another | notStarted    all    ask
inProgress     | inReview       | photoMissing  photo  fixed another | numberMissing number ask another
inProgress     | verified       | photoMissing  photo  fixed another | numberMissing number ask another
inProgress     | rejected       | photoRefused  photo  fixed another | photoRefused  all    ask
inProgress     | expired        | expired       all    known         | expired       all    ask

inReview       | notStarted     | photoMissing  photo  fixed another |
inReview       | consentPending | photoMissing  photo  fixed another |
inReview       | inProgress     | photoMissing  photo  fixed another |
inReview       | inReview       | waiting       -      fixed         |
inReview       | verified       | waiting       -      fixed         |
inReview       | rejected       | photoRefused  photo  fixed another |
inReview       | expired        | expired       all    known         | expired       all    ask

verified       | notStarted     | photoMissing  photo  fixed         |
verified       | consentPending | photoMissing  photo  fixed         |
verified       | inProgress     | photoMissing  photo  fixed         |
verified       | inReview       | waiting       -      fixed         |
verified       | verified       | verified      -      fixed         |
verified       | rejected       | photoRefused  photo  fixed         |
verified       | expired        | expired       photo  fixed staff   |

rejected       | notStarted     | numberRefused all    ask           |
rejected       | consentPending | numberRefused all    ask           |
rejected       | inProgress     | numberRefused all    ask           |
rejected       | inReview       | numberRefused number ask another   |
rejected       | verified       | numberRefused number ask another   |
rejected       | rejected       | bothRefused   all    ask           |
rejected       | expired        | numberRefused all    ask           |

expired        | notStarted     | expired       all    known         | expired       all    ask
expired        | consentPending | expired       all    known         | expired       all    ask
expired        | inProgress     | expired       all    known         | expired       all    ask
expired        | inReview       | expired       all    known         | expired       all    ask
expired        | verified       | expired       all    known         | expired       all    ask
expired        | rejected       | expired       all    known         | expired       all    ask
expired        | expired        | expired       all    known         | expired       all    ask
''';

/// Where the reason an officer gave decides what is sent next: for which half,
/// the reason, the number and the photo, and then as in [_table].
///
/// "Upload a clearer photo" and "Upload a current one" need a place for that
/// photo, and an ID that has run out is followed by another one. `staff` is
/// where that one cannot come in with a number of its own.
const String _reasons = '''
number | kycRejectMismatch      | rejected   | inReview | numberRefused number ask another
number | kycRejectOther         | rejected   | verified | numberRefused number ask another
number | kycRejectSomethingNew  | rejected   | inReview | numberRefused number ask another
number | kycRejectDocUnreadable | rejected   | inReview | numberRefused all    ask
number | kycRejectDocUnreadable | rejected   | verified | numberRefused all    ask
number | kycRejectDocExpired    | rejected   | inReview | numberRefused all    ask
number | kycRejectDocExpired    | rejected   | verified | numberRefused all    ask
number | kycRejectDocExpired    | rejected   | rejected | bothRefused   all    ask

photo  | kycRejectMismatch      | inProgress | rejected | photoRefused  photo  fixed another
photo  | kycRejectOther         | inReview   | rejected | photoRefused  photo  fixed another
photo  | kycRejectDocUnreadable | inReview   | rejected | photoRefused  photo  fixed another
photo  | kycRejectDocUnreadable | verified   | rejected | photoRefused  photo  fixed
photo  | kycRejectDocExpired    | inProgress | rejected | photoRefused  all    known
photo  | kycRejectDocExpired    | inReview   | rejected | photoRefused  all    known
photo  | kycRejectDocExpired    | verified   | rejected | photoRefused  photo  fixed staff
photo  | kycRejectDocExpired    | notStarted | rejected | photoRefused  all    ask
photo  | kycRejectDocExpired    | rejected   | rejected | bothRefused   all    ask
''';

KycStep _step(
  KycStepKind kind,
  KycStepStatus status, {
  String? idType,
  String? reason,
}) => KycStep(
  kind: kind,
  status: status,
  attemptCount: status == KycStepStatus.notStarted ? 0 : 1,
  // On every status, so that a reason that is shown for a half that was
  // not refused would be seen.
  rejectionReasonKey:
      reason ??
      (kind == KycStepKind.governmentId
          ? 'kycRejectMismatch'
          : 'kycRejectDocUnreadable'),
  idType: idType,
);

KycStep _number(KycStepStatus status, {String? idType, String? reason}) =>
    _step(KycStepKind.governmentId, status, idType: idType, reason: reason);

KycStep _photo(KycStepStatus status, {String? reason}) =>
    _step(KycStepKind.idDocumentCapture, status, reason: reason);

/// One state in the words of the table.
String _told(IdState state) => <String>[
  state.stage.name,
  switch (state.sending) {
    IdSending.nothing => '-',
    IdSending.numberAndPhoto => 'all',
    IdSending.numberOnly => 'number',
    IdSending.photoOnly => 'photo',
  },
  state.kindRule.name,
  if (state.anotherIdAllowed) 'another',
  if (state.newNumberNeedsStaff) 'staff',
].join(' ');

String _words(String cell) => cell.trim().split(RegExp(' +')).join(' ');

void main() {
  final rows = <(KycStepStatus, KycStepStatus), (String, String)>{
    for (final line in _table.split('\n'))
      if (line.trim().isNotEmpty)
        if (line.split('|') case [
          final number,
          final photo,
          final withKind,
          final withoutKind,
        ])
          (
            KycStepStatus.values.byName(number.trim()),
            KycStepStatus.values.byName(photo.trim()),
          ): (
            _words(withKind),
            _words(withoutKind.trim().isEmpty ? withKind : withoutKind),
          ),
  };

  test('the table has every pair of the two statuses', () {
    expect(rows.keys.toSet(), <(KycStepStatus, KycStepStatus)>{
      for (final number in KycStepStatus.values)
        for (final photo in KycStepStatus.values) (number, photo),
    });
  });

  for (final MapEntry(key: (number, photo), value: (withKind, withoutKind))
      in rows.entries) {
    test('number ${number.name}, photo ${photo.name}', () {
      for (final (idType, expected) in <(String?, String)>[
        ('bvn', withKind),
        (null, withoutKind),
      ]) {
        final state = idStateOf(
          number: _number(number, idType: idType),
          photo: _photo(photo),
        );
        expect(_told(state), expected, reason: 'kind on file: $idType');
        // The kind is named whenever the person does not have to choose it.
        expect(
          state.idType,
          state.kindRule == IdKindRule.ask ? null : idType,
          reason: 'kind on file: $idType',
        );
        // A reason belongs to a half that was refused, and to no other.
        expect(
          (state.numberReasonKey, state.photoReasonKey),
          (
            number == KycStepStatus.rejected ? 'kycRejectMismatch' : null,
            photo == KycStepStatus.rejected ? 'kycRejectDocUnreadable' : null,
          ),
        );
      }
    });
  }

  for (final line in _reasons.split('\n')) {
    if (line.split('|') case [
      final half,
      final why,
      final number,
      final photo,
      final expected,
    ]) {
      final numberStatus = KycStepStatus.values.byName(number.trim());
      test('${_words(line)}', () {
        final state = idStateOf(
          number: _number(
            numberStatus,
            // The server forgets the kind together with a number it refuses.
            idType: switch (numberStatus) {
              KycStepStatus.notStarted || KycStepStatus.rejected => null,
              _ => 'passport',
            },
            reason: half.trim() == 'number' ? why.trim() : null,
          ),
          photo: _photo(
            KycStepStatus.values.byName(photo.trim()),
            reason: half.trim() == 'photo' ? why.trim() : null,
          ),
        );
        expect(_told(state), _words(expected));
        expect(
          state.idType,
          state.kindRule == IdKindRule.ask ? null : 'passport',
        );
      });
    }
  }

  test('the reason of an earlier refusal decides nothing', () {
    final state = idStateOf(
      number: _number(
        KycStepStatus.inReview,
        idType: 'nin',
        reason: 'kycRejectDocExpired',
      ),
      photo: _photo(KycStepStatus.verified, reason: 'kycRejectDocExpired'),
    );
    expect(_told(state), 'waiting - fixed');
  });

  test('what is sent next is always something the server takes', () {
    for (final number in KycStepStatus.values) {
      for (final photo in KycStepStatus.values) {
        for (final idType in <String?>['nin', null]) {
          for (final why in <String>[
            'kycRejectMismatch',
            'kycRejectDocUnreadable',
            'kycRejectDocExpired',
          ]) {
            final state = idStateOf(
              number: _number(number, idType: idType, reason: why),
              photo: _photo(photo, reason: why),
            );
            final reason = '${number.name}, ${photo.name}, $idType, $why';
            final photoStays =
                photo == KycStepStatus.inReview ||
                photo == KycStepStatus.verified;
            switch (state.sending) {
              // `submit_identity` without a photo wants a good one on file.
              case IdSending.numberOnly:
                expect(photoStays, isTrue, reason: reason);
                expect(number, isNot(KycStepStatus.verified), reason: reason);
              // A photo alone needs the number it belongs to.
              case IdSending.photoOnly:
                expect(number, isNot(KycStepStatus.rejected), reason: reason);
                expect(number, isNot(KycStepStatus.notStarted), reason: reason);
              // An approved number refuses every other one.
              case IdSending.numberAndPhoto:
                expect(number, isNot(KycStepStatus.verified), reason: reason);
              // Nobody is told to wait while a half is not there.
              case IdSending.nothing:
                expect(photoStays, isTrue, reason: reason);
            }
          }
        }
      }
    }
  });

  test('a step that is not listed was not started', () {
    expect(
      idStateOf(number: null, photo: null),
      idStateOf(
        number: _number(KycStepStatus.notStarted),
        photo: _photo(KycStepStatus.notStarted),
      ),
    );
    expect(
      idStateOf(number: null, photo: _photo(KycStepStatus.inReview)).stage,
      IdStage.numberMissing,
    );
    expect(
      idStateOf(
        number: _number(KycStepStatus.inProgress, idType: 'nin'),
        photo: null,
      ).stage,
      IdStage.photoMissing,
    );
  });

  group('a kind of ID that goes without a photo', () {
    IdState state(
      KycStepStatus number, {
      String? idType = 'nin',
      KycStepStatus photo = KycStepStatus.notStarted,
    }) => idStateOf(
      number: _number(number, idType: idType),
      photo: _photo(photo),
      photoNeeded: false,
    );

    test('the number decides alone', () {
      expect(_told(state(KycStepStatus.inProgress)), 'waiting - fixed');
      expect(_told(state(KycStepStatus.inReview)), 'waiting - fixed');
      expect(_told(state(KycStepStatus.verified)), 'verified - fixed');
      expect(_told(state(KycStepStatus.expired)), 'expired all known');
    });

    test('an old photo that was refused is no reason to send one', () {
      final refused = state(
        KycStepStatus.inReview,
        photo: KycStepStatus.rejected,
      );
      expect(_told(refused), 'waiting - fixed');
      expect(refused.photoReasonKey, isNull);
    });

    test('without a number on file nobody knows the kind', () {
      expect(
        _told(state(KycStepStatus.rejected, idType: null)),
        'numberRefused all ask',
      );
      expect(
        _told(state(KycStepStatus.notStarted, idType: null)),
        'notStarted all ask',
      );
    });
  });

  group('from the profile', () {
    ProviderKycProfile profile(List<KycStep> steps) => ProviderKycProfile(
      userId: 'user-1',
      kind: ProviderKind.individual,
      serviceCategoryIds: const <String>[],
      serviceAreaIds: const <String>[],
      steps: steps,
      overallStatus: KycStepStatus.inProgress,
    );

    test('the two halves are one thing where the country asks for both', () {
      final state = profile(<KycStep>[
        _step(KycStepKind.policeClearance, KycStepStatus.verified),
        _number(KycStepStatus.inProgress, idType: 'voters_card'),
        _photo(KycStepStatus.notStarted),
      ]).idState(null);
      expect(state?.stage, IdStage.photoMissing);
      expect(state?.idType, 'voters_card');
    });

    test('a country that asks for one half keeps what it has', () {
      expect(
        profile(<KycStep>[_number(KycStepStatus.inReview)]).idState(null),
        isNull,
      );
      // Filed before the country stopped asking for it.
      expect(
        profile(<KycStep>[
          _number(KycStepStatus.inReview, idType: 'nin'),
          _photo(KycStepStatus.verified).copyWith(isRequired: false),
        ]).idState(null),
        isNull,
      );
      expect(profile(const <KycStep>[]).idState(null), isNull);
    });

    test('the pack says whether the kind on file has a photo', () {
      const pack = CountryPack(
        countryCode: 'NG',
        status: CountryStatus.live,
        currencyCode: 'NGN',
        supportedLanguages: <String>['en'],
        defaultLanguage: 'en',
        launchCities: <String>[],
        emergencyNumbers: <EmergencyNumber>[],
        offerTtlSeconds: 600,
        maxNegotiationRounds: 5,
        idTypeDetails: <String, IdTypeDetails>{
          'nin': IdTypeDetails(needsPhoto: false),
        },
      );
      ProviderKycProfile sent(String idType) => profile(<KycStep>[
        _number(KycStepStatus.inProgress, idType: idType),
        _photo(KycStepStatus.notStarted),
      ]);
      expect(sent('nin').idState(pack)?.stage, IdStage.waiting);
      expect(sent('passport').idState(pack)?.stage, IdStage.photoMissing);
    });
  });

  group('what is sent next', () {
    final noon = DateTime.utc(2026, 12, 31, 12);

    KycStep sent(KycStep step, DateTime? at) => step.copyWith(submittedAt: at);

    ProviderKycProfile profile(
      List<KycStep> steps, {
      KycStepStatus overall = KycStepStatus.inProgress,
      DateTime? told,
    }) => ProviderKycProfile(
      userId: 'user-1',
      kind: ProviderKind.individual,
      serviceCategoryIds: const <String>[],
      serviceAreaIds: const <String>[],
      steps: steps,
      overallStatus: overall,
      submittedForReviewAt: told,
    );

    /// Both halves with staff, the photo a minute after the number.
    List<KycStep> bothSent() => <KycStep>[
      sent(_number(KycStepStatus.inReview, idType: 'nin'), noon),
      sent(
        _photo(KycStepStatus.inReview),
        noon.add(const Duration(minutes: 1)),
      ),
    ];

    test('the ID counts once, also when only its photo is missing', () {
      expect(
        profile(<KycStep>[
          _number(KycStepStatus.notStarted),
          _photo(KycStepStatus.notStarted),
        ]).nextToSend(null),
        KycStepKind.governmentId,
      );
      expect(
        profile(<KycStep>[
          _number(KycStepStatus.inProgress, idType: 'nin'),
          _photo(KycStepStatus.notStarted),
        ]).nextToSend(null),
        KycStepKind.governmentId,
      );
      expect(
        profile(<KycStep>[
          _number(KycStepStatus.verified, idType: 'nin'),
          _photo(KycStepStatus.rejected),
        ]).nextToSend(null),
        KycStepKind.governmentId,
      );
      expect(profile(bothSent()).nextToSend(null), isNull);
    });

    test('then the other steps in the order of the list', () {
      final steps = <KycStep>[
        ...bothSent(),
        _step(
          KycStepKind.credentials,
          KycStepStatus.notStarted,
        ).copyWith(isRequired: false),
        _step(KycStepKind.policeClearance, KycStepStatus.notStarted),
        _step(KycStepKind.address, KycStepStatus.rejected),
      ];
      expect(profile(steps).nextToSend(null), KycStepKind.policeClearance);
      expect(
        profile(<KycStep>[
          ...steps.take(3),
          _step(KycStepKind.policeClearance, KycStepStatus.inReview),
          _step(KycStepKind.address, KycStepStatus.rejected),
        ]).nextToSend(null),
        KycStepKind.address,
      );
    });

    test('a country that asks for one half counts the steps themselves', () {
      expect(
        profile(<KycStep>[_number(KycStepStatus.inProgress, idType: 'nin')])
            .nextToSend(null),
        isNull,
      );
      expect(
        profile(<KycStep>[_photo(KycStepStatus.expired)]).nextToSend(null),
        KycStepKind.idDocumentCapture,
      );
    });

    test('everything is there and the server has not been told', () {
      final sentAt = noon.add(const Duration(minutes: 1));
      expect(profile(bothSent()).needsHandOver(null), isTrue);
      expect(profile(bothSent()).lastSentAt, sentAt);
      // It was told of an earlier form, and one was sent again since.
      expect(profile(bothSent(), told: noon).needsHandOver(null), isTrue);
      expect(
        profile(
          bothSent(),
          told: sentAt.add(const Duration(seconds: 1)),
        ).needsHandOver(null),
        isFalse,
      );
      // In the same moment: it has everything.
      expect(profile(bothSent(), told: sentAt).needsHandOver(null), isFalse);
    });

    test('nothing to hand over while something is missing, before anything '
        'was sent, or for somebody verified', () {
      expect(
        profile(<KycStep>[bothSent().first, _photo(KycStepStatus.notStarted)])
            .needsHandOver(null),
        isFalse,
      );
      // A profile without times says nothing was sent.
      expect(
        profile(<KycStep>[
          _number(KycStepStatus.inReview, idType: 'nin'),
          _photo(KycStepStatus.inReview),
        ]).needsHandOver(null),
        isFalse,
      );
      expect(profile(const <KycStep>[]).needsHandOver(null), isFalse);
      expect(
        profile(
          bothSent(),
          overall: KycStepStatus.verified,
        ).needsHandOver(null),
        isFalse,
      );
    });

    test('what the country does not ask for does not count as sent', () {
      final optional = sent(
        _step(KycStepKind.credentials, KycStepStatus.inReview),
        noon.add(const Duration(days: 1)),
      ).copyWith(isRequired: false);
      expect(
        profile(<KycStep>[...bothSent(), optional]).lastSentAt,
        noon.add(const Duration(minutes: 1)),
      );
      expect(profile(<KycStep>[optional]).needsHandOver(null), isFalse);
    });
  });
}
