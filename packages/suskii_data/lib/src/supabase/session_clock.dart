import 'dart:async';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show parseHttpDate;
import 'package:supabase/supabase.dart';

/// Keeps a sign-in working on a device whose clock is wrong.
///
/// GoTrue holds the end of a session's token, which is the server's time,
/// against the device's own clock. A phone in the wrong time zone, set right
/// by hand, runs an hour ahead, and there every new token looks run out: each
/// request renews it first, each renewal reads the profile, and that renews
/// again, until the server has had enough and the person is signed out (seen
/// in production on 2026-12-27). On a phone that runs behind, a token that has
/// run out looks good, and every request is refused.
///
/// The server's answers carry its time. [client] reads it, and [follow] puts
/// the end of the session in use into the device's own time. Where the clock
/// is right nothing is changed.
///
/// supabase_flutter 3 counts from the moment a token arrived. This goes when
/// the app moves to it.
class SessionClock {
  SessionClock([http.Client? inner]) {
    client = _ServerTimeClient(inner ?? http.Client(), _heard);
  }

  /// GoTrue renews a token half a minute early, which covers this much.
  static const Duration tolerance = Duration(seconds: 30);

  /// For `Supabase.initialize(httpClient:)`.
  late final http.Client client;

  /// How far this device runs ahead of the server; negative when behind.
  Duration get ahead => _ahead;
  Duration _ahead = Duration.zero;

  GoTrueClient? _auth;
  StreamSubscription<AuthState>? _events;

  /// Call it before anything else listens to [auth], so that whoever hears of
  /// a new session finds its end already right.
  void follow(GoTrueClient auth) {
    unawaited(_events?.cancel());
    _auth = auth;
    _events = auth.onAuthStateChange.listen(
      (_) => _correct(),
      // A failed renewal is for the app's own listener.
      onError: (Object _) {},
    );
    _correct();
  }

  /// For when the app comes back into view: the clock may have been put right
  /// meanwhile. A phone that still runs ahead renews once and learns so again
  /// from the answer. Going on with a token that has run out would have the
  /// first tap refused.
  void forget() {
    if (_ahead <= Duration.zero) return;
    _ahead = Duration.zero;
    _correct();
  }

  Future<void> dispose() async => _events?.cancel();

  void _heard(DateTime sent, DateTime received, DateTime server) {
    // The server wrote its time, in whole seconds, somewhere between the two.
    final least = sent.difference(server) - const Duration(seconds: 1);
    final most = received.difference(server);
    if (_ahead < least || _ahead > most) {
      // `least`, because a token believed to end a little early is renewed a
      // little early, and one believed to end late is refused.
      _ahead = least > tolerance || most < -tolerance ? least : Duration.zero;
    }
    // Every time: a session read back from storage replaces the one in use
    // without an event.
    _correct();
  }

  void _correct() {
    final session = _auth?.currentSession;
    // A copy works its end out from the token again.
    final end = session?.copyWith().expiresAt;
    if (end != null) session!.expiresAt = end + _ahead.inSeconds;
  }
}

class _ServerTimeClient extends http.BaseClient {
  _ServerTimeClient(this._inner, this._heard);

  final http.Client _inner;
  final void Function(DateTime sent, DateTime received, DateTime server) _heard;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final sent = clock.now();
    final response = await _inner.send(request);
    final date = response.headers['date'];
    // A file may come out of a cache, with the time it was put there.
    if (date != null && !request.url.path.startsWith('/storage/')) {
      try {
        _heard(sent, clock.now(), parseHttpDate(date));
      } on FormatException {
        // An answer without a time that can be read says nothing.
      }
    }
    return response;
  }

  @override
  void close() => _inner.close();
}
