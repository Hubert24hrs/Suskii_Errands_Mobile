import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/sent_identity.dart';

/// Which key an ID goes out with. What becomes of it on the server, and of the
/// form, is in `test/features/provider_id_sending_test.dart`.
void main() {
  const network = AppError(ErrorCodes.network);
  const used = AppError(ErrorCodes.idempotencyKeyReused);
  const wrongNumber = AppError(
    ErrorCodes.invalidArgument,
    details: 'id_number',
  );
  const right = IdentityInput(
    idType: 'nin',
    idNumber: '12345678901',
    photoPath: 'user-ada/1.jpg',
  );
  const wrong = IdentityInput(
    idType: 'nin',
    idNumber: '12345678902',
    photoPath: 'user-ada/1.jpg',
  );

  late _Server server;
  late IdempotencyKeys keys;
  late bool over;
  setUp(() {
    server = _Server();
    keys = IdempotencyKeys();
    over = false;
  });

  /// How everything stands when the number was sent so many times.
  ProviderKycProfile profile({
    String userId = 'user-ada',
    KycStepStatus number = KycStepStatus.notStarted,
    int attempts = 0,
  }) => ProviderKycProfile(
    userId: userId,
    kind: ProviderKind.individual,
    serviceCategoryIds: const <String>[],
    serviceAreaIds: const <String>[],
    overallStatus: KycStepStatus.inProgress,
    steps: <KycStep>[
      KycStep(
        kind: KycStepKind.governmentId,
        status: number,
        attemptCount: attempts,
      ),
      const KycStep(
        kind: KycStepKind.idDocumentCapture,
        status: KycStepStatus.inReview,
        attemptCount: 1,
      ),
    ],
  );

  /// One tap on the button of a form that was opened on [on].
  SentIdentity tap({ProviderKycProfile? on, bool Function()? isOver}) =>
      SentIdentity(
        kyc: server,
        keys: keys,
        openedOn: on ?? profile(),
        isOver: isOver ?? () => over,
      );

  /// Sends and answers how it failed, or null when it did not.
  Future<Object?> send(
    Object input, {
    SentIdentity? by,
    ProviderKycProfile? on,
  }) async {
    try {
      await (by ?? tap(on: on)).deliver(input);
      return null;
    } on AppError catch (error) {
      return error;
    }
  }

  int differentKeys() => server.keys.toSet().length;

  test('forms without an answer share one key, until the server has written '
      'one of them', () async {
    server.says.addAll(<Object?>[network, network, network, network]);
    expect(await send(wrong), network);
    // Put right, in the same form or in one that was opened again.
    expect(await send(right), network);
    expect(server.keys, hasLength(4));
    expect(differentKeys(), 1);

    expect(await send(right), isNull);
    expect(server.keys, hasLength(5));
    expect(differentKeys(), 1);
    expect(keys.pending, isEmpty);

    expect(await send(wrong), isNull);
    expect(differentKeys(), 2);
  });

  test('the whole form and the photo alone share it', () async {
    server.says.addAll(<Object?>[network, network]);
    await send(const IdPhotoInput(uploadRef: 'user-ada/1.jpg'));
    await send(right);
    expect(server.keys, hasLength(3));
    expect(differentKeys(), 1);
  });

  for (final code in <String>[
    ErrorCodes.invalidArgument,
    ErrorCodes.kycStepInvalid,
    ErrorCodes.identityAlreadyRegistered,
    ErrorCodes.rateLimited,
  ]) {
    test('$code is said once and leaves the key as it is', () async {
      final refusal = AppError(code);
      server.says.addAll(<Object?>[network, network, refusal]);
      await send(wrong);
      // It says nothing about the form before, which may still arrive.
      expect(await send(right), refusal);
      expect(server.keys, hasLength(3));
      await send(right);
      expect(differentKeys(), 1);
    });
  }

  group('a key that is used', () {
    test('means that a form before is on file, and this one follows under a '
        'new one', () async {
      server.says.addAll(<Object?>[network, network, used]);
      await send(wrong);
      final sent = tap();
      expect(await send(right, by: sent), isNull);
      expect(sent.earlierGotThere, isTrue);
      expect(differentKeys(), 2);
      expect(server.keys[3], isNot(server.keys[2]));
      expect(server.sent.last, right);
    });

    test('is told apart from a form that got through at once', () async {
      final sent = tap();
      expect(await send(right, by: sent), isNull);
      expect(sent.earlierGotThere, isFalse);
    });

    test('and no answer then: the third form goes out with the key of the '
        'second, whatever the list says by now', () async {
      server.says.addAll(<Object?>[
        network, network, // the first
        used, network, network, // the second
      ]);
      await send(wrong);
      await send(right);
      expect(differentKeys(), 2);
      // The first is on file, and its form was opened again on that.
      await send(
        wrong,
        on: profile(number: KycStepStatus.inReview, attempts: 1),
      );
      expect(server.keys, hasLength(6));
      expect(server.keys.last, server.keys[3]);
      expect(differentKeys(), 2);
    });

    test('and then a refusal: the new key stays for the next try, and the '
        'form before is on file', () async {
      server.says.addAll(<Object?>[network, network, used, wrongNumber]);
      await send(right);
      final sent = tap();
      expect(await send(wrong, by: sent), wrongNumber);
      expect(sent.earlierGotThere, isTrue);
      await send(right);
      expect(server.keys[4], server.keys[3]);
      expect(differentKeys(), 2);
    });

    test(
      'twice in one tap is an error, and nobody goes round for ever',
      () async {
        server.says.addAll(<Object?>[used, used]);
        expect(await send(right), used);
        expect(server.keys, hasLength(2));
      },
    );
  });

  test('somebody else has a key of their own', () async {
    server.says.addAll(<Object?>[network, network]);
    await send(right);
    await send(right, on: profile(userId: 'user-chidi'));
    expect(differentKeys(), 2);
  });

  // Under the key from before, the server repeats what it said to the same
  // form and writes nothing.
  group('a number that was refused', () {
    const refused = KycStepStatus.rejected;
    const alone = IdentityInput(idType: 'nin', idNumber: '12345678901');

    test('since it got there in silence, and is sent again as it is: once '
        'more, under a new key', () async {
      final known = profile(number: refused, attempts: 2);
      server.stands.addAll(<ProviderKycProfile>[
        known,
        profile(number: KycStepStatus.inReview, attempts: 3),
      ]);
      final sent = tap(on: known);
      final answer = await sent.deliver(alone);
      expect(answer.steps.first.attemptCount, 3);
      expect(sent.earlierGotThere, isTrue);
      expect(server.keys, hasLength(2));
      expect(differentKeys(), 2);
    });

    test('is not sent a third time', () async {
      final known = profile(number: refused, attempts: 2);
      server.stands.addAll(<ProviderKycProfile>[known, known, known]);
      await send(alone, on: known);
      expect(server.keys, hasLength(2));
    });

    test('while its form was still open: the person reads why', () async {
      server.stands.add(profile(number: refused, attempts: 2));
      final sent = tap(on: profile(number: refused, attempts: 1));
      final answer = await sent.deliver(alone);
      expect(answer.steps.first.status, refused);
      expect(server.keys, hasLength(1));
      expect(sent.earlierGotThere, isFalse);
    });

    test('while its photo was on the way: the photo is not sent '
        'twice', () async {
      server.stands.add(profile(number: refused, attempts: 1));
      await send(
        const IdPhotoInput(uploadRef: 'user-ada/1.jpg'),
        on: profile(number: KycStepStatus.inReview, attempts: 1),
      );
      expect(server.keys, hasLength(1));
    });

    test('is not sent again after signing out', () async {
      final known = profile(number: refused, attempts: 2);
      server.stands.add(known);
      final line = server.line = Completer<void>();
      final sending = send(alone, on: known);
      await pumpEventQueue();
      over = true;
      line.complete();
      expect(await sending, isNull);
      expect(server.keys, hasLength(1));
    });
  });

  group('signed out while it is on its way', () {
    for (final (String what, AppError error) in <(String, AppError)>[
      ('without an answer: it is not asked for again', network),
      ('a key that is used: it is not sent again', used),
    ]) {
      test(what, () async {
        server.says.add(error);
        final line = server.line = Completer<void>();
        final sending = send(right);
        await pumpEventQueue();
        over = true;
        line.complete();
        expect(await sending, error);
        expect(server.keys, hasLength(1));
      });
    }

    for (final (String what, AppError? answer) in <(String, AppError?)>[
      ('it arrived', null),
      ('its key is used', used),
    ]) {
      test('$what: the key of a form that was sent after signing in again '
          'stays', () async {
        server.says.add(answer);
        final line = server.line = Completer<void>();
        final before = send(right);
        await pumpEventQueue();
        over = true;
        keys.clear(); // what signing out does
        server
          ..line = null
          ..says.addAll(<Object?>[network, network]);
        await send(right, by: tap(isOver: () => false));
        line.complete();
        expect(await before, answer);
        await send(wrong, by: tap(isOver: () => false));
        expect(server.keys, hasLength(4));
        expect(server.keys.skip(1).toSet(), hasLength(1));
      });
    }
  });
}

/// A server that says what the test tells it to, call by call.
class _Server extends MockProviderKycRepository {
  _Server() : super(MockDatabase(), MockBehavior(latency: Duration.zero));

  /// The errors of the next calls, null for one that is taken. After those
  /// every call is taken.
  final List<Object?> says = <Object?>[];

  /// How everything stands after the next calls that are taken.
  final List<ProviderKycProfile> stands = <ProviderKycProfile>[];
  final List<String> keys = <String>[];
  final List<Object> sent = <Object>[];

  /// An answer waits for it, while there is one.
  Completer<void>? line;

  Future<ProviderKycProfile> _take(Object input, String key) async {
    keys.add(key);
    sent.add(input);
    final error = says.isEmpty ? null : says.removeAt(0);
    await line?.future;
    if (error != null) throw error;
    return stands.isEmpty ? getKycProfile() : stands.removeAt(0);
  }

  @override
  Future<ProviderKycProfile> submitIdentity(
    IdentityInput input, {
    required String idempotencyKey,
  }) => _take(input, idempotencyKey);

  @override
  Future<ProviderKycProfile> submitStep(
    KycStepKind kind,
    Object input, {
    required String idempotencyKey,
  }) => _take(input, idempotencyKey);
}
