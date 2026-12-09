import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../tokens/radius.dart';
import '../../tokens/typography.dart';
import '../sticker_flood.dart';

/// The way into Suskii Meet from the errands home (owner, 2026-12-08): a
/// lavender card with a crowd drawn faintly across it, the name and tagline
/// in the middle and stickers pouring in round them ([SStickerFlood]). The
/// stickers flow round the words and never cover them; a finger pushes them
/// aside, and holding it down pours more.
///
/// It keeps its own colours in light and dark, as a picture does. The
/// crowd is drawn here, line by line, so no person in it is anybody.
class SMeetBanner extends StatelessWidget {
  const SMeetBanner({
    required this.title,
    required this.tagline,
    required this.onTap,
    super.key,
    this.hint,
    this.animate = true,
  });

  final String title;
  final String tagline;
  final VoidCallback onTap;

  /// Read after the label by a screen reader.
  final String? hint;

  /// False shows the stickers settled, with no pour and no physics.
  final bool animate;

  static const Color _navy = Color(0xFF1C1B4D);
  static const Color _violet = Color(0xFF5B21B6);
  static const Color _pink = Color(0xFFFF2E88);

  @override
  Widget build(BuildContext context) {
    // The words grow a little with the reader's text size, within the card.
    final grow = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.15);
    final direction = Directionality.of(context);
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final headline = _Headline.measure(
            constraints.biggest,
            title,
            tagline,
            grow,
            direction,
          );
          return Semantics(
            button: true,
            label: '$title. $tagline',
            hint: hint,
            onTap: onTap,
            excludeSemantics: true,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(SRadius.lg),
              child: SStickerFlood(
                obstacle: headline.obstacle,
                animate: animate,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    const RepaintBoundary(
                      child: CustomPaint(painter: _CrowdPainter()),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: headline.top,
                      child: _HeadlineView(
                        headline: headline,
                        title: title,
                        tagline: tagline,
                      ),
                    ),
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        onTap: onTap,
                        // A long press pours stickers instead of opening Meet.
                        onLongPress: () {},
                        splashColor: _violet.withValues(alpha: 0.12),
                        highlightColor: _violet.withValues(alpha: 0.06),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

TextStyle _titleStyle(double size) => TextStyle(
  fontFamily: STypography.displayFamily,
  package: STypography.package,
  fontSize: size,
  fontWeight: FontWeight.w800,
  height: 1.1,
  letterSpacing: -0.02 * size,
  color: SMeetBanner._navy,
);

TextStyle _taglineStyle(double size) => TextStyle(
  fontFamily: STypography.bodyFamily,
  package: STypography.package,
  fontSize: size,
  fontWeight: FontWeight.w800,
  height: 1.2,
  color: SMeetBanner._violet,
);

/// Where the words sit and how big they are, measured once per size so the
/// stickers can be told exactly what to flow round.
class _Headline {
  const _Headline({
    required this.titleSize,
    required this.taglineSize,
    required this.titleWidth,
    required this.titleHeight,
    required this.taglineWidth,
    required this.spark,
    required this.swoosh,
    required this.gap,
    required this.top,
    required this.obstacle,
  });

  final double titleSize;
  final double taglineSize;
  final double titleWidth;
  final double titleHeight;
  final double taglineWidth;
  final double spark;
  final double swoosh;
  final double gap;
  final double top;
  final RRect obstacle;

  static _Headline measure(
    Size size,
    String title,
    String tagline,
    double grow,
    TextDirection direction,
  ) {
    final w = size.width;
    final h = size.height;
    TextPainter lay(String text, TextStyle style) => TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      maxLines: 1,
    )..layout();

    final spark = h * 0.1;
    final sparkGap = h * 0.025;
    var titleSize = h * 0.165 * grow;
    var titleText = lay(title, _titleStyle(titleSize));
    final roomForTitle = w * 0.7 - 2 * (spark + sparkGap);
    if (titleText.width > roomForTitle) {
      titleSize *= roomForTitle / titleText.width;
      titleText.dispose();
      titleText = lay(title, _titleStyle(titleSize));
    }
    var taglineSize = h * 0.088 * grow;
    var taglineText = lay(tagline, _taglineStyle(taglineSize));
    if (taglineText.width > w * 0.68) {
      taglineSize *= w * 0.68 / taglineText.width;
      taglineText.dispose();
      taglineText = lay(tagline, _taglineStyle(taglineSize));
    }
    final gap = h * 0.012;
    final swoosh = h * 0.07;
    final blockWidth = math.max(
      titleText.width + 2 * (spark + sparkGap),
      taglineText.width,
    );
    final blockHeight = titleText.height + gap + taglineText.height + swoosh;
    // A little below the middle: the deeper floor holds the pool.
    final top = (h - blockHeight) * 0.52;
    final pad = h * 0.03;
    final headline = _Headline(
      titleSize: titleSize,
      taglineSize: taglineSize,
      titleWidth: titleText.width,
      titleHeight: titleText.height,
      taglineWidth: taglineText.width,
      spark: spark,
      swoosh: swoosh,
      gap: gap,
      top: top,
      // Open to the top, so the stickers come down the sides and pool
      // underneath, framing the words as the owner's picture does.
      obstacle: RRect.fromLTRBR(
        (w - blockWidth) / 2 - pad,
        -2 * h,
        (w + blockWidth) / 2 + pad,
        top + blockHeight + pad,
        Radius.circular(h * 0.12),
      ),
    );
    titleText.dispose();
    taglineText.dispose();
    return headline;
  }
}

class _HeadlineView extends StatelessWidget {
  const _HeadlineView({
    required this.headline,
    required this.title,
    required this.tagline,
  });

  final _Headline headline;
  final String title;
  final String tagline;

  @override
  Widget build(BuildContext context) {
    final sparkSize = Size(headline.spark, headline.titleHeight * 0.9);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            CustomPaint(size: sparkSize, painter: const _Sparks(left: true)),
            SizedBox(width: headline.spark * 0.25),
            Text(
              title,
              maxLines: 1,
              textScaler: TextScaler.noScaling,
              style: _titleStyle(headline.titleSize),
            ),
            SizedBox(width: headline.spark * 0.25),
            CustomPaint(size: sparkSize, painter: const _Sparks(left: false)),
          ],
        ),
        SizedBox(height: headline.gap),
        Text(
          tagline,
          maxLines: 1,
          textScaler: TextScaler.noScaling,
          style: _taglineStyle(headline.taglineSize),
        ),
        CustomPaint(
          size: Size(headline.taglineWidth * 0.62, headline.swoosh),
          painter: const _Swoosh(),
        ),
      ],
    );
  }
}

/// Three strokes either side of the name, like a shout.
class _Sparks extends CustomPainter {
  const _Sparks({required this.left});

  final bool left;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = SMeetBanner._pink
      ..strokeWidth = size.width * 0.16
      ..strokeCap = StrokeCap.round;
    Offset at(double x, double y) =>
        Offset((left ? x : 1 - x) * size.width, y * size.height);
    canvas
      ..drawLine(at(0.78, 0.3), at(0.3, 0.06), paint)
      ..drawLine(at(0.7, 0.52), at(0.08, 0.5), paint)
      ..drawLine(at(0.78, 0.74), at(0.3, 0.96), paint);
  }

  @override
  bool shouldRepaint(_Sparks old) => old.left != left;
}

/// A hand-drawn underline.
class _Swoosh extends CustomPainter {
  const _Swoosh();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    canvas.drawPath(
      Path()
        ..moveTo(w * 0.02, h * 0.62)
        ..quadraticBezierTo(w * 0.5, h * 0.28, w * 0.98, h * 0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = SMeetBanner._pink
        ..strokeWidth = h * 0.34
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_Swoosh old) => false;
}

/// The lavender ground and the crowd on it: rows of people drawn in faint
/// lines, the back rows smaller, each one hiding the shoulders behind.
class _CrowdPainter extends CustomPainter {
  const _CrowdPainter();

  static const Color _top = Color(0xFFF4F1FE);
  static const Color _bottom = Color(0xFFE5DEFB);
  static const Color _line = Color(0xFFA696DC);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paper = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[_top, _bottom],
      ).createShader(rect);
    canvas.drawRect(rect, paper);
    final h = size.height;
    final random = math.Random(5);
    final crowd = _Crowd(
      canvas,
      paper: paper,
      ink: Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (h * 0.0065).clamp(0.8, 1.6)
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = _line.withValues(alpha: 0.6),
      hair: Paint()..color = _line.withValues(alpha: 0.22),
      dot: Paint()..color = _line.withValues(alpha: 0.7),
    );
    // (neck line as a share of the height, person scale as a share of it)
    const rows = <(double, double)>[
      (0.3, 0.34),
      (0.57, 0.38),
      (0.85, 0.42),
      (1.13, 0.46),
    ];
    for (var r = 0; r < rows.length; r++) {
      final (line, share) = rows[r];
      final s = h * share;
      final step = s * 0.52;
      var x = r.isOdd ? -step * 0.5 : -step * 0.1;
      while (x < size.width + step) {
        crowd.person(
          Offset(
            x + (random.nextDouble() - 0.5) * s * 0.08,
            h * line + (random.nextDouble() - 0.5) * s * 0.06,
          ),
          s * (0.92 + random.nextDouble() * 0.14),
          random.nextInt(8),
        );
        x += step * (0.92 + random.nextDouble() * 0.22);
      }
    }
    // A soft light behind the words.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(size.width / 2, h * 0.5),
        width: size.width * 0.8,
        height: h * 0.62,
      ),
      Paint()
        ..color = const Color(0xDDFFFFFF)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, h * 0.14),
    );
  }

  @override
  bool shouldRepaint(_CrowdPainter old) => false;
}

/// Draws people in faint lines. A person stands with the base of the neck
/// at the given point; `s` is their height from the chin's line up.
class _Crowd {
  _Crowd(
    this.canvas, {
    required this.paper,
    required this.ink,
    required this.hair,
    required this.dot,
  });

  final Canvas canvas;
  final Paint paper;
  final Paint ink;
  final Paint hair;
  final Paint dot;

  void _shape(Path path, Offset at, {Paint? fill}) {
    final placed = path.shift(at);
    if (fill != null) canvas.drawPath(placed, fill);
    canvas.drawPath(placed, ink);
  }

  void person(Offset at, double s, int style) {
    Path p() => Path();
    // Hair that falls behind the head.
    if (style == 1) {
      var afro = p()
        ..addOval(
          Rect.fromCircle(center: Offset(0, -0.42 * s), radius: 0.25 * s),
        );
      for (var k = 0; k <= 8; k++) {
        final a = math.pi * (1.05 + k * 0.9 / 8);
        afro = Path.combine(
          PathOperation.union,
          afro,
          p()..addOval(
            Rect.fromCircle(
              center:
                  Offset(math.cos(a), math.sin(a)) * 0.24 * s +
                  Offset(0, -0.42 * s),
              radius: 0.075 * s,
            ),
          ),
        );
      }
      _shape(afro, at, fill: paper);
      _shape(afro, at, fill: hair);
    }
    final body = p()
      ..moveTo(-0.46 * s, 0.72 * s)
      ..cubicTo(-0.46 * s, 0.24 * s, -0.34 * s, 0.06 * s, -0.09 * s, 0.02 * s)
      ..lineTo(0.09 * s, 0.02 * s)
      ..cubicTo(0.34 * s, 0.06 * s, 0.46 * s, 0.24 * s, 0.46 * s, 0.72 * s)
      ..close();
    _shape(body, at, fill: paper);
    if (style.isEven) {
      _shape(
        p()
          ..moveTo(-0.09 * s, 0.02 * s)
          ..lineTo(0, 0.13 * s)
          ..lineTo(0.09 * s, 0.02 * s),
        at,
      );
    } else {
      _shape(
        p()
          ..moveTo(-0.1 * s, 0.03 * s)
          ..quadraticBezierTo(0, 0.12 * s, 0.1 * s, 0.03 * s),
        at,
      );
    }
    if (style == 3) {
      final long = p()
        ..moveTo(-0.19 * s, -0.3 * s)
        ..cubicTo(-0.25 * s, -0.68 * s, 0.25 * s, -0.68 * s, 0.19 * s, -0.3 * s)
        ..lineTo(0.22 * s, 0.1 * s)
        ..quadraticBezierTo(0, 0.14 * s, -0.22 * s, 0.1 * s)
        ..close();
      _shape(long, at, fill: paper);
      _shape(long, at, fill: hair);
    }
    if (style == 6) {
      for (var k = 0; k < 4; k++) {
        for (final side in <double>[-1, 1]) {
          _shape(
            p()
              ..moveTo(side * (0.05 + 0.035 * k) * s, -0.55 * s)
              ..quadraticBezierTo(
                side * (0.2 + 0.03 * k) * s,
                -0.4 * s,
                side * (0.16 + 0.035 * k) * s,
                (-0.1 + 0.03 * k) * s,
              ),
            at,
          );
        }
      }
    }
    // Neck, ears and head.
    _shape(
      p()..addRect(Rect.fromLTRB(-0.065 * s, -0.2 * s, 0.065 * s, 0.04 * s)),
      at,
      fill: paper,
    );
    for (final side in <double>[-1, 1]) {
      _shape(
        p()..addOval(
          Rect.fromCenter(
            center: Offset(side * 0.165 * s, -0.35 * s),
            width: 0.07 * s,
            height: 0.1 * s,
          ),
        ),
        at,
        fill: paper,
      );
    }
    final head = p()
      ..addOval(
        Rect.fromCenter(
          center: Offset(0, -0.36 * s),
          width: 0.34 * s,
          height: 0.42 * s,
        ),
      );
    _shape(head, at, fill: paper);
    // Hair on top.
    final crop = p()
      ..moveTo(-0.172 * s, -0.38 * s)
      ..cubicTo(-0.19 * s, -0.63 * s, 0.19 * s, -0.63 * s, 0.172 * s, -0.38 * s)
      ..quadraticBezierTo(0.05 * s, -0.49 * s, -0.172 * s, -0.38 * s)
      ..close();
    switch (style) {
      case 0 || 3 || 6 || 7:
        _shape(crop, at, fill: hair);
      case 2:
        _shape(
          p()..addOval(
            Rect.fromCircle(center: Offset(0, -0.61 * s), radius: 0.075 * s),
          ),
          at,
          fill: paper,
        );
        _shape(crop, at, fill: hair);
      case 4:
        _shape(
          p()
            ..moveTo(-0.18 * s, -0.43 * s)
            ..cubicTo(
              -0.18 * s,
              -0.68 * s,
              0.18 * s,
              -0.68 * s,
              0.18 * s,
              -0.43 * s,
            )
            ..close(),
          at,
          fill: paper,
        );
        _shape(
          p()
            ..moveTo(-0.18 * s, -0.43 * s)
            ..lineTo(0.3 * s, -0.43 * s)
            ..quadraticBezierTo(0.3 * s, -0.39 * s, 0.17 * s, -0.395 * s),
          at,
        );
    }
    // The face.
    for (final side in <double>[-1, 1]) {
      canvas.drawCircle(
        at + Offset(side * 0.062 * s, -0.36 * s),
        0.016 * s,
        dot,
      );
    }
    _shape(
      p()
        ..moveTo(-0.06 * s, -0.28 * s)
        ..quadraticBezierTo(0, -0.235 * s, 0.06 * s, -0.28 * s),
      at,
    );
    if (style == 7) {
      for (final side in <double>[-1, 1]) {
        _shape(
          p()..addOval(
            Rect.fromCircle(
              center: Offset(side * 0.065 * s, -0.36 * s),
              radius: 0.05 * s,
            ),
          ),
          at,
        );
      }
      _shape(
        p()
          ..moveTo(-0.015 * s, -0.365 * s)
          ..lineTo(0.015 * s, -0.365 * s),
        at,
      );
    }
    if (style == 5) {
      _shape(
        p()
          ..moveTo(-0.165 * s, -0.36 * s)
          ..cubicTo(
            -0.17 * s,
            -0.12 * s,
            0.17 * s,
            -0.12 * s,
            0.165 * s,
            -0.36 * s,
          )
          ..quadraticBezierTo(0.1 * s, -0.25 * s, 0, -0.26 * s)
          ..quadraticBezierTo(-0.1 * s, -0.25 * s, -0.165 * s, -0.36 * s)
          ..close(),
        at,
        fill: hair,
      );
    }
  }
}
