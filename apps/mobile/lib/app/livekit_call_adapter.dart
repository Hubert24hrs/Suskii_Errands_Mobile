import 'dart:async';

import 'package:clock/clock.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// The room a call connects to, behind an interface so the call logic can be
/// tested without WebRTC. [LiveKitCallRoom] is the real one.
abstract interface class CallRoom {
  Future<void> connect(String url, String token);
  Future<void> setMicrophoneEnabled({required bool enabled});
  Future<void> disconnect();
  int get remoteCount;

  /// The other person joined (`true`) or left (`false`).
  Stream<bool> get remote;

  /// The connection to the room was lost or closed.
  Stream<void> get disconnected;
}

class LiveKitCallRoom implements CallRoom {
  final lk.Room _room = lk.Room();
  late final lk.EventsListener<lk.RoomEvent> _listener = _room.createListener();
  final StreamController<bool> _remote = StreamController<bool>.broadcast();
  final StreamController<void> _disconnected =
      StreamController<void>.broadcast();

  @override
  Future<void> connect(String url, String token) async {
    _listener
      ..on<lk.ParticipantConnectedEvent>((_) => _remote.add(true))
      ..on<lk.ParticipantDisconnectedEvent>((_) => _remote.add(false))
      ..on<lk.RoomDisconnectedEvent>((_) => _disconnected.add(null));
    await _room.connect(url, token);
  }

  @override
  Future<void> setMicrophoneEnabled({required bool enabled}) async {
    await _room.localParticipant?.setMicrophoneEnabled(enabled);
  }

  @override
  Future<void> disconnect() async {
    try {
      // Without a connection the library waits ten seconds for its own goodbye
      // and throws. With one it waits as long for the server's, and the
      // microphone stays open meanwhile.
      if (_room.connectionState != lk.ConnectionState.disconnected) {
        await _room.disconnect().timeout(const Duration(seconds: 3));
      }
    } finally {
      await _listener.dispose();
      await _room.dispose();
      await _remote.close();
      await _disconnected.close();
    }
  }

  @override
  int get remoteCount => _room.remoteParticipants.length;

  @override
  Stream<bool> get remote => _remote.stream;

  @override
  Stream<void> get disconnected => _disconnected.stream;
}

/// Masked in-app calls over LiveKit Cloud. The `call-token` Edge Function runs
/// `start_call` as the caller (and `answer_call` when the other person is
/// already ringing them), so who is called, when calls are allowed and one call
/// per job are all decided by the database. This joins the room it returns
/// with the microphone on and nothing else. No recording exists anywhere.
class LiveKitCallAdapter implements CallAdapter {
  LiveKitCallAdapter({
    required Future<Map<String, dynamic>> Function(String, Map<String, Object?>)
    invoke,
    required Future<dynamic> Function(String, Map<String, Object?>) rpc,
    CallRoom Function()? room,
    this.ringTimeout = const Duration(seconds: 60),
  }) : _invoke = invoke,
       _rpc = rpc,
       _newRoom = room ?? LiveKitCallRoom.new;

  /// The real backend: the `call-token` function and `end_call`, as the user.
  factory LiveKitCallAdapter.overGateway(SupabaseGateway gateway) =>
      LiveKitCallAdapter(invoke: gateway.invokeFunction, rpc: gateway.rpc);

  final Future<Map<String, dynamic>> Function(String, Map<String, Object?>)
  _invoke;
  final Future<dynamic> Function(String, Map<String, Object?>) _rpc;
  final CallRoom Function() _newRoom;

  /// The server marks an unanswered call missed after a minute; the caller's
  /// screen stops ringing at the same point instead of waiting alone.
  final Duration ringTimeout;

  final Map<String, _LiveCall> _calls = <String, _LiveCall>{};

  /// The key the server is asked with, and since when, by the key the screen
  /// holds. A screen holds one for as long as it is open, and the server
  /// answers a key with the call it made for it, over or not: Retry after a
  /// failed connection showed "Ringing" and rang nobody (B8).
  final Map<String, ({String key, DateTime since})> _asked =
      <String, ({String key, DateTime since})>{};

  String _keyFor(String held) {
    final asked = _asked[held];
    final now = clock.now();
    // After a minute the server has marked that call missed.
    if (asked != null && now.difference(asked.since) < ringTimeout) {
      return asked.key;
    }
    final key = asked == null ? held : newIdempotencyKey();
    _asked[held] = (key: key, since: now);
    return key;
  }

  /// Whether [error] says the phone gave no microphone. Android answers with
  /// plain text naming the browser call it stands for.
  static bool _noMicrophone(Object error) =>
      error is lk.TrackCreateException || '$error'.contains('getUserMedia');

  @override
  Future<CallSession> startCall(
    String jobId, {
    required String idempotencyKey,
  }) async {
    final key = _keyFor(idempotencyKey);
    final answer = await _invoke('call-token', <String, Object?>{
      'request_id': jobId,
      'idempotency_key': key,
    });
    final callId = answer['call_id'] as String;
    final room = _newRoom();
    final call = _LiveCall(callId, key, room);
    _calls[callId] = call;

    call.subscriptions
      ..add(
        room.remote.listen((joined) {
          if (joined) {
            call.ring?.cancel();
            call.emit(CallState.active);
          } else if (room.remoteCount == 0) {
            // The other person hung up or dropped: the call is over for both.
            unawaited(endCall(callId));
          }
        }),
      )
      ..add(
        room.disconnected.listen((_) {
          // Until the room is joined this only says that one server refused,
          // and the library may be trying the next. If none takes the call,
          // connect throws.
          if (call.joined) unawaited(endCall(callId));
        }),
      );

    try {
      await room.connect(answer['url'] as String, answer['token'] as String);
      call.joined = true;
      try {
        await room.setMicrophoneEnabled(enabled: true);
      } on Object catch (error) {
        // Said as "something went wrong", nobody found the way out. The same
        // step also publishes the sound, and a weak network is no reason to
        // send somebody to the phone's settings.
        if (!_noMicrophone(error)) rethrow;
        throw const AppError(ErrorCodes.microphoneUnavailable);
      }
    } on Object {
      await _finish(call, failed: true);
      // The caller's next attempt has to be a call of its own. Whoever was
      // answering keeps the key: it leads back to the room where the caller
      // waits, and a new one would ring them instead.
      if (answer['is_caller'] == true) {
        _asked[idempotencyKey] = (key: newIdempotencyKey(), since: clock.now());
      }
      rethrow;
    }
    if (room.remoteCount > 0) {
      call.emit(CallState.active);
    } else {
      call.emit(CallState.ringing);
      call.ring = Timer(ringTimeout, () => unawaited(endCall(callId)));
    }
    return CallSession(
      sessionId: callId,
      jobId: jobId,
      expiresAt: DateTime.parse(answer['expires_at'] as String),
    );
  }

  @override
  Stream<CallEvent> events(String sessionId) =>
      _calls[sessionId]?.events.stream ??
      Stream<CallEvent>.value(const CallEvent(state: CallState.ended));

  @override
  Future<void> setMuted(String sessionId, {required bool muted}) async {
    await _calls[sessionId]?.room.setMicrophoneEnabled(enabled: !muted);
  }

  @override
  Future<void> endCall(String sessionId) async {
    final call = _calls[sessionId];
    if (call == null) return;
    await _finish(call);
  }

  Future<void> _finish(_LiveCall call, {bool failed = false}) async {
    if (call.finished) return;
    call.finished = true;
    _calls.remove(call.id);
    call.ring?.cancel();
    for (final s in call.subscriptions) {
      await s.cancel();
    }
    try {
      await _rpc('end_call', <String, Object?>{
        'p_idempotency_key': '${call.key}:end',
        'p_call_id': call.id,
        if (failed) 'p_failed': true,
      });
    } on Object {
      // Already ended by the other side or by the ring timeout: nothing to undo.
    }
    try {
      await call.room.disconnect();
    } on Object {
      // The room is gone either way.
    }
    call.emit(failed ? CallState.failed : CallState.ended);
    // Not awaited: a single-subscription stream nobody listens to never finishes closing.
    unawaited(call.events.close());
  }
}

class _LiveCall {
  _LiveCall(this.id, this.key, this.room);

  final String id;
  final String key;
  final CallRoom room;

  /// Single-subscription, so the first state is held until the screen listens.
  final StreamController<CallEvent> events = StreamController<CallEvent>();
  final List<StreamSubscription<Object?>> subscriptions =
      <StreamSubscription<Object?>>[];
  Timer? ring;
  bool joined = false;
  bool finished = false;

  void emit(CallState state) {
    if (!events.isClosed) events.add(CallEvent(state: state));
  }
}
