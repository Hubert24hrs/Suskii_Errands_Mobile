import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_domain/suskii_domain.dart';

import '../../app/device_location.dart';
import '../../app/providers.dart';

/// Sends an online provider's position to the server, and holds why there is
/// none to send: a [LocationReading.missingReason], or null.
///
/// Without one the server looks for jobs around the centre of the area the
/// provider chose, and the app never said so (V9).
class ProviderPosition extends Notifier<String?> {
  /// Whether the server has a position from this time online.
  bool _sent = false;

  @override
  String? build() {
    ref.watch(sessionUserIdProvider);
    _sent = false;
    return null;
  }

  Future<void> send() async {
    final reading = await ref.read(deviceLocationProvider).current();
    if (!ref.mounted) return;
    final point = reading.point;
    if (point == null) {
      final reason = reading.missingReason;
      // One fix that does not come, indoors, leaves the server with the last
      // one. Switched off or refused, no other will come.
      if (!_sent || reason == 'location_off' || reason == 'location_denied') {
        state = reason;
      }
      return;
    }
    state = null;
    try {
      await ref
          .read(trackingRepositoryProvider)
          .reportPosition(LiveFix(point: point));
      _sent = true;
    } on Object {
      // The next one reports again; a missed one only narrows the window.
    }
  }
}

final providerPositionProvider = NotifierProvider<ProviderPosition, String?>(
  ProviderPosition.new,
);
