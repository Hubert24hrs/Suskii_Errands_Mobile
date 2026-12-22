import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';

/// Reads again what an earlier visit left in the cache.
///
/// A `FutureProvider` keeps its first answer for the whole session, so a
/// screen that comes back shows what was true when it was first opened (V2).
/// Call this as the screen or tab opens. What has never been read is left
/// alone: the screen's own first build reads it.
extension ReloadCached on WidgetRef {
  void reloadCached(List<ProviderBase<Object?>> providers) {
    final cached = providers.where(exists).toList(growable: false);
    if (cached.isEmpty) return;
    // Called from initState and didUpdateWidget, where a provider may not be
    // changed; the frame has been built by the time this runs.
    scheduleMicrotask(() {
      if (context.mounted) cached.forEach(invalidate);
    });
  }
}
