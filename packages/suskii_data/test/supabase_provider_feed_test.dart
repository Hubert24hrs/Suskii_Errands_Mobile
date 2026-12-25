import 'package:suskii_data/suskii_data.dart';
import 'package:test/test.dart';

class _Gateway implements SupabaseGateway {
  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];

  @override
  String? get currentAuthUserId => 'provider-1';

  @override
  Stream<void> refreshes({
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
    Stream<void>? nudges,
  }) => Stream<void>.value(null);

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    calls.add((function, args));
    return <dynamic>[];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('the list reaches as far as the alerts do', () async {
    final gateway = _Gateway();
    await SupabaseProviderRepository(gateway).watchNearbyRequests().first;

    final (function, args) = gateway.calls.single;
    expect(function, 'provider_feed');
    expect(args, <String, Object?>{'p_radius_m': 30000, 'p_limit': 50});
  });
}
