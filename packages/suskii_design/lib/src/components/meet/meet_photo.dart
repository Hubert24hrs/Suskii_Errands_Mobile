import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../tokens/meet_colors.dart';
import '../../tokens/motion.dart';
import 'meet_illustration.dart';

/// Reads the bytes of one Meet media object (`meet-media/<path>`). In the app
/// this is the gateway's authenticated object fetch, per request, so a block
/// takes effect on the next fetch and no shareable link exists (design
/// §2.7). A photo already decoded is served from Flutter's image cache
/// without a fetch, so the app evicts it: [MeetPhotoImage.evictPaths] when a
/// block or unmatch succeeds, [MeetPhotoImage.clearCache] on sign-out. Null
/// means "draw the illustrated placeholder": the mocks, the goldens and data
/// saver.
typedef MeetPhotoLoader = Future<List<int>> Function(String path);

/// Provides the [MeetPhotoLoader] to every [SNetworkPhoto] below it, and
/// whether data saver holds full-size photos back until tapped.
class MeetPhotoScope extends InheritedWidget {
  const MeetPhotoScope({
    super.key,
    required this.loader,
    required this.session,
    this.dataSaver = false,
    required super.child,
  });

  final MeetPhotoLoader? loader;

  /// The signed-in user's id. Part of every cached photo's key, so what one
  /// account decoded is never served to the next on the same handset.
  final String session;
  final bool dataSaver;

  static MeetPhotoScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MeetPhotoScope>();

  @override
  bool updateShouldNotify(MeetPhotoScope oldWidget) =>
      loader != oldWidget.loader ||
      session != oldWidget.session ||
      dataSaver != oldWidget.dataSaver;
}

/// An image keyed by the session and its object path, so Flutter's image
/// cache (an LRU) holds each photo once per signed-in account and never hands
/// one account's photos to another. Evict on block or unmatch
/// ([evictPaths]) and clear on sign-out ([clearCache]).
@immutable
class MeetPhotoImage extends ImageProvider<MeetPhotoImage> {
  const MeetPhotoImage(this.path, this.loader, {required this.session});

  /// A key only, for eviction: equality ignores the loader.
  MeetPhotoImage._key(this.path, this.session) : loader = _noLoader;

  final String path;
  final MeetPhotoLoader loader;
  final String session;

  static Future<List<int>> _noLoader(String path) =>
      throw StateError('eviction key only');

  /// Drops [paths] decoded for [session] from the image cache, so a blocked
  /// or unmatched person's photos are fetched again (and refused by the
  /// policy) rather than drawn from memory.
  static void evictPaths(String session, Iterable<String> paths) {
    final cache = PaintingBinding.instance.imageCache;
    for (final path in paths) {
      cache.evict(MeetPhotoImage._key(path, session));
    }
  }

  /// Empties the image cache, live images included. Call on sign-out.
  static void clearCache() {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  }

  @override
  Future<MeetPhotoImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<MeetPhotoImage>(this);

  @override
  ImageStreamCompleter loadImage(
    MeetPhotoImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(decode),
    scale: 1,
    debugLabel: 'meet:$path',
  );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes = await loader(path);
    final buffer = await ui.ImmutableBuffer.fromUint8List(
      bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    );
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is MeetPhotoImage && other.path == path && other.session == session;

  @override
  int get hashCode => Object.hash(session, path);
}

/// A Meet photo by object path: the authenticated fetch when a loader is in
/// scope, an abstract illustrated placeholder otherwise and while loading.
/// Never a URL, never a download button.
class SNetworkPhoto extends StatelessWidget {
  const SNetworkPhoto({
    super.key,
    required this.path,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.semanticLabel,
  });

  final String? path;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scope = MeetPhotoScope.maybeOf(context);
    final placeholder = SMeetPlaceholder(seed: path ?? '');
    Widget child;
    final p = path;
    final loader = scope?.loader;
    final art = p == null ? null : SMeetIllustrationSpec.tryParse(p);
    if (art != null) {
      // The demo world's painted portraits: nothing to fetch.
      child = SMeetIllustration(spec: art);
    } else if (p == null || scope == null || loader == null) {
      child = placeholder;
    } else {
      child = Image(
        image: MeetPhotoImage(p, loader, session: scope.session),
        fit: fit,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        frameBuilder: (context, image, frame, sync) {
          if (sync || frame != null) {
            return AnimatedSwitcher(
              duration: SMotion.of(context, SMotion.fast),
              child: KeyedSubtree(key: ValueKey<String>(p), child: image),
            );
          }
          return placeholder;
        },
        errorBuilder: (_, _, _) => placeholder,
      );
    }
    child = SizedBox.expand(child: child);
    if (borderRadius != null) {
      child = ClipRRect(borderRadius: borderRadius!, child: child);
    }
    return Semantics(
      image: semanticLabel != null,
      label: semanticLabel,
      excludeSemantics: true,
      child: child,
    );
  }
}

/// The illustrated stand-in for a photo: a gradient chosen from the path and
/// a white silhouette, as the approved mockups draw it. Never a face.
class SMeetPlaceholder extends StatelessWidget {
  const SMeetPlaceholder({super.key, required this.seed});

  final String seed;

  @override
  Widget build(BuildContext context) {
    final palettes = context.meetColors.placeholderGradients;
    final hash = seed.codeUnits.fold<int>(7, (h, c) => (h * 31 + c) % 1000003);
    final colors = palettes[hash % palettes.length];
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
      ),
      child: CustomPaint(painter: _SilhouettePainter(hash)),
    );
  }
}

class _SilhouettePainter extends CustomPainter {
  _SilhouettePainter(this.hash);

  final int hash;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0x2EFFFFFF);
    final w = size.width;
    final h = size.height;
    final cx = w * (0.42 + (hash % 17) / 100);
    final head = math.min(w, h) * 0.17;
    canvas.drawCircle(Offset(cx, h * 0.38), head, paint);
    final body = Rect.fromCenter(
      center: Offset(cx, h * 0.38 + head * 3.4),
      width: head * 4.2,
      height: head * 4.2,
    );
    canvas.drawArc(body, math.pi, math.pi, true, paint);
  }

  @override
  bool shouldRepaint(_SilhouettePainter oldDelegate) =>
      oldDelegate.hash != hash;
}
