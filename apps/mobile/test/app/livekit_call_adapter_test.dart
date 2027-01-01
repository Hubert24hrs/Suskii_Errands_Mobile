import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' show TrackPublishException;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/livekit_call_adapter.dart';

class _FakeRoom implements CallRoom {
  _FakeRoom({
    this.alreadyThere = 0,
    this.failConnect = false,
    this.firstServerRefuses = false,
    this.microphoneError,
    this.publishError,
    this.onStep,
  });

  int alreadyThere;
  final bool failConnect;

  /// The library then says "disconnected" once and goes on to the next server.
  final bool firstServerRefuses;
  final Object? microphoneError;
  final Object? publishError;

  /// Hears the steps, so that a test can tell which came first.
  final void Function(String step)? onStep;

  /// Holds the phone's question open until the test answers it.
  Completer<void>? question;
  bool microphoneOpened = false;
  String? url;
  String? token;
  bool? microphone;
  bool disconnectedCalled = false;
  final StreamController<bool> remoteController =
      StreamController<bool>.broadcast();
  final StreamController<void> disconnectedController =
      StreamController<void>.broadcast();

  @override
  Future<void> openMicrophone() async {
    onStep?.call('microphone');
    await question?.future;
    final error = microphoneError;
    if (error != null) Error.throwWithStackTrace(error, StackTrace.current);
    microphoneOpened = true;
  }

  @override
  Future<void> connect(String url, String token) async {
    onStep?.call('connect');
    if (firstServerRefuses) {
      disconnectedController.add(null);
      await pumpEventQueue();
    }
    if (failConnect) throw StateError('no network');
    this.url = url;
    this.token = token;
  }

  @override
  Future<void> setMicrophoneEnabled({required bool enabled}) async {
    final error = publishError;
    if (error != null) Error.throwWithStackTrace(error, StackTrace.current);
    microphone = enabled;
  }

  @override
  Future<void> disconnect() async => disconnectedCalled = true;

  @override
  int get remoteCount => alreadyThere;

  @override
  Stream<bool> get remote => remoteController.stream;

  @override
  Stream<void> get disconnected => disconnectedController.stream;
}

void main() {
  const job = '0f0f0f0f-0000-4000-8000-000000000001';
  late List<String> calls;
  late List<Map<String, Object?>> rpcArgs;
  late _FakeRoom room;

  LiveKitCallAdapter adapter({Duration ring = const Duration(seconds: 60)}) =>
      LiveKitCallAdapter(
        invoke: (name, body) async {
          calls.add(name);
          expect(body['request_id'], job);
          return <String, dynamic>{
            'url': 'wss://suskii.livekit.cloud',
            'token': 'tok',
            'expires_at': '2026-10-26T06:10:00Z',
            'call_id': 'call-1',
          };
        },
        rpc: (name, args) async {
          calls.add(name);
          rpcArgs.add(args);
          return 'ended';
        },
        room: () => room,
        ringTimeout: ring,
      );

  setUp(() {
    calls = <String>[];
    rpcArgs = <Map<String, Object?>>[];
    room = _FakeRoom();
  });

  test(
    'the caller joins the room the server chose, microphone on, ringing',
    () async {
      final a = adapter();
      final session = await a.startCall(
        job,
        idempotencyKey: 'key-call-0000001',
      );
      expect(session.sessionId, 'call-1');
      expect(room.url, 'wss://suskii.livekit.cloud');
      expect(room.token, 'tok');
      expect(room.microphone, isTrue);
      final states = <CallState>[];
      final sub = a
          .events(session.sessionId)
          .listen((e) => states.add(e.state));
      await pumpEventQueue();
      expect(states, <CallState>[CallState.ringing]);
      room.remoteController.add(true);
      await pumpEventQueue();
      expect(states.last, CallState.active);
      await sub.cancel();
    },
  );

  test(
    'the person being rung is active at once, the caller already there',
    () async {
      room = _FakeRoom(alreadyThere: 1);
      final a = adapter();
      final session = await a.startCall(
        job,
        idempotencyKey: 'key-call-0000002',
      );
      expect((await a.events(session.sessionId).first).state, CallState.active);
    },
  );

  test('ending hangs up on the server with a key of its own, once', () async {
    final a = adapter();
    final session = await a.startCall(job, idempotencyKey: 'key-call-0000003');
    await a.endCall(session.sessionId);
    await a.endCall(session.sessionId);
    expect(calls.where((c) => c == 'end_call').length, 1);
    expect(rpcArgs.single['p_idempotency_key'], 'key-call-0000003:end');
    expect(room.disconnectedCalled, isTrue);
  });

  test('the other person leaving ends the call here too', () async {
    final a = adapter();
    final session = await a.startCall(job, idempotencyKey: 'key-call-0000004');
    final states = <CallState>[];
    a.events(session.sessionId).listen((e) => states.add(e.state));
    room.remoteController.add(true);
    room.alreadyThere = 0;
    room.remoteController.add(false);
    await pumpEventQueue();
    expect(states.last, CallState.ended);
    expect(calls, contains('end_call'));
  });

  test('nobody answering stops the ringing when the server gives up', () async {
    final a = adapter(ring: const Duration(milliseconds: 10));
    final session = await a.startCall(job, idempotencyKey: 'key-call-0000005');
    final states = <CallState>[];
    a.events(session.sessionId).listen((e) => states.add(e.state));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(states.last, CallState.ended);
  });

  test('a failed connection is reported failed and cleaned up', () async {
    room = _FakeRoom(failConnect: true);
    final a = adapter();
    await expectLater(
      a.startCall(job, idempotencyKey: 'key-call-0000006'),
      throwsStateError,
    );
    expect(rpcArgs.single['p_failed'], isTrue);
  });

  // Seen with the library itself: hung up as an ordinary call that ended, the
  // person being rung was told of a missed call while this phone was joining.
  test('the first server refusing is not the end of the call', () async {
    room = _FakeRoom(firstServerRefuses: true);
    final a = adapter();
    final session = await a.startCall(job, idempotencyKey: 'key-call-0000010');
    expect(rpcArgs, isEmpty);
    expect((await a.events(session.sessionId).first).state, CallState.ringing);

    // Once joined, the same words do mean that the call is over.
    room.disconnectedController.add(null);
    await pumpEventQueue();
    expect(rpcArgs.single.containsKey('p_failed'), isFalse);
  });

  test('when no server takes the call, it failed', () async {
    room = _FakeRoom(firstServerRefuses: true, failConnect: true);
    await expectLater(
      adapter().startCall(job, idempotencyKey: 'key-call-0000011'),
      throwsStateError,
    );
    expect(rpcArgs.single['p_failed'], isTrue);
  });

  // The phone's own question can stay open for minutes. The other person rang
  // meanwhile, and the server had closed the call before anybody could speak.
  test('nobody is rung before the phone has given its microphone', () async {
    room = _FakeRoom(onStep: (step) => calls.add(step))
      ..question = Completer<void>();
    final a = adapter();
    final starting = a.startCall(job, idempotencyKey: 'key-call-0000012');
    await pumpEventQueue();
    expect(calls, <String>['microphone']);

    room.question!.complete();
    await starting;
    expect(calls, <String>['microphone', 'call-token', 'connect']);
    expect(room.microphone, isTrue);
  });

  test('a phone that gives no microphone says so, and rings nobody', () async {
    // What flutter_webrtc throws on Android: text, and no exception class.
    room = _FakeRoom(
      microphoneError:
          'Unable to getUserMedia: getUserMedia(): DOMException, '
          'NotAllowedError',
    );
    await expectLater(
      adapter().startCall(job, idempotencyKey: 'key-call-0000007'),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          ErrorCodes.microphoneUnavailable,
        ),
      ),
    );
    expect(calls, isEmpty);
    expect(room.disconnectedCalled, isTrue);

    // Allowed meanwhile in the phone's settings: Retry is a call like any other.
    room = _FakeRoom();
    final a = adapter();
    final session = await a.startCall(job, idempotencyKey: 'key-call-0000007');
    expect((await a.events(session.sessionId).first).state, CallState.ringing);
  });

  test('a server that refuses the call leaves no microphone open', () async {
    final a = LiveKitCallAdapter(
      invoke: (name, body) async =>
          throw const AppError('ERR_CALL_WINDOW_CLOSED'),
      rpc: (name, args) async {
        rpcArgs.add(args);
        return 'ended';
      },
      room: () => room,
    );
    await expectLater(
      a.startCall(job, idempotencyKey: 'key-call-0000013'),
      throwsA(
        isA<AppError>().having((e) => e.code, 'code', 'ERR_CALL_WINDOW_CLOSED'),
      ),
    );
    expect(room.microphoneOpened, isTrue);
    expect(room.disconnectedCalled, isTrue);
    expect(rpcArgs, isEmpty);
  });

  test('a weak network is not blamed on the microphone', () async {
    room = _FakeRoom(publishError: TrackPublishException());
    await expectLater(
      adapter().startCall(job, idempotencyKey: 'key-call-0000008'),
      throwsA(isA<TrackPublishException>()),
    );
    expect(rpcArgs.single['p_failed'], isTrue);
    expect(room.disconnectedCalled, isTrue);
  });

  // The library waited ten seconds for a goodbye nobody could say, and threw:
  // "Call failed" came that much later, and the room was never closed.
  test('a room that never connected closes at once', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final never = LiveKitCallRoom();
    final done = expectLater(never.disconnected, emitsDone);
    await never.disconnect().timeout(const Duration(seconds: 2));
    await done;
  });

  // B8: the server answers a key with the call it first made for it, so a
  // Retry with the same key joined a room that was over and rang nobody.
  group('Retry', () {
    late List<Object?> keys;
    late bool isCaller;
    late bool answerLost;

    LiveKitCallAdapter retrying() => LiveKitCallAdapter(
      invoke: (name, body) async {
        keys.add(body['idempotency_key']);
        if (answerLost) throw const AppError(ErrorCodes.network);
        return <String, dynamic>{
          'url': 'wss://suskii.livekit.cloud',
          'token': 'tok',
          'expires_at': '2026-10-26T06:10:00Z',
          'call_id': 'call-${keys.length}',
          'is_caller': isCaller,
        };
      },
      rpc: (name, args) async => 'ended',
      room: () => room,
    );

    Future<void> attempt(LiveKitCallAdapter a) => expectLater(
      a.startCall(job, idempotencyKey: 'key-call-0000009'),
      throwsA(anything),
    );

    setUp(() {
      keys = <Object?>[];
      isCaller = true;
      answerLost = false;
      room = _FakeRoom(failConnect: true);
    });

    test('of a call that could not connect rings again', () async {
      final a = retrying();
      await attempt(a);
      room = _FakeRoom();
      final session = await a.startCall(
        job,
        idempotencyKey: 'key-call-0000009',
      );
      expect(keys.first, 'key-call-0000009');
      expect(keys.last, isNot(keys.first));
      expect(
        (await a.events(session.sessionId).first).state,
        CallState.ringing,
      );
    });

    test('by the person answering goes back to the same call', () async {
      isCaller = false;
      final a = retrying();
      await attempt(a);
      await attempt(a);
      expect(keys, <String>['key-call-0000009', 'key-call-0000009']);
    });

    test(
      'after a lost answer is the same call for as long as it rings',
      () async {
        answerLost = true;
        final a = retrying();
        final start = DateTime.utc(2026, 12, 22, 12);
        Future<void> after(int seconds) => withClock(
          Clock.fixed(start.add(Duration(seconds: seconds))),
          () => attempt(a),
        );
        await after(0);
        await after(30);
        await after(61);
        expect(keys[1], keys[0]);
        expect(keys[2], isNot(keys[0]));
      },
    );
  });

  test('mute turns the microphone off and back on', () async {
    final a = adapter();
    final session = await a.startCall(job, idempotencyKey: 'key-call-0000007');
    await a.setMuted(session.sessionId, muted: true);
    expect(room.microphone, isFalse);
    await a.setMuted(session.sessionId, muted: false);
    expect(room.microphone, isTrue);
  });
}
