import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../tokens/colors.dart';

/// The doodle wallpaper behind every screen when the theme turns it on
/// (owner, 2026-12-08): thin line drawings of errands and of meeting people,
/// scattered with circles, dots, dashes and sparkles, on a paper colour.
///
/// The owner's reference was another app's chat wallpaper. This is original
/// artwork in that style, not a copy of it: every drawing here is our own.
///
/// It is drawn rather than shipped as an image, so it is sharp at every
/// density and costs no download. The pattern is drawn once into a tile per
/// colour and density, then repeated by a shader, so a screen pays for one
/// textured rectangle a frame however much is drawn on the tile.
class SDoodleBackground extends StatelessWidget {
  const SDoodleBackground({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = context.sColors;
    final ink = palette.doodleInk;
    if (ink == null) return child;
    return CustomPaint(
      painter: _DoodlePainter(
        background: palette.background,
        ink: ink,
        devicePixelRatio: MediaQuery.maybeDevicePixelRatioOf(context) ?? 1,
      ),
      child: child,
    );
  }
}

/// Puts the wallpaper behind each page inside its route transition, so the
/// wallpaper moves with its page and two pages never show through each other
/// while one replaces the other.
class SDoodlePageTransitionsBuilder extends PageTransitionsBuilder {
  const SDoodlePageTransitionsBuilder(this.inner);

  final PageTransitionsBuilder inner;

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      inner.delegatedTransition;

  @override
  Duration get transitionDuration => inner.transitionDuration;

  @override
  Duration get reverseTransitionDuration => inner.reverseTransitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => inner.buildTransitions<T>(
    route,
    context,
    animation,
    secondaryAnimation,
    SDoodleBackground(child: child),
  );
}

class _DoodlePainter extends CustomPainter {
  _DoodlePainter({
    required this.background,
    required this.ink,
    required this.devicePixelRatio,
  });

  final Color background;
  final Color ink;
  final double devicePixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas
      ..drawRect(rect, Paint()..color = background)
      ..drawRect(
        rect,
        Paint()..shader = _DoodleTile.of(ink, devicePixelRatio).shader,
      );
  }

  @override
  bool shouldRepaint(_DoodlePainter old) =>
      old.background != background ||
      old.ink != ink ||
      old.devicePixelRatio != devicePixelRatio;
}

/// One rendered tile, kept for the life of the app.
final class _DoodleTile {
  _DoodleTile._(this.image, this.shader);

  // Held so the texture behind [shader] lives as long as the shader does.
  final ui.Image image;
  final ImageShader shader;

  static final Map<String, _DoodleTile> _cache = <String, _DoodleTile>{};

  static _DoodleTile of(Color ink, double devicePixelRatio) {
    final ratio = devicePixelRatio.clamp(1.0, 3.0);
    return _cache.putIfAbsent('${ink.toARGB32()}@$ratio', () {
      // Whole pixels both ways, so the repeat has no seam.
      final width = (_tileSize.width * ratio).round();
      final height = (_tileSize.height * ratio).round();
      final sx = width / _tileSize.width;
      final sy = height / _tileSize.height;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(sx, sy);
      _paintTile(canvas, ink);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(width, height);
      picture.dispose();
      return _DoodleTile._(
        image,
        ImageShader(
          image,
          TileMode.repeated,
          TileMode.repeated,
          Matrix4.diagonal3Values(1 / sx, 1 / sy, 1).storage,
        ),
      );
    });
  }
}

/// Logical pixels: about a phone screen, so the repeat is rarely in view.
/// Three drawings across, ten rows down, offset like bricks.
const Size _tileSize = Size(432, 768);
const double _lineWidth = 1.6;

typedef _Draw = void Function(Canvas canvas, Paint stroke, Paint fill);

final class _Placed {
  const _Placed(this.position, this.angle, this.scale, this.reach, this.draw);

  final Offset position;
  final double angle;
  final double scale;

  /// How far from [position] the drawing reaches, in logical pixels.
  final double reach;
  final _Draw draw;
}

final List<_Placed> _layout = _buildLayout();

void _paintTile(Canvas canvas, Color ink) {
  final stroke = Paint()
    ..style = PaintingStyle.stroke
    ..color = ink
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final fill = Paint()..color = ink;
  final tile = Offset.zero & _tileSize;
  for (final item in _layout) {
    // A drawing across an edge is drawn again on the opposite side, so the
    // tile repeats without cutting anything in half.
    for (final dx in <double>[-_tileSize.width, 0, _tileSize.width]) {
      for (final dy in <double>[-_tileSize.height, 0, _tileSize.height]) {
        final at = item.position.translate(dx, dy);
        if (!Rect.fromCircle(center: at, radius: item.reach).overlaps(tile)) {
          continue;
        }
        stroke.strokeWidth = _lineWidth / item.scale;
        canvas
          ..save()
          ..translate(at.dx, at.dy)
          ..rotate(item.angle)
          ..scale(item.scale);
        item.draw(canvas, stroke, fill);
        canvas.restore();
      }
    }
  }
}

List<_Placed> _buildLayout() {
  final random = math.Random(2026);
  double between(double low, double high) =>
      low + random.nextDouble() * (high - low);

  final placed = <_Placed>[];
  final drawings = List<_Draw>.of(_motifs)..shuffle(random);
  const columns = 3;
  const rows = 10;
  const cellWidth = 432 / columns;
  const cellHeight = 768 / rows;
  var next = 0;
  for (var row = 0; row < rows; row++) {
    for (var column = 0; column < columns; column++) {
      final scale = between(1.5, 1.68);
      placed.add(
        _Placed(
          Offset(
            cellWidth * column +
                (row.isEven ? cellWidth / 2 : 0) +
                between(-10, 10),
            cellHeight * (row + 0.5) + between(-7, 7),
          ),
          between(-0.38, 0.38),
          scale,
          30 * scale,
          drawings[next++ % drawings.length],
        ),
      );
    }
  }

  // The small shapes go wherever there is room, measured across the tile's
  // edges as well, so the gaps are filled the same way everywhere.
  double apart(Offset a, Offset b) {
    var dx = (a.dx - b.dx).abs();
    var dy = (a.dy - b.dy).abs();
    dx = math.min(dx, _tileSize.width - dx);
    dy = math.min(dy, _tileSize.height - dy);
    return math.sqrt(dx * dx + dy * dy);
  }

  final motifs = List<_Placed>.of(placed);
  final fillers = <_Placed>[];
  for (var attempt = 0; attempt < 9000 && fillers.length < 190; attempt++) {
    final at = Offset(
      random.nextDouble() * _tileSize.width,
      random.nextDouble() * _tileSize.height,
    );
    final filler = _filler(random);
    if (motifs.any(
      (m) => apart(at, m.position) < m.reach * 0.86 + filler.reach + 3,
    )) {
      continue;
    }
    if (fillers.any(
      (f) => apart(at, f.position) < f.reach + filler.reach + 8,
    )) {
      continue;
    }
    fillers.add(_Placed(at, filler.angle, 1, filler.reach + 1, filler.draw));
  }
  return placed..addAll(fillers);
}

({double reach, double angle, _Draw draw}) _filler(math.Random random) {
  double between(double low, double high) =>
      low + random.nextDouble() * (high - low);
  final roll = random.nextDouble() * 100;
  final angle = between(-math.pi, math.pi);
  if (roll < 27) {
    final r = between(3, 5.5);
    return (
      reach: r,
      angle: 0,
      draw: (c, s, f) => c.drawCircle(Offset.zero, r, s),
    );
  }
  if (roll < 45) {
    final r = between(1.5, 2.3);
    return (
      reach: r,
      angle: 0,
      draw: (c, s, f) => c.drawCircle(Offset.zero, r, f),
    );
  }
  if (roll < 59) {
    final r = between(5, 8);
    return (
      reach: r,
      angle: between(-0.3, 0.3),
      draw: (c, s, f) => c.drawPath(_sparkle(r), s),
    );
  }
  if (roll < 71) {
    final length = between(12, 18);
    return (
      reach: length / 2,
      angle: between(-0.35, 0.35),
      draw: (c, s, f) => c.drawRRect(_pill(0, length), s),
    );
  }
  if (roll < 78) {
    final count = random.nextBool() ? 2 : 3;
    const length = 13.0;
    const gap = 5.0;
    final total = count * length + (count - 1) * gap;
    return (
      reach: total / 2,
      angle: between(-0.25, 0.25),
      draw: (c, s, f) {
        for (var i = 0; i < count; i++) {
          c.drawRRect(
            _pill(-total / 2 + length / 2 + i * (length + gap), length),
            s,
          );
        }
      },
    );
  }
  if (roll < 84) {
    return (
      reach: 4,
      angle: angle,
      draw: (c, s, f) => c
        ..drawLine(const Offset(-3.5, 0), const Offset(3.5, 0), s)
        ..drawLine(const Offset(0, -3.5), const Offset(0, 3.5), s),
    );
  }
  if (roll < 90) {
    return (
      reach: 5.5,
      angle: angle,
      draw: (c, s, f) => c.drawPath(_star(Offset.zero, 5.5, 2.4), s),
    );
  }
  if (roll < 94) {
    return (
      reach: 9.5,
      angle: between(-0.2, 0.2),
      draw: (c, s, f) => c.drawPath(_cloud(), s),
    );
  }
  if (roll < 97) {
    return (
      reach: 6.5,
      angle: angle,
      draw: (c, s, f) => c.drawPath(_crescent(6), s),
    );
  }
  return (
    reach: 6,
    angle: between(-0.4, 0.4),
    draw: (c, s, f) => c.drawPath(_heart(Offset.zero, 5.5), s),
  );
}

// ------------------------------------------------------------- shapes ---

RRect _pill(double centreX, double length) => RRect.fromLTRBR(
  centreX - length / 2,
  -2.6,
  centreX + length / 2,
  2.6,
  const Radius.circular(2.6),
);

Path _sparkle(double r) {
  final k = r * 0.24;
  return Path()
    ..moveTo(0, -r)
    ..quadraticBezierTo(k, -k, r, 0)
    ..quadraticBezierTo(k, k, 0, r)
    ..quadraticBezierTo(-k, k, -r, 0)
    ..quadraticBezierTo(-k, -k, 0, -r)
    ..close();
}

Path _star(Offset c, double outer, double inner) {
  final path = Path();
  for (var i = 0; i < 10; i++) {
    final r = i.isEven ? outer : inner;
    final a = -math.pi / 2 + i * math.pi / 5;
    final p = c + Offset(math.cos(a) * r, math.sin(a) * r);
    if (i == 0) {
      path.moveTo(p.dx, p.dy);
    } else {
      path.lineTo(p.dx, p.dy);
    }
  }
  return path..close();
}

Path _cloud() => Path()
  ..moveTo(-8, 4)
  ..arcToPoint(const Offset(-5, -3), radius: const Radius.circular(4))
  ..arcToPoint(const Offset(4, -4), radius: const Radius.circular(5.5))
  ..arcToPoint(const Offset(8, 4), radius: const Radius.circular(4.5))
  ..close();

Path _crescent(double r) => Path.combine(
  PathOperation.difference,
  Path()..addOval(Rect.fromCircle(center: Offset.zero, radius: r)),
  Path()
    ..addOval(Rect.fromCircle(center: Offset(r * 0.55, -r * 0.4), radius: r)),
);

/// [r] is half the heart's width.
Path _heart(Offset c, double r) => Path()
  ..moveTo(c.dx, c.dy + r * 0.95)
  ..cubicTo(
    c.dx - r * 0.2,
    c.dy + r * 0.7,
    c.dx - r,
    c.dy + r * 0.2,
    c.dx - r,
    c.dy - r * 0.3,
  )
  ..cubicTo(
    c.dx - r,
    c.dy - r * 0.85,
    c.dx - r * 0.3,
    c.dy - r * 1.05,
    c.dx,
    c.dy - r * 0.55,
  )
  ..cubicTo(
    c.dx + r * 0.3,
    c.dy - r * 1.05,
    c.dx + r,
    c.dy - r * 0.85,
    c.dx + r,
    c.dy - r * 0.3,
  )
  ..cubicTo(
    c.dx + r,
    c.dy + r * 0.2,
    c.dx + r * 0.2,
    c.dy + r * 0.7,
    c.dx,
    c.dy + r * 0.95,
  )
  ..close();

Path _union(Path a, Path b) => Path.combine(PathOperation.union, a, b);

RRect _box(double l, double t, double r, double b, double radius) =>
    RRect.fromLTRBR(l, t, r, b, Radius.circular(radius));

// ------------------------------------------------------------ drawings ---
// Each fits a box from -24 to 24 around its centre.

final List<_Draw> _motifs = <_Draw>[
  _parcel,
  _scooter,
  _bag,
  _house,
  _key,
  _wrench,
  _hammer,
  _roller,
  _bolt,
  _shirt,
  _mug,
  _phone,
  _pin,
  _clock,
  _envelope,
  _camera,
  _scissors,
  _cap,
  _pot,
  _car,
  _bicycle,
  _bulb,
  _plant,
  _gift,
  _bigHeart,
  _chats,
  _note,
  _cowrie,
  _balloon,
  _smiley,
  _ticket,
];

void _parcel(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(-18, -6)
      ..lineTo(10, -6)
      ..lineTo(10, 20)
      ..lineTo(-18, 20)
      ..close()
      ..moveTo(-18, -6)
      ..lineTo(-8, -16)
      ..lineTo(20, -16)
      ..lineTo(10, -6)
      ..moveTo(10, 20)
      ..lineTo(20, 10)
      ..lineTo(20, -16)
      // Tape over the lid and down the front.
      ..moveTo(-4, 4)
      ..lineTo(-4, -6)
      ..lineTo(6, -16),
    s,
  )
  ..drawRRect(_box(1, 10, 7, 15, 1), s);

void _scooter(Canvas c, Paint s, Paint f) => c
  ..drawCircle(const Offset(-14, 15), 6, s)
  ..drawCircle(const Offset(15, 15), 6, s)
  ..drawCircle(const Offset(-14, 15), 1.4, f)
  ..drawCircle(const Offset(15, 15), 1.4, f)
  ..drawPath(
    Path()
      // Rear body over the back wheel, down to the footboard.
      ..moveTo(-21, 12)
      ..cubicTo(-21, 4, -15, 1, -8, 1)
      ..lineTo(1, 1)
      ..lineTo(4, 11)
      ..lineTo(-7, 11)
      // Front shield, stem and handlebar.
      ..moveTo(4, 11)
      ..lineTo(9, 11)
      ..lineTo(13, -13)
      ..moveTo(9, -14)
      ..lineTo(18, -12)
      // Seat, and the rack the delivery box stands on.
      ..moveTo(-11, -2)
      ..lineTo(0, -2)
      ..moveTo(-19, 2)
      ..lineTo(-19, -3),
    s,
  )
  ..drawRRect(_box(-24, -16, -12, -3, 2), s)
  ..drawLine(const Offset(-24, -10), const Offset(-12, -10), s);

void _bag(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(-15, -8)
      ..lineTo(15, -8)
      ..lineTo(18, 20)
      ..quadraticBezierTo(18, 23, 15, 23)
      ..lineTo(-15, 23)
      ..quadraticBezierTo(-18, 23, -18, 20)
      ..close()
      ..moveTo(-7, -8)
      ..cubicTo(-7, -22, 7, -22, 7, -8),
    s,
  )
  ..drawCircle(const Offset(-7, -3.5), 1.4, f)
  ..drawCircle(const Offset(7, -3.5), 1.4, f)
  ..drawPath(_heart(const Offset(0, 9), 6), s);

void _house(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(-21, -1)
      ..lineTo(0, -20)
      ..lineTo(21, -1)
      ..moveTo(-16, -5)
      ..lineTo(-16, 21)
      ..lineTo(16, 21)
      ..lineTo(16, -5)
      ..moveTo(-5, 21)
      ..lineTo(-5, 9)
      ..lineTo(5, 9)
      ..lineTo(5, 21)
      ..moveTo(9, -12)
      ..lineTo(9, -19)
      ..lineTo(14, -19)
      ..lineTo(14, -7.5),
    s,
  )
  ..drawRRect(_box(8, 1, 13, 6, 1), s)
  ..drawCircle(const Offset(2.5, 15), 1, f);

void _key(Canvas c, Paint s, Paint f) => c
  ..drawCircle(const Offset(-11, -11), 8, s)
  ..drawCircle(const Offset(-11, -11), 2.5, s)
  ..drawPath(
    Path()
      ..moveTo(-5.3, -5.3)
      ..lineTo(19, 19)
      ..moveTo(10, 10)
      ..lineTo(14.5, 5.5)
      ..moveTo(15, 15)
      ..lineTo(19.5, 10.5),
    s,
  );

void _wrench(Canvas c, Paint s, Paint f) {
  final head = Path.combine(
    PathOperation.difference,
    Path()..addOval(Rect.fromCircle(center: const Offset(0, -13), radius: 9)),
    Path()..addRect(const Rect.fromLTRB(-3.5, -25, 3.5, -12)),
  );
  c
    ..save()
    ..rotate(math.pi / 4)
    ..drawPath(_union(head, Path()..addRRect(_box(-3.5, -6, 3.5, 23, 3.5))), s)
    ..drawCircle(const Offset(0, 17.5), 1.6, s)
    ..restore();
}

void _hammer(Canvas c, Paint s, Paint f) => c
  ..save()
  ..rotate(-0.5)
  ..drawPath(
    _union(
      Path()..addRRect(_box(-15, -21, 13, -11, 2.5)),
      Path()..addRRect(_box(-3, -12, 3, 22, 3)),
    ),
    s,
  )
  ..drawLine(const Offset(-9, -21), const Offset(-9, -11), s)
  ..restore();

void _roller(Canvas c, Paint s, Paint f) => c
  ..drawRRect(_box(-20, -21, 12, -9, 4), s)
  ..drawPath(
    Path()
      ..moveTo(12, -15)
      ..lineTo(18, -15)
      ..lineTo(18, -3)
      ..lineTo(-2, 1)
      ..lineTo(-2, 7),
    s,
  )
  ..drawRRect(_box(-5, 7, 1, 23, 3), s)
  ..drawLine(const Offset(-13, -15), const Offset(3, -15), s);

void _bolt(Canvas c, Paint s, Paint f) => c.drawPath(
  Path()
    ..moveTo(4, -22)
    ..lineTo(-12, 3)
    ..lineTo(-1, 3)
    ..lineTo(-5, 22)
    ..lineTo(13, -5)
    ..lineTo(2, -5)
    ..close(),
  s,
);

void _shirt(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(-8, -18)
      ..lineTo(-21, -11)
      ..lineTo(-16, -1)
      ..lineTo(-11, -4)
      ..lineTo(-11, 20)
      ..lineTo(11, 20)
      ..lineTo(11, -4)
      ..lineTo(16, -1)
      ..lineTo(21, -11)
      ..lineTo(8, -18)
      ..cubicTo(5, -13, -5, -13, -8, -18)
      ..close(),
    s,
  )
  ..drawRRect(_box(2, -2, 8, 4, 1), s);

void _mug(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(-15, -7)
      ..lineTo(-15, 15)
      ..quadraticBezierTo(-15, 21, -9, 21)
      ..lineTo(4, 21)
      ..quadraticBezierTo(10, 21, 10, 15)
      ..lineTo(10, -7)
      ..close()
      ..moveTo(10, -2)
      ..cubicTo(20, -3, 20, 13, 10, 12)
      ..moveTo(-6, -11)
      ..cubicTo(-10, -15, -2, -17, -6, -22)
      ..moveTo(2, -11)
      ..cubicTo(-2, -15, 6, -17, 2, -22),
    s,
  );

void _phone(Canvas c, Paint s, Paint f) {
  c
    ..drawRRect(_box(-17, -12, 3, 23, 4), s)
    ..drawLine(const Offset(-10, -8), const Offset(-4, -8), s)
    ..drawCircle(const Offset(-7, 18.5), 1.4, f)
    ..drawPath(
      _union(
        Path()..addRRect(_box(4, -23, 23, -9, 6)),
        Path()
          ..moveTo(8, -10)
          ..lineTo(6, -4)
          ..lineTo(13, -10)
          ..close(),
      ),
      s,
    );
  for (final x in <double>[9.5, 13.5, 17.5]) {
    c.drawCircle(Offset(x, -16), 1.3, f);
  }
}

void _pin(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(0, 22)
      ..cubicTo(-5, 13, -15, 5, -15, -6)
      ..arcToPoint(const Offset(15, -6), radius: const Radius.circular(15))
      ..cubicTo(15, 5, 5, 13, 0, 22)
      ..close(),
    s,
  )
  ..drawCircle(const Offset(0, -6), 5, s);

void _clock(Canvas c, Paint s, Paint f) => c
  ..drawCircle(const Offset(0, 2), 15, s)
  ..drawPath(
    Path()
      ..moveTo(0, 2)
      ..lineTo(0, -7)
      ..moveTo(0, 2)
      ..lineTo(6, 6)
      ..moveTo(-9, 15)
      ..lineTo(-13, 21)
      ..moveTo(9, 15)
      ..lineTo(13, 21)
      ..moveTo(0, -13)
      ..lineTo(0, -17)
      ..moveTo(-3, -17)
      ..lineTo(3, -17),
    s,
  )
  ..drawPath(
    Path()
      ..addArc(
        Rect.fromCircle(center: const Offset(-12, -12), radius: 6),
        math.pi * 0.75,
        math.pi,
      )
      ..close()
      ..addArc(
        Rect.fromCircle(center: const Offset(12, -12), radius: 6),
        math.pi * 1.25,
        math.pi,
      )
      ..close(),
    s,
  )
  ..drawCircle(const Offset(0, 2), 1.2, f);

void _envelope(Canvas c, Paint s, Paint f) => c
  ..drawRRect(_box(-21, -14, 21, 15, 3), s)
  ..drawPath(
    Path()
      ..moveTo(-20, -12)
      ..lineTo(0, 3)
      ..lineTo(20, -12)
      ..moveTo(-20, 13)
      ..lineTo(-7, -2)
      ..moveTo(20, 13)
      ..lineTo(7, -2),
    s,
  );

void _camera(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    _union(
      Path()..addRRect(_box(-21, -10, 21, 17, 5)),
      Path()
        ..moveTo(-9, -9)
        ..lineTo(-6, -16)
        ..lineTo(6, -16)
        ..lineTo(9, -9)
        ..close(),
    ),
    s,
  )
  ..drawCircle(const Offset(0, 3), 8.5, s)
  ..drawCircle(const Offset(0, 3), 4, s)
  ..drawCircle(const Offset(15, -4), 1.6, f);

void _scissors(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(-6, 9)
      ..lineTo(7, -23)
      ..lineTo(1.5, -1)
      ..close()
      ..moveTo(6, 9)
      ..lineTo(-7, -23)
      ..lineTo(-1.5, -1)
      ..close(),
    s,
  )
  ..drawCircle(const Offset(-9, 15), 6, s)
  ..drawCircle(const Offset(9, 15), 6, s)
  ..drawCircle(const Offset(0, -3), 1.5, f);

void _cap(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(0, -15)
      ..lineTo(23, -5)
      ..lineTo(0, 5)
      ..lineTo(-23, -5)
      ..close()
      ..moveTo(-13, 0)
      ..lineTo(-13, 9)
      ..cubicTo(-13, 17, 13, 17, 13, 9)
      ..lineTo(13, 0)
      ..moveTo(0, -5)
      ..lineTo(17, 1)
      ..lineTo(17, 13),
    s,
  )
  ..drawCircle(const Offset(17, 15.5), 2.2, f);

void _pot(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(-17, -3)
      ..lineTo(-17, 13)
      ..quadraticBezierTo(-17, 20, -10, 20)
      ..lineTo(10, 20)
      ..quadraticBezierTo(17, 20, 17, 13)
      ..lineTo(17, -3)
      ..moveTo(-21, -4)
      ..lineTo(21, -4)
      ..moveTo(-18, -4)
      ..cubicTo(-18, -14, 18, -14, 18, -4)
      ..moveTo(-17, 3)
      ..lineTo(-22, 3)
      ..moveTo(17, 3)
      ..lineTo(22, 3)
      ..moveTo(-9, 8)
      ..lineTo(-4, 8),
    s,
  )
  ..drawCircle(const Offset(0, -14.5), 2.5, s);

void _car(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(-18.5, 9)
      ..lineTo(-23, 9)
      ..lineTo(-23, 2)
      ..quadraticBezierTo(-23, -2, -18, -3)
      ..lineTo(-12, -13)
      ..lineTo(10, -13)
      ..lineTo(16, -3)
      ..quadraticBezierTo(23, -2, 23, 3)
      ..lineTo(23, 9)
      ..lineTo(18.5, 9)
      ..moveTo(-7.5, 9)
      ..lineTo(7.5, 9)
      ..moveTo(-9, -10)
      ..lineTo(-13, -4)
      ..lineTo(-1, -4)
      ..lineTo(-1, -10)
      ..close()
      ..moveTo(2, -10)
      ..lineTo(2, -4)
      ..lineTo(12, -4)
      ..lineTo(8, -10)
      ..close(),
    s,
  )
  ..drawCircle(const Offset(-13, 10), 5.5, s)
  ..drawCircle(const Offset(13, 10), 5.5, s);

void _bicycle(Canvas c, Paint s, Paint f) => c
  ..drawCircle(const Offset(-13, 9), 9, s)
  ..drawCircle(const Offset(13, 9), 9, s)
  ..drawPath(
    Path()
      ..moveTo(-13, 9)
      ..lineTo(-5, -6)
      ..lineTo(9, -6)
      ..lineTo(13, 9)
      ..moveTo(-13, 9)
      ..lineTo(1, 9)
      ..lineTo(9, -6)
      ..moveTo(1, 9)
      ..lineTo(-5, -6)
      ..lineTo(-6, -11)
      ..moveTo(-10, -11)
      ..lineTo(-2, -11)
      ..moveTo(9, -6)
      ..lineTo(7, -13)
      ..lineTo(13, -14),
    s,
  );

void _bulb(Canvas c, Paint s, Paint f) => c.drawPath(
  Path()
    ..moveTo(-6, 9)
    ..cubicTo(-6, 3, -14, -1, -14, -9)
    ..arcToPoint(const Offset(14, -9), radius: const Radius.circular(14))
    ..cubicTo(14, -1, 6, 3, 6, 9)
    ..close()
    ..moveTo(-5, 13)
    ..lineTo(5, 13)
    ..moveTo(-3, 17)
    ..lineTo(3, 17)
    ..moveTo(-3, 4)
    ..lineTo(-3, -3)
    ..lineTo(0, -7)
    ..lineTo(3, -3)
    ..lineTo(3, 4),
  s,
);

void _plant(Canvas c, Paint s, Paint f) => c
  ..drawRRect(_box(-14, 0, 14, 5, 1.5), s)
  ..drawPath(
    Path()
      ..moveTo(-12, 5)
      ..lineTo(-9, 22)
      ..lineTo(9, 22)
      ..lineTo(12, 5)
      ..moveTo(0, 0)
      ..lineTo(0, -9)
      ..moveTo(0, -4)
      ..cubicTo(-6, -4, -15, -9, -16, -21)
      ..cubicTo(-6, -20, -1, -12, 0, -4)
      ..moveTo(0, -8)
      ..cubicTo(5, -9, 14, -12, 16, -22)
      ..cubicTo(6, -21, 1, -15, 0, -8),
    s,
  );

void _gift(Canvas c, Paint s, Paint f) => c
  ..drawRRect(_box(-16, -4, 16, 21, 2), s)
  ..drawRRect(_box(-19, -11, 19, -4, 2), s)
  ..drawPath(
    Path()
      ..moveTo(-3, -4)
      ..lineTo(-3, 21)
      ..moveTo(3, -4)
      ..lineTo(3, 21)
      ..moveTo(0, -11)
      ..cubicTo(-5, -22, -17, -19, -9, -11)
      ..moveTo(0, -11)
      ..cubicTo(5, -22, 17, -19, 9, -11),
    s,
  );

void _bigHeart(Canvas c, Paint s, Paint f) => c
  ..drawPath(_heart(const Offset(0, 1), 19), s)
  ..drawArc(
    Rect.fromCircle(center: const Offset(-8, -5), radius: 6),
    math.pi * 1.05,
    math.pi * 0.45,
    false,
    s,
  );

void _chats(Canvas c, Paint s, Paint f) {
  c
    ..drawPath(
      _union(
        Path()..addRRect(_box(-22, -21, 4, -3, 8)),
        Path()
          ..moveTo(-15, -5)
          ..lineTo(-19, 3)
          ..lineTo(-8, -5)
          ..close(),
      ),
      s,
    )
    ..drawPath(
      _union(
        Path()..addRRect(_box(-2, 1, 22, 17, 7)),
        Path()
          ..moveTo(15, 15)
          ..lineTo(19, 22)
          ..lineTo(9, 16)
          ..close(),
      ),
      s,
    )
    ..drawLine(const Offset(4, 7), const Offset(16, 7), s)
    ..drawLine(const Offset(4, 11.5), const Offset(12, 11.5), s);
  for (final x in <double>[-15, -9, -3]) {
    c.drawCircle(Offset(x, -12), 1.4, f);
  }
}

void _note(Canvas c, Paint s, Paint f) {
  c.drawPath(
    Path()
      ..moveTo(-6, 12)
      ..lineTo(-6, -15)
      ..lineTo(15, -20)
      ..lineTo(15, 7)
      ..moveTo(-6, -9)
      ..lineTo(15, -14),
    s,
  );
  for (final at in <Offset>[const Offset(-11, 13), const Offset(10, 8)]) {
    c
      ..save()
      ..translate(at.dx, at.dy)
      ..rotate(-0.35)
      ..drawOval(Rect.fromCenter(center: Offset.zero, width: 11, height: 8), s)
      ..restore();
  }
}

/// The cowrie: Meet's currency, and money in this part of the world long
/// before either.
void _cowrie(Canvas c, Paint s, Paint f) {
  c
    ..save()
    ..rotate(0.5)
    ..drawOval(Rect.fromCenter(center: Offset.zero, width: 28, height: 40), s)
    ..drawPath(
      Path()
        ..moveTo(0, -15)
        ..cubicTo(-4, -6, -4, 6, 0, 15)
        ..cubicTo(3, 6, 3, -6, 0, -15),
      s,
    );
  for (var y = -9.0; y <= 9; y += 4.5) {
    c
      ..drawLine(Offset(-2.8, y), Offset(-6.5, y), s)
      ..drawLine(Offset(2.4, y), Offset(6, y), s);
  }
  c.restore();
}

void _balloon(Canvas c, Paint s, Paint f) => c
  ..drawPath(
    Path()
      ..moveTo(0, 7)
      ..cubicTo(-17, 3, -16, -22, 0, -22)
      ..cubicTo(16, -22, 17, 3, 0, 7)
      ..close()
      ..moveTo(-2.5, 10)
      ..lineTo(0, 7)
      ..lineTo(2.5, 10)
      ..close()
      ..moveTo(0, 10)
      ..cubicTo(-5, 14, 5, 18, 0, 23),
    s,
  )
  ..drawArc(
    Rect.fromCircle(center: const Offset(-4, -12), radius: 5),
    math.pi * 1.05,
    math.pi * 0.45,
    false,
    s,
  );

void _smiley(Canvas c, Paint s, Paint f) => c
  ..drawCircle(Offset.zero, 17, s)
  ..drawCircle(const Offset(-6, -5), 1.9, f)
  ..drawCircle(const Offset(6, -5), 1.9, f)
  ..drawArc(
    Rect.fromCircle(center: const Offset(0, 1), radius: 9),
    0.35,
    math.pi - 0.7,
    false,
    s,
  );

/// An event ticket: Meet's meet-ups.
void _ticket(Canvas c, Paint s, Paint f) {
  c
    ..save()
    ..rotate(-0.25)
    ..drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRRect(_box(-22, -13, 22, 13, 3)),
        Path()
          ..addOval(Rect.fromCircle(center: const Offset(-22, 0), radius: 4.5))
          ..addOval(Rect.fromCircle(center: const Offset(22, 0), radius: 4.5)),
      ),
      s,
    )
    ..drawPath(_star(const Offset(-6, 0), 6.5, 2.8), s);
  for (var y = -10.0; y <= 8; y += 4.5) {
    c.drawLine(Offset(9, y), Offset(9, y + 2.2), s);
  }
  c.restore();
}
