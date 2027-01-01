import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'idempotency_keys.dart';
import 'providers.dart';

/// The person's own verification, step by step, for the page that shows it.
/// Read from the server every time that page opens.
final providerKycProfileProvider =
    StreamProvider.autoDispose<ProviderKycProfile>(
      (ref) => ref.watch(providerKycRepositoryProvider).watchKycProfile(),
    );

/// The same, read once, for a page that only says how far it has come.
final providerKycGlanceProvider =
    FutureProvider.autoDispose<ProviderKycProfile>(
      (ref) => ref.watch(providerKycRepositoryProvider).getKycProfile(),
    );

/// What is happening to an ID that is on its way to the server.
enum IdTrip { uploading, sending }

/// The ID on its way, or null. It is kept outside the form because the form
/// may be left while it sends: the list then says so, and nobody fills in the
/// same ID a second time.
final idTripProvider = NotifierProvider<IdTripNotifier, IdTrip?>(
  IdTripNotifier.new,
);

class IdTripNotifier extends Notifier<IdTrip?> {
  @override
  IdTrip? build() => null;

  /// How far it is now; null once it has arrived or failed. Only an
  /// [IdTripRun] says so.
  void _at(IdTrip? trip) {
    if (ref.mounted) state = trip;
  }
}

/// One sending of an ID, from the tap on the button to its answer. It goes on
/// when the form is left, but only for the person who tapped: once they have
/// signed out it is [over], whoever signs in next, and whatever still comes
/// back is dropped.
class IdTripRun {
  IdTripRun(ProviderContainer container)
    : _trip = container.read(idTripProvider.notifier),
      _person = container.read(sessionUserIdProvider) ?? '' {
    // Listened to all the time and not compared at the end: somebody may sign
    // out and in again while a call hangs.
    _session = container.listen<String?>(
      sessionUserIdProvider,
      (_, now) => _onSession(now),
    );
  }

  final IdTripNotifier _trip;
  late final ProviderSubscription<String?> _session;

  /// Empty while nobody knows whose session it is.
  String _person;
  bool _over = false;

  /// Ended, by [end] or because the person has signed out.
  bool get over => _over;

  void _onSession(String? now) {
    // A session whose profile cannot be read just now has an empty id. It may
    // be the same person's, and nothing says that it is another's.
    if (now == '') return;
    if (now != null && _person.isEmpty) _person = now;
    if (now != _person) end();
  }

  void at(IdTrip trip) {
    if (!_over) _trip._at(trip);
  }

  void end() {
    if (_over) return;
    _over = true;
    _session.close();
    _trip._at(null);
  }
}

/// Tells the server that everything it asks for is there
/// (`submit_kyc_for_review`), which is what puts the person before an
/// officer. The tap that sends the last piece does it, so nobody has to press
/// a second button.
class KycHandOver {
  KycHandOver(this._ref);

  final Ref _ref;

  /// What was handed over since the app started, or is just now.
  final Set<String> _done = <String>{};

  /// After something was sent, [profile] being the answer to it. The homes and
  /// the profile page go by the start-up data and the summary, which would go
  /// on asking for it until the app is started again (P2).
  Future<void> afterSending(ProviderKycProfile profile) async {
    await _handOver(profile);
    _readAgain();
  }

  /// When the page opens: once more, where the call or its answer got lost,
  /// or an older version of the app left it to a button.
  Future<void> onOpening(ProviderKycProfile profile) async {
    if (await _handOver(profile)) _readAgain();
  }

  /// True once the server has been told. Quiet when it fails, or when no
  /// answer comes: the page does it again the next time it opens, and there is
  /// nothing the person could do about it.
  Future<bool> _handOver(ProviderKycProfile profile) async {
    if (!profile.needsHandOver(
      _ref.read(bootstrapProvider).value?.countryPack,
    )) {
      return false;
    }
    // Named by what was sent: an answer that got lost is asked for again with
    // the same key, and an ID that was refused and sent anew is another one.
    final intent =
        'kyc.submitForReview:${profile.userId}:'
        '${profile.lastSentAt!.toIso8601String()}';
    if (!_done.add(intent)) return false;
    final keys = _ref.read(idempotencyKeysProvider);
    try {
      await _ref
          .read(providerKycRepositoryProvider)
          .submitForReview(idempotencyKey: keys.forIntent(intent))
          .timeout(const Duration(seconds: 60));
      keys.done(intent);
      return true;
    } on Object {
      _done.remove(intent);
      return false;
    }
  }

  void _readAgain() {
    if (!_ref.mounted) return;
    _ref
      ..invalidate(providerKycGlanceProvider)
      ..invalidate(bootstrapProvider)
      ..invalidate(providerHomeProvider);
  }
}

final kycHandOverProvider = Provider<KycHandOver>(KycHandOver.new);
