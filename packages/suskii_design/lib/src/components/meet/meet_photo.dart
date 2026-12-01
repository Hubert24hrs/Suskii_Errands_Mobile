import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../tokens/meet_colors.dart';
import '../../tokens/motion.dart';

/// Reads the bytes of one Meet media object (`meet-media/<path>`). In the app
/// this is the gateway's authenticated object fetch, per request, so a block
/// takes effect on the next fetch and no shareable link exists (design
/// §2.7). Null means "draw the illustrated placeholder": the mocks, the
/// goldens and data saver.
typedef MeetPhotoLoader = Future<List<int>> Function(String path);

/// Provides the [MeetPhotoLoader] to every [SNetworkPhoto] below it, and
/// whether data saver holds full-size photos back until tapped.
class MeetPhotoScope extends InheritedWidget {
  const MeetPhotoScope({
    super.key,
    required this.loader,
    this.dataSaver = false,
    required super.child,
  });

  final MeetPhotoLoader? loader;
  final bool dataSaver;

  static MeetPhotoScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MeetPhotoScope>();

  @override
  bool updateShouldNotify(MeetPhotoScope oldWidget) =>
      loader != oldWidget.loader || dataSaver != oldWidget.dataSaver;
}

/// An image keyed by its object path, so Flutter's image cache (an LRU) holds
/// each photo once per session. Clear it on sign-out with
/// `PaintingBinding.instance.imageCache.clear()`.
@immutable
class MeetPhotoImage extends ImageProvider<MeetPhotoImage> {
  const MeetPhotoImage(this.path, this.loader);

  final String path;
  final MeetPhotoLoader loader;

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
      other is MeetPhotoImage && other.path == path;

  @override
  int get hashCode => path.hashCode;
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
    if (p == null || scope?.loader == null) {
      child = placeholder;
    } else {
      child = Image(
        image: MeetPhotoImage(p, scope!.loader!),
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
