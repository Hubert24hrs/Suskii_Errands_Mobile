import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// A flat, painted portrait for the demo world: the mock backend's Meet
/// people carry `illustration:` paths instead of object paths, and
/// [SNetworkPhoto] draws them with this rather than fetching anything. They
/// are drawn shapes in Suskii's colours, deliberately not photographs, so a
/// demo build never shows a real person's face (meet copy rules).
///
/// The path is `illustration:<skin>.<hair>.<hairColour>.<outfit>.<scene>.
/// <pose>.<accessory>`, seven small integers. The person's traits stay the
/// same across their photos; the scene, pose and accessory change.
@immutable
class SMeetIllustrationSpec {
  const SMeetIllustrationSpec({
    required this.skin,
    required this.hair,
    required this.hairColour,
    required this.outfit,
    required this.scene,
    required this.pose,
    required this.accessory,
  });

  static const String prefix = 'illustration:';

  final int skin;
  final int hair;
  final int hairColour;
  final int outfit;
  final int scene;
  final int pose;
  final int accessory;

  static bool handles(String path) => path.startsWith(prefix);

  /// Null when [path] is not an illustration path or is malformed.
  static SMeetIllustrationSpec? tryParse(String path) {
    if (!handles(path)) return null;
    final parts = path.substring(prefix.length).split('.');
    if (parts.length != 7) return null;
    final n = <int>[];
    for (final p in parts) {
      final v = int.tryParse(p);
      if (v == null || v < 0) return null;
      n.add(v);
    }
    return SMeetIllustrationSpec(
      skin: n[0],
      hair: n[1],
      hairColour: n[2],
      outfit: n[3],
      scene: n[4],
      pose: n[5],
      accessory: n[6],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SMeetIllustrationSpec &&
      other.skin == skin &&
      other.hair == hair &&
      other.hairColour == hairColour &&
      other.outfit == outfit &&
      other.scene == scene &&
      other.pose == pose &&
      other.accessory == accessory;

  @override
  int get hashCode =>
      Object.hash(skin, hair, hairColour, outfit, scene, pose, accessory);
}

/// Draws an [SMeetIllustrationSpec].
class SMeetIllustration extends StatelessWidget {
  const SMeetIllustration({super.key, required this.spec});

  final SMeetIllustrationSpec spec;

  @override
  Widget build(BuildContext context) =>
      SizedBox.expand(child: CustomPaint(painter: _PortraitPainter(spec)));
}

const List<Color> _skins = <Color>[
  Color(0xFF3F2518),
  Color(0xFF5A3522),
  Color(0xFF6B4029),
  Color(0xFF7E4D2F),
  Color(0xFF915B37),
  Color(0xFFA86C42),
  Color(0xFFC0855A),
  Color(0xFFD7A174),
];

const List<Color> _hairColours = <Color>[
  Color(0xFF140E0B),
  Color(0xFF2A1A12),
  Color(0xFF4B2E1F),
  Color(0xFF7A4A26),
];

const List<Color> _outfits = <Color>[
  Color(0xFFFF4D2E),
  Color(0xFF3D8BFF),
  Color(0xFFFFC24B),
  Color(0xFF1FB57A),
  Color(0xFF9B5CFF),
  Color(0xFFF4EFE8),
  Color(0xFF14254F),
  Color(0xFFFF7FA0),
];

/// Background scenes: a gradient and the colour of its shapes.
const List<(List<Color>, Color)> _scenes = <(List<Color>, Color)>[
  (
    <Color>[Color(0xFFFF7F1F), Color(0xFFFF4D2E), Color(0xFF6E1B4F)],
    Color(0x40FFE3B0),
  ),
  (
    <Color>[Color(0xFF0B6E7A), Color(0xFF3D8BFF), Color(0xFF0B1636)],
    Color(0x3393E7FF),
  ),
  (
    <Color>[Color(0xFF5B2BC9), Color(0xFFFF5C8A), Color(0xFF2A0E45)],
    Color(0x33FFD0E4),
  ),
  (
    <Color>[Color(0xFF16774F), Color(0xFF9CCF5E), Color(0xFF0B3A28)],
    Color(0x33E8FFC4),
  ),
  (
    <Color>[Color(0xFF0B1636), Color(0xFF2E4A9E), Color(0xFF050B18)],
    Color(0x55FFD27A),
  ),
  (
    <Color>[Color(0xFFFFB36B), Color(0xFFFF7F1F), Color(0xFF8A2A12)],
    Color(0x40FFF4D6),
  ),
];

class _PortraitPainter extends CustomPainter {
  _PortraitPainter(this.s);

  final SMeetIllustrationSpec s;

  Color _darker(Color c, double t) =>
      Color.lerp(c, const Color(0xFF000000), t)!;
  Color _lighter(Color c, double t) =>
      Color.lerp(c, const Color(0xFFFFFFFF), t)!;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipRect(rect);

    _scene(canvas, size);

    // Framing by pose: as taken, closer, or further away and off-centre.
    final pose = s.pose % 3;
    final scale = switch (pose) {
      1 => 1.25,
      2 => 0.86,
      _ => 1.0,
    };
    final cx =
        w *
        switch (pose) {
          1 => 0.47,
          2 => 0.56,
          _ => 0.5,
        };
    final unit = math.min(w, h * 0.72);
    final r = unit * 0.2 * scale;
    final headY = h * (pose == 1 ? 0.42 : 0.4);
    final tilt = pose == 2 ? -0.06 : (pose == 1 ? 0.04 : 0.0);

    final skin = _skins[s.skin % _skins.length];
    final hairC = _hairColours[s.hairColour % _hairColours.length];
    final outfit = _outfits[s.outfit % _outfits.length];
    final hair = s.hair % 8;

    canvas.save();
    canvas.translate(cx, headY);
    canvas.rotate(tilt);

    _body(canvas, r, h - headY, skin, outfit);
    _hairBack(canvas, r, hair, hairC);
    // Ears, then the head over them.
    final skinPaint = Paint()..color = skin;
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(-r * 0.98, r * 0.05),
        width: r * 0.32,
        height: r * 0.44,
      ),
      skinPaint,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(r * 0.98, r * 0.05),
        width: r * 0.32,
        height: r * 0.44,
      ),
      skinPaint,
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: r * 2, height: r * 2.36),
      skinPaint,
    );
    // A soft shade down one side, so the face reads as round.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(r * 0.55, r * 0.1),
        width: r * 0.9,
        height: r * 2.0,
      ),
      Paint()..color = _darker(skin, 0.18).withValues(alpha: 0.35),
    );
    if (s.accessory % 3 == 1) _earrings(canvas, r);
    _face(canvas, r, skin);
    _hairFront(canvas, r, hair, hairC);
    if (s.accessory % 3 == 2) _glasses(canvas, r);
    canvas.restore();
    canvas.restore();
  }

  void _scene(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final (colours, shape) = _scenes[s.scene % _scenes.length];
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colours,
          stops: const <double>[0, 0.55, 1],
        ).createShader(Offset.zero & size),
    );
    final p = Paint()..color = shape;
    switch (s.scene % 3) {
      case 0:
        // A low sun.
        canvas.drawCircle(Offset(w * 0.78, h * 0.2), w * 0.22, p);
        canvas.drawCircle(
          Offset(w * 0.78, h * 0.2),
          w * 0.34,
          Paint()..color = shape.withValues(alpha: shape.a * 0.4),
        );
      case 1:
        // Lights out of focus.
        final rnd = math.Random(s.scene * 31 + s.pose * 7 + s.outfit);
        for (var i = 0; i < 14; i++) {
          canvas.drawCircle(
            Offset(rnd.nextDouble() * w, rnd.nextDouble() * h * 0.7),
            w * (0.03 + rnd.nextDouble() * 0.07),
            p,
          );
        }
      default:
        // An arch behind the sitter.
        final arch = Path()
          ..moveTo(w * 0.12, h)
          ..lineTo(w * 0.12, h * 0.38)
          ..arcToPoint(
            Offset(w * 0.88, h * 0.38),
            radius: Radius.circular(w * 0.38),
          )
          ..lineTo(w * 0.88, h)
          ..close();
        canvas.drawPath(arch, p);
    }
  }

  void _body(Canvas canvas, double r, double below, Color skin, Color outfit) {
    // Neck.
    canvas.drawRect(
      Rect.fromLTRB(-r * 0.38, r * 0.7, r * 0.38, r * 1.75),
      Paint()..color = _darker(skin, 0.1),
    );
    // Shoulders and chest, running off the bottom of the frame.
    final top = r * 1.55;
    final body = RRect.fromRectAndCorners(
      Rect.fromLTRB(-r * 2.5, top, r * 2.5, below + r * 2),
      topLeft: Radius.circular(r * 1.5),
      topRight: Radius.circular(r * 1.5),
    );
    canvas.drawRRect(body, Paint()..color = outfit);
    // A neckline.
    final neckline = Path()
      ..moveTo(-r * 0.62, top)
      ..quadraticBezierTo(0, top + r * 0.95, r * 0.62, top)
      ..close();
    canvas.drawPath(neckline, Paint()..color = _darker(skin, 0.1));
    // Ankara-style dots on some outfits.
    if (s.outfit % 3 == 0) {
      final dot = Paint()
        ..color = _lighter(outfit, 0.55).withValues(alpha: 0.7);
      for (var row = 0; row < 4; row++) {
        for (var col = -5; col <= 5; col++) {
          final x = col * r * 0.46 + (row.isOdd ? r * 0.23 : 0);
          final y = top + r * 0.55 + row * r * 0.42;
          if (x.abs() < r * 0.7 && y < top + r * 0.9) continue;
          canvas.drawCircle(Offset(x, y), r * 0.08, dot);
        }
      }
    }
  }

  void _hairBack(Canvas canvas, double r, int hair, Color c) {
    final p = Paint()..color = c;
    switch (hair) {
      case 1: // Afro.
        canvas.drawCircle(Offset(0, -r * 0.32), r * 1.42, p);
      case 2: // Long braids.
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(-r * 1.22, -r * 0.9, r * 1.22, r * 2.4),
            Radius.circular(r * 0.6),
          ),
          p,
        );
      case 7: // Bob.
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(-r * 1.2, -r * 1.2, r * 1.2, r * 0.95),
            Radius.circular(r * 0.9),
          ),
          p,
        );
      case 3: // Bun on top.
        canvas.drawCircle(Offset(0, -r * 1.42), r * 0.52, p);
    }
  }

  void _hairFront(Canvas canvas, double r, int hair, Color c) {
    final p = Paint()..color = c;
    final crown = Rect.fromCenter(
      center: Offset(0, -r * 0.2),
      width: r * 2.12,
      height: r * 2.2,
    );
    switch (hair) {
      case 0: // Short crop.
        canvas.drawPath(_cap(crown, r), p);
      case 1: // Afro: a hairline over the brow.
        canvas.drawPath(_cap(crown, r), p);
      case 2: // Braids: parted hairline and the plaits' lines.
        canvas.drawPath(_cap(crown, r), p);
        final line = Paint()
          ..color = _lighter(c, 0.18)
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * 0.05;
        for (var i = 0; i < 5; i++) {
          final x = -r * 1.12 + i * r * 0.05;
          canvas.drawLine(Offset(x, r * 0.2), Offset(x, r * 2.3), line);
          canvas.drawLine(Offset(-x, r * 0.2), Offset(-x, r * 2.3), line);
        }
      case 3: // Bun: swept back.
        canvas.drawPath(_cap(crown, r), p);
      case 4: // Headwrap.
        final wrap = Paint()
          ..color = _outfits[(s.outfit + 3) % _outfits.length];
        final path = Path()
          ..moveTo(-r * 1.1, -r * 0.25)
          ..quadraticBezierTo(-r * 1.5, -r * 1.9, 0, -r * 2.05)
          ..quadraticBezierTo(r * 1.7, -r * 1.9, r * 1.12, -r * 0.25)
          ..quadraticBezierTo(0, -r * 0.62, -r * 1.1, -r * 0.25)
          ..close();
        canvas.drawPath(path, wrap);
        canvas.drawPath(
          Path()
            ..moveTo(r * 0.2, -r * 1.95)
            ..quadraticBezierTo(r * 1.3, -r * 2.5, r * 1.5, -r * 1.5)
            ..quadraticBezierTo(r * 0.9, -r * 1.6, r * 0.2, -r * 1.95),
          Paint()..color = _darker(wrap.color, 0.15),
        );
      case 5: // Low cut.
        canvas.drawArc(
          crown,
          math.pi * 1.08,
          math.pi * 0.84,
          true,
          p..color = c.withValues(alpha: 0.85),
        );
      case 6: // Short twists.
        canvas.drawPath(_cap(crown, r), p);
        for (var i = 0; i < 9; i++) {
          final a = math.pi * (1.05 + i * 0.1);
          canvas.drawCircle(
            Offset(math.cos(a) * r * 1.08, -r * 0.2 + math.sin(a) * r * 1.12),
            r * 0.22,
            p,
          );
        }
      case 7: // Bob with a fringe.
        canvas.drawPath(_cap(crown, r), p);
        canvas.drawRect(
          Rect.fromLTRB(-r * 0.95, -r * 0.85, r * 0.6, -r * 0.5),
          p,
        );
    }
  }

  /// The top of the head with a hairline that dips at the temples and rises
  /// over the forehead, rather than a straight cut.
  Path _cap(Rect crown, double r) {
    final y = crown.center.dy + r * 0.05;
    return Path()
      ..moveTo(crown.left, y)
      ..arcTo(crown, math.pi, math.pi, false)
      ..lineTo(crown.right, y)
      ..quadraticBezierTo(0, y - r * 0.7, crown.left, y)
      ..close();
  }

  void _face(Canvas canvas, double r, Color skin) {
    final ink = Paint()..color = const Color(0xFF1B0F0A);
    final eyeY = -r * 0.02;
    for (final x in <double>[-r * 0.38, r * 0.38]) {
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(x, eyeY),
          width: r * 0.2,
          height: r * 0.26,
        ),
        ink,
      );
      canvas.drawCircle(
        Offset(x + r * 0.04, eyeY - r * 0.05),
        r * 0.04,
        Paint()..color = const Color(0xCCFFFFFF),
      );
    }
    final brow = Paint()
      ..color = const Color(0xFF1B0F0A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = r * 0.07
      ..strokeCap = StrokeCap.round;
    for (final x in <double>[-r * 0.38, r * 0.38]) {
      canvas.drawArc(
        Rect.fromCenter(
          center: Offset(x, eyeY - r * 0.2),
          width: r * 0.4,
          height: r * 0.2,
        ),
        math.pi * 1.15,
        math.pi * 0.7,
        false,
        brow,
      );
    }
    // Nose.
    canvas.drawArc(
      Rect.fromCenter(
        center: Offset(0, r * 0.28),
        width: r * 0.3,
        height: r * 0.18,
      ),
      0.2,
      math.pi - 0.4,
      false,
      Paint()
        ..color = _darker(skin, 0.3)
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.05
        ..strokeCap = StrokeCap.round,
    );
    // Cheeks.
    final blush = Paint()..color = const Color(0x33FF4D2E);
    canvas.drawCircle(Offset(-r * 0.58, r * 0.36), r * 0.16, blush);
    canvas.drawCircle(Offset(r * 0.58, r * 0.36), r * 0.16, blush);
    // A smile: open on the second photo, closed otherwise.
    final mouth = Rect.fromCenter(
      center: Offset(0, r * 0.5),
      width: r * 0.62,
      height: r * 0.4,
    );
    if (s.pose % 3 == 1) {
      canvas.drawArc(
        mouth,
        0,
        math.pi,
        true,
        Paint()..color = const Color(0xFF5A1A14),
      );
      canvas.drawArc(
        Rect.fromCenter(
          center: Offset(0, r * 0.5),
          width: r * 0.5,
          height: r * 0.14,
        ),
        0,
        math.pi,
        true,
        Paint()..color = const Color(0xFFFFFFFF),
      );
    } else {
      canvas.drawArc(
        mouth,
        0.25,
        math.pi - 0.5,
        false,
        Paint()
          ..color = const Color(0xFF5A1A14)
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * 0.07
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  void _earrings(Canvas canvas, double r) {
    final gold = Paint()..color = const Color(0xFFFFC24B);
    canvas.drawCircle(Offset(-r * 1.0, r * 0.38), r * 0.1, gold);
    canvas.drawCircle(Offset(r * 1.0, r * 0.38), r * 0.1, gold);
  }

  void _glasses(Canvas canvas, double r) {
    final frame = Paint()
      ..color = const Color(0xFF14110F)
      ..style = PaintingStyle.stroke
      ..strokeWidth = r * 0.07;
    final lens = Paint()..color = const Color(0x5514254F);
    for (final x in <double>[-r * 0.4, r * 0.4]) {
      final rr = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(x, -r * 0.02),
          width: r * 0.62,
          height: r * 0.46,
        ),
        Radius.circular(r * 0.16),
      );
      canvas.drawRRect(rr, lens);
      canvas.drawRRect(rr, frame);
    }
    canvas.drawLine(
      Offset(-r * 0.09, -r * 0.05),
      Offset(r * 0.09, -r * 0.05),
      frame,
    );
  }

  @override
  bool shouldRepaint(_PortraitPainter oldDelegate) => oldDelegate.s != s;
}
