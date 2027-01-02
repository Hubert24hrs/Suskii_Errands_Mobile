import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers.dart';

/// Sets the server's clock again when the app comes back to the front. What it
/// counts with stands still while the phone sleeps, so after two hours in a
/// pocket it was two hours behind, and a planned time that had passed went out
/// as one still to come.
///
/// It asks as the start of the app does, but only the clock hears the answer.
/// The start-up data stays as it is, so no page is drawn again and nothing
/// that is typed gets lost. Nothing is said when it fails: the clock goes on
/// as before.
class ServerClockScope extends ConsumerStatefulWidget {
  const ServerClockScope({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<ServerClockScope> createState() => _ServerClockScopeState();
}

class _ServerClockScopeState extends ConsumerState<ServerClockScope> {
  static const Duration _atMostEvery = Duration(minutes: 1);

  late final AppLifecycleListener _lifecycle;
  bool _inFront = true;
  Timer? _next;

  /// By the phone's own clock, which goes on while it sleeps.
  DateTime? _asked;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onShow: () {
        _inFront = true;
        unawaited(_ask());
      },
      onHide: () {
        _inFront = false;
        _next?.cancel();
      },
    );
  }

  /// The first request after a long sleep often finds no connection yet, so
  /// one that failed is made once [again].
  Future<void> _ask({bool again = true}) async {
    _next?.cancel();
    final set = ref.read(serverClockProvider).syncedAt;
    // The start has had no answer yet, and asks for itself.
    if (set == null) return;
    final asked = _asked;
    final last = asked != null && asked.isAfter(set) ? asked : set;
    final now = clock.now();
    final wait = _atMostEvery - now.difference(last).abs();
    if (wait > Duration.zero) {
      _next = Timer(wait, () => unawaited(_ask(again: again)));
      return;
    }
    _asked = now;
    try {
      final answer = await ref
          .read(bootstrapRepositoryProvider)
          .getBootstrap(countryCode: ref.read(selectedCountryProvider));
      if (!mounted) return;
      ref.read(serverClockProvider).resync(answer.serverTime, asked: now);
    } on Object {
      if (again && mounted && _inFront) unawaited(_ask(again: false));
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _next?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
