import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/device_location.dart';
import '../../../app/providers.dart';

/// Where the person is, if the phone may say, and what the last "Use my
/// location" came to. Null until one was tapped.
typedef MeetupsNear = ({GeoPoint? point, LocationAccess? answer});

/// Where the lists of meet-ups look from. Opening one never brings up the
/// phone's own question (finding P5): until it has been answered the list is
/// the whole country's, under [MeetupsNearLine], and [ask] runs when somebody
/// taps there. The point is sent once to filter the list, and never stored.
class MeetupsNearNotifier extends AsyncNotifier<MeetupsNear> {
  @override
  Future<MeetupsNear> build() async {
    final location = ref.watch(deviceLocationProvider);
    // Asking for a position would bring the question up.
    final point = await location.canAsk()
        ? null
        : (await location.current()).point;
    return (point: point, answer: null);
  }

  /// The phone's question, after the reason. The list stays whatever the
  /// answer is.
  Future<void> ask() async {
    final location = ref.read(deviceLocationProvider);
    final answer = await location.ensureAccess();
    final point = answer == LocationAccess.granted
        ? (await location.current()).point
        : null;
    if (ref.mounted) state = AsyncData((point: point, answer: answer));
  }
}

final meetupsNearProvider =
    AsyncNotifierProvider.autoDispose<MeetupsNearNotifier, MeetupsNear>(
      MeetupsNearNotifier.new,
    );

/// The meet-ups to choose from, soonest first: those near the person, or the
/// whole country's when nothing is on near them or nobody knows where that
/// is. Saying where you are never leaves you with less to look at.
///
/// Not a future: one that waits for another hears of a failure only when
/// Riverpod has given up trying again, over half a minute later.
final meetupsAroundProvider = Provider.autoDispose<AsyncValue<List<Meetup>>>((
  ref,
) {
  final from = ref.watch(meetupsNearProvider);
  if (!from.hasValue && !from.hasError) return const AsyncLoading();
  final point = from.value?.point;
  final near = ref.watch(nearbyMeetupsProvider(point));
  if (point == null || (near.value?.isNotEmpty ?? true)) return near;
  return ref.watch(nearbyMeetupsProvider(null));
});

/// Whether [meetupsAroundProvider] is about the meet-ups near the person.
/// Null while nobody knows where they are.
final meetupsAreNearProvider = Provider.autoDispose<bool?>((ref) {
  final point = ref.watch(meetupsNearProvider).value?.point;
  if (point == null) return null;
  return ref.watch(nearbyMeetupsProvider(point)).value?.isNotEmpty;
});

/// Reads the meet-ups again, for a pull to refresh. Done at the first
/// answer, a failure too: the list says that itself.
Future<void> refreshMeetupsAround(WidgetRef ref) async {
  ref.invalidate(nearbyMeetupsProvider);
  final answered = Completer<void>();
  final wait = ref.listenManual(meetupsAroundProvider, (_, next) {
    final waiting = next.isLoading && !next.hasError;
    if (!waiting && !answered.isCompleted) answered.complete();
  });
  await answered.future;
  wait.close();
}

/// Above a list of meet-ups: why it would like the phone's location, with
/// the button that asks for it, or that nothing is on near the person and
/// these are further away. Nothing at all when the list is what is near.
///
/// Android goes on saying that it can ask after a refusal for good, and then
/// asks nothing: what a tap came to is said here, with the way out, or the
/// button would seem dead.
class MeetupsNearLine extends ConsumerStatefulWidget {
  const MeetupsNearLine({this.padding = EdgeInsets.zero, super.key});

  final EdgeInsets padding;

  @override
  ConsumerState<MeetupsNearLine> createState() => _MeetupsNearLineState();
}

class _MeetupsNearLineState extends ConsumerState<MeetupsNearLine> {
  bool _asking = false;

  Future<void> _ask() async {
    setState(() => _asking = true);
    await ref.read(meetupsNearProvider.notifier).ask();
    if (mounted) setState(() => _asking = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final near = ref.watch(meetupsNearProvider).value;
    final unknown = near != null && near.point == null;
    final noneNear = ref.watch(meetupsAreNearProvider) == false;
    if (!unknown && !noneNear) return const SizedBox.shrink();
    final location = ref.watch(deviceLocationProvider);
    final (
      String words,
      String wayOut,
      Future<bool> Function()? goThere,
    ) = switch (near?.answer) {
      _ when noneNear => (l10n.meetNearNone, '', null),
      LocationAccess.blocked => (
        l10n.meetNearBlocked,
        l10n.meetLocationOpenSettings,
        location.openSettings,
      ),
      LocationAccess.serviceOff => (
        l10n.mapLocationOff,
        l10n.meetLocationTurnOn,
        location.openLocationSettings,
      ),
      // Allowed, and the phone could not tell where it is.
      LocationAccess.granted => (l10n.errLocationUnavailable, '', null),
      LocationAccess.denied || null => (l10n.meetNearWhy, '', null),
    };
    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(words, style: Theme.of(context).textTheme.bodyMedium),
          if (unknown)
            Wrap(
              children: <Widget>[
                TextButton.icon(
                  key: const ValueKey<String>('meet.near.ask'),
                  onPressed: _asking ? null : () => unawaited(_ask()),
                  icon: const Icon(Icons.my_location_rounded),
                  label: Text(l10n.mapUseMyLocation),
                ),
                if (goThere != null)
                  TextButton(
                    key: const ValueKey<String>('meet.near.settings'),
                    onPressed: () => unawaited(goThere()),
                    child: Text(wayOut),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
