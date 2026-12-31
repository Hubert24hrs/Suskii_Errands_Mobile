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

  /// How far it is now; null once it has arrived or failed.
  void at(IdTrip? trip) => state = trip;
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

  /// True once the server has been told. Quiet when it fails: the page does
  /// it again the next time it opens, and there is nothing the person could
  /// do about it.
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
          .submitForReview(idempotencyKey: keys.forIntent(intent));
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
