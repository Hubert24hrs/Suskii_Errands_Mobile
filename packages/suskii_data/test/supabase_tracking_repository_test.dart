import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Answers `job_live_position` with [rows], or refuses while [down]; [phone]
/// is the provider's phone sending positions over the job's channel.
class _Gateway implements SupabaseGateway {
  List<Map<String, dynamic>> rows = <Map<String, dynamic>>[];
  bool down = false;
  int asked = 0;
  final StreamController<Map<String, dynamic>> phone =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    expect(function, 'job_live_position');
    expect(args, <String, Object?>{'p_request_id': 'job-1'});
    asked++;
    if (down) throw StateError('offline');
    return rows;
  }

  @override
  Stream<Map<String, dynamic>> broadcasts(String topic, String event) {
    expect((topic, event), ('job:job-1', 'provider.location'));
    return phone.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _row(double lat, double lng, int secondsAgo) =>
    <String, dynamic>{'lat': lat, 'lng': lng, 'seconds_ago': secondsAgo};

void main() {
  late _Gateway gateway;
  late List<String> seen;

  setUp(() {
    gateway = _Gateway();
    seen = <String>[];
  });

  /// Watches the job; [seen] gets each place with its age in seconds.
  void watching(
    void Function(FakeAsync time, StreamSubscription<LivePosition> watch) body,
  ) => fakeAsync((time) {
    final clock = time.getClock(DateTime.utc(2026, 12, 22, 10));
    final watch = SupabaseTrackingRepository(gateway, clock: clock.now)
        .watchProviderLocation('job-1')
        .listen(
          (p) => seen.add(
            '${p.point.latitude},${p.point.longitude} '
            '${clock.now().difference(p.at).inSeconds}',
          ),
        );
    time.flushMicrotasks();
    body(time, watch);
    unawaited(watch.cancel());
    time.flushMicrotasks();
  });

  test('the map opens with the last place they were seen', () {
    gateway.rows = <Map<String, dynamic>>[_row(6.4985, 3.349, 90)];
    watching((time, _) => expect(seen, <String>['6.4985,3.349 90']));
  });

  test('a position from their phone comes at once, and an older answer does '
      'not undo it', () {
    gateway.rows = <Map<String, dynamic>>[_row(6.4985, 3.349, 90)];
    watching((time, _) {
      gateway.phone.add(<String, dynamic>{'lat': 6.4999, 'lng': 3.35});
      time.flushMicrotasks();
      expect(seen.last, '6.4999,3.35 0');
      time.elapse(SupabaseTrackingRepository.refreshInterval);
      expect(gateway.asked, 2);
      expect(seen, hasLength(2));
      gateway.rows = <Map<String, dynamic>>[_row(6.501, 3.351, 3)];
      time.elapse(SupabaseTrackingRepository.refreshInterval);
      expect(seen.last, '6.501,3.351 3');
    });
  });

  test('while their phone keeps sending, nothing is asked', () {
    watching((time, _) {
      expect(seen, isEmpty);
      for (var i = 0; i < 6; i++) {
        time.elapse(const Duration(seconds: 5));
        gateway.phone.add(<String, dynamic>{'lat': 6.5 + i, 'lng': 3.35});
      }
      time.flushMicrotasks();
      expect(seen, hasLength(6));
      expect(gateway.asked, 1);
    });
  });

  test('what is not a place is left out', () {
    watching((time, _) {
      gateway.phone
        ..add(<String, dynamic>{'lat': '6.5', 'lng': 3.35})
        ..add(<String, dynamic>{'lat': 96.5, 'lng': 3.35})
        ..add(<String, dynamic>{});
      time.flushMicrotasks();
      expect(seen, isEmpty);
    });
  });

  test('without a connection it asks again, until the page is left', () {
    gateway.down = true;
    watching((time, watch) {
      gateway
        ..down = false
        ..rows = <Map<String, dynamic>>[_row(-1.9441, 30.0619, 10)];
      time.elapse(SupabaseTrackingRepository.refreshInterval);
      expect(seen, <String>['-1.9441,30.0619 10']);
      unawaited(watch.cancel());
      expect(gateway.phone.hasListener, isFalse);
      time.elapse(const Duration(minutes: 5));
      expect(gateway.asked, 2);
    });
  });

  test('leaving the page does not wait for anything', () async {
    final watch = SupabaseTrackingRepository(gateway)
        .watchProviderLocation('job-1')
        .listen((_) {});
    await pumpEventQueue();
    await watch.cancel().timeout(const Duration(seconds: 5));
    expect(gateway.phone.hasListener, isFalse);
  });
}
