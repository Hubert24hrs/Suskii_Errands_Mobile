import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// The Christmas season the logo wears its hat in (owner, 2026-12-08): from
/// 1 December to Twelfth Night, 6 January, on the device's own calendar.
abstract final class SHolidaySeason {
  static bool contains(DateTime when) {
    final local = when.toLocal();
    return local.month == 12 || (local.month == 1 && local.day <= 6);
  }
}

/// Whether the holiday decorations are on below this point. The app root
/// turns them on in season; anything outside a scope, such as a test,
/// has none, so nothing a test draws depends on the date it runs.
class SHolidayScope extends InheritedWidget {
  const SHolidayScope({required this.hat, required super.child, super.key});

  final bool hat;

  static bool hatOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SHolidayScope>()?.hat ?? false;

  @override
  bool updateShouldNotify(SHolidayScope oldWidget) => oldWidget.hat != hat;
}

/// Paints the Santa hat into a 100 × 100 box. [swing] turns the tip about the
/// fold, in radians (negative lifts it). The same drawing is the in-app hat,
/// the launcher icon's hat and the website's, so they cannot drift apart.
void paintSantaHat(Canvas canvas, {double swing = 0, bool shadow = false}) {
  if (shadow) {
    canvas.drawPath(
      _Hat.brim.shift(const Offset(0, 4)),
      Paint()
        ..color = const Color(0x59000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.5),
    );
  }
  canvas
    ..drawPath(_Hat.cone, _Hat.coneFill)
    ..drawPath(_Hat.cone, _Hat.redEdge)
    // The fold's shade where the tip lies over the cone.
    ..save()
    ..clipPath(_Hat.cone)
    ..drawCircle(
      const Offset(70, 24),
      12,
      Paint()
        ..color = const Color(0x40000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    )
    ..restore()
    ..save()
    ..translate(_Hat.fold.dx, _Hat.fold.dy)
    ..rotate(swing)
    ..translate(-_Hat.fold.dx, -_Hat.fold.dy)
    ..drawPath(_Hat.tip, _Hat.tipFill)
    ..drawPath(_Hat.tip, _Hat.redEdge)
    ..drawPath(_Hat.pompom, _Hat.pompomFill)
    ..drawPath(_Hat.pompom, _Hat.furEdge)
    ..restore()
    // The brim's shade on the cone above it.
    ..save()
    ..clipPath(_Hat.cone)
    ..drawPath(
      _Hat.brim.shift(const Offset(0, -3)),
      Paint()
        ..color = const Color(0x33000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    )
    ..restore()
    ..drawPath(_Hat.brim, _Hat.brimFill)
    ..drawPath(_Hat.brim, _Hat.furEdge)
    ..drawPath(_Hat.fur, _Hat.furLines);
}

abstract final class _Hat {
  /// The point that sits on the logo: the middle of the brim, a little
  /// above its lower edge.
  static const Offset seat = Offset(50, 84);

  /// The fold the tip swings about.
  static const Offset fold = Offset(66, 18);

  static final Path cone = Path()
    ..moveTo(14, 76)
    ..cubicTo(16, 48, 24, 23, 42, 12)
    ..cubicTo(52, 6, 65, 7, 72, 15)
    ..lineTo(70, 30)
    ..cubicTo(76, 45, 82, 61, 86, 76)
    ..close();

  static final Path tip = Path()
    ..moveTo(58, 10)
    ..cubicTo(68, 4, 80, 9, 87, 19)
    ..cubicTo(91, 26, 93, 35, 94, 44)
    ..lineTo(87, 46)
    ..cubicTo(85, 40, 81, 34, 76, 31)
    ..cubicTo(71, 28, 66, 27, 61, 27)
    ..close();

  static final Path brim = _brim();
  static final Path pompom = _pompom();
  static final Path fur = _furStrokes();

  static Offset _quad(Offset a, Offset c, Offset b, double t) =>
      a * ((1 - t) * (1 - t)) + c * (2 * t * (1 - t)) + b * (t * t);

  static const Offset _topA = Offset(10, 71);
  static const Offset _topC = Offset(50, 57);
  static const Offset _topB = Offset(90, 71);
  static const Offset _botA = Offset(10, 89);
  static const Offset _botC = Offset(50, 75);
  static const Offset _botB = Offset(90, 89);

  static Path _brim() {
    final band = Path()
      ..moveTo(_topA.dx, _topA.dy)
      ..quadraticBezierTo(_topC.dx, _topC.dy, _topB.dx, _topB.dy)
      ..arcToPoint(_botB, radius: const Radius.circular(9))
      ..quadraticBezierTo(_botC.dx, _botC.dy, _botA.dx, _botA.dy)
      ..arcToPoint(_topA, radius: const Radius.circular(9))
      ..close();
    // Fur: soft bumps along both edges and round the ends.
    final bumps = Path();
    for (var i = 0; i <= 8; i++) {
      final t = i / 8;
      bumps
        ..addOval(
          Rect.fromCircle(
            center: _quad(_topA, _topC, _topB, t) + const Offset(0, 2.4),
            radius: 5.2,
          ),
        )
        ..addOval(
          Rect.fromCircle(
            center: _quad(_botA, _botC, _botB, t) - const Offset(0, 2.4),
            radius: 5.2,
          ),
        );
    }
    bumps
      ..addOval(Rect.fromCircle(center: const Offset(4.6, 80), radius: 5.2))
      ..addOval(Rect.fromCircle(center: const Offset(95.4, 80), radius: 5.2));
    return Path.combine(PathOperation.union, band, bumps);
  }

  static Path _pompom() {
    const centre = Offset(91, 52);
    final bumps = Path();
    for (var i = 0; i < 9; i++) {
      final a = i * 2 * math.pi / 9 + 0.2;
      bumps.addOval(
        Rect.fromCircle(
          center: centre + Offset(math.cos(a), math.sin(a)) * 7.2,
          radius: 3.5,
        ),
      );
    }
    return Path.combine(
      PathOperation.union,
      Path()..addOval(Rect.fromCircle(center: centre, radius: 8.6)),
      bumps,
    );
  }

  static Path _furStrokes() {
    final path = Path();
    for (var i = 1; i < 8; i++) {
      final t = i / 8;
      final at = _quad(
        const Offset(10, 82),
        const Offset(50, 68),
        const Offset(90, 82),
        t,
      );
      final dx = i.isEven ? 2.0 : -2.0;
      path
        ..moveTo(at.dx - 2 + dx, at.dy + 2)
        ..quadraticBezierTo(at.dx + dx, at.dy - 1, at.dx + 2 + dx, at.dy + 1.5);
    }
    return path;
  }

  static final Paint coneFill = Paint()
    ..shader = const LinearGradient(
      colors: <Color>[Color(0xFFE5393F), Color(0xFFC31C26), Color(0xFF8C0E17)],
      stops: <double>[0, 0.55, 1],
    ).createShader(const Rect.fromLTRB(14, 6, 86, 76));

  static final Paint tipFill = Paint()
    ..shader = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: <Color>[Color(0xFFD02630), Color(0xFF870C15)],
    ).createShader(const Rect.fromLTRB(58, 4, 94, 46));

  static final Paint pompomFill = Paint()
    ..shader = const RadialGradient(
      center: Alignment(-0.35, -0.4),
      radius: 0.95,
      colors: <Color>[Color(0xFFFFFFFF), Color(0xFFF2F4F8), Color(0xFFD3D9E3)],
      stops: <double>[0, 0.5, 1],
    ).createShader(Rect.fromCircle(center: const Offset(91, 52), radius: 12));

  static final Paint brimFill = Paint()
    ..shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[Color(0xFFFFFFFF), Color(0xFFF4F6F9), Color(0xFFD6DCE6)],
      stops: <double>[0, 0.45, 1],
    ).createShader(const Rect.fromLTRB(0, 55, 100, 99));

  static final Paint redEdge = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.1
    ..strokeJoin = StrokeJoin.round
    ..color = const Color(0x8C5E0910);

  static final Paint furEdge = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.9
    ..color = const Color(0xFFC3CAD6);

  static final Paint furLines = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.9
    ..strokeCap = StrokeCap.round
    ..color = const Color(0xFFD9DEE7);
}

/// Drops a Santa hat onto [child], the logo (owner, 2026-12-08). A Flutter
/// port of the web component the owner chose: the hat falls, squashes and
/// settles, its tip swings on a spring, puffs of snow fly where it lands and
/// a glint crosses the logo. Tap to toss it; press and hold, or hover with a
/// mouse, to tip it.
///
/// The hat paints outside the logo's box, above it, without taking space:
/// leave room above the logo for it.
class SSantaHatLogo extends StatefulWidget {
  const SSantaHatLogo({
    required this.child,
    super.key,
    this.hatWidth = 0.5,
    this.hatPosition = const Offset(0.79, 0.075),
    this.hatRotation = 16,
    this.drop = true,
    this.delay = const Duration(milliseconds: 200),
    this.interactive = true,
    this.glint = true,
    this.cornerRadius = 0.16,
    this.onLand,
  });

  final Widget child;

  /// The hat's width, as a fraction of the logo's width.
  final double hatWidth;

  /// Where the middle of the brim sits, as fractions of the logo's box.
  final Offset hatPosition;

  /// Clockwise, in degrees.
  final double hatRotation;

  /// False puts the hat straight on, without the fall.
  final bool drop;
  final Duration delay;
  final bool interactive;
  final bool glint;

  /// The logo's corner radius as a fraction of its shorter side: the hat's
  /// shadow falls on the logo, not on the transparent corners round it.
  final double cornerRadius;
  final VoidCallback? onLand;

  /// Whether a hat has landed since the app started. A logo that appears
  /// after that wears its hat already, so moving from one screen to the next
  /// does not drop it again.
  static bool get hasLanded => _landed;
  static bool _landed = false;

  /// Started by the first drop, so a logo that appears while the hat is still
  /// falling (the splash's mark gliding into sign-in) joins that fall rather
  /// than dropping a second hat.
  static Stopwatch? _dropClock;

  @visibleForTesting
  static void resetLanded() {
    _landed = false;
    _dropClock = null;
  }

  @override
  State<SSantaHatLogo> createState() => _SSantaHatLogoState();
}

class _SSantaHatLogoState extends State<SSantaHatLogo>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _HatMotion _motion = _HatMotion();
  Duration _last = Duration.zero;
  bool _still = false;

  @override
  void initState() {
    super.initState();
    _motion.onLand = () {
      SSantaHatLogo._landed = true;
      widget.onLand?.call();
    };
    final delay = widget.delay.inMicroseconds / 1e6;
    final since = SSantaHatLogo._dropClock?.elapsedMicroseconds;
    if (!widget.drop || SSantaHatLogo._landed) {
      _motion.rest();
    } else if (since == null ||
        since / 1e6 > delay + _HatMotion.dropAfter + _HatMotion.fall) {
      SSantaHatLogo._dropClock = clock.stopwatch()..start();
      _motion.play(delay);
    } else {
      _motion.play(delay - since / 1e6);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_still) {
      _ticker.stop();
      _motion.rest();
    } else {
      _wake();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _motion.dispose();
    super.dispose();
  }

  void _wake() {
    if (_still || _ticker.isActive) return;
    _last = Duration.zero;
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    _motion.advance(dt);
    if (_motion.isIdle) _ticker.stop();
  }

  void _toss() {
    if (_motion.toss()) _wake();
  }

  void _tip() {
    if (_motion.tip()) _wake();
  }

  @override
  Widget build(BuildContext context) {
    final scene = Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        AnimatedBuilder(
          animation: _motion,
          builder: (context, child) {
            final glint = widget.glint ? _motion.glintProgress : null;
            // Always masked, even with no glint to draw, so the logo under
            // it is never rebuilt from scratch as the glint comes and goes.
            return Transform.translate(
              offset: Offset(0, _motion.logoDip),
              child: ShaderMask(
                blendMode: BlendMode.srcATop,
                shaderCallback: (bounds) => LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: glint == null
                      ? const <Color>[Color(0x00FFFFFF), Color(0x00FFFFFF)]
                      : const <Color>[
                          Color(0x00FFFFFF),
                          Color(0x4DFFFFFF),
                          Color(0x00FFFFFF),
                        ],
                  stops: glint == null
                      ? null
                      : <double>[glint - 0.14, glint, glint + 0.14],
                ).createShader(bounds),
                child: child,
              ),
            );
          },
          child: widget.child,
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _HatScenePainter(
                motion: _motion,
                hatWidth: widget.hatWidth,
                hatPosition: widget.hatPosition,
                hatRotation: widget.hatRotation * math.pi / 180,
                cornerRadius: widget.cornerRadius,
              ),
            ),
          ),
        ),
      ],
    );
    if (!widget.interactive) return scene;
    return MouseRegion(
      onEnter: (_) => _tip(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toss,
        onLongPress: _tip,
        child: scene,
      ),
    );
  }
}

class _Puff {
  _Puff(this.x, this.y, this.vx, this.vy, this.r, this.life, this.alpha);

  double x;
  double y;
  double vx;
  double vy;
  final double r;
  final double life;
  final double alpha;
  double age = 0;
}

typedef _Pose = ({
  bool show,
  double x,
  double y,
  double rot,
  double sx,
  double sy,
  double dip,
  double air,
  double opacity,
});

/// The hat's motion: the timings and springs of the original component, in
/// seconds. The painter tells it the scene's size before each frame.
class _HatMotion extends ChangeNotifier {
  static const double dropAfter = 0.7;
  static const double fall = 0.62;
  static const double tossTime = 0.78;

  final math.Random _random = math.Random(24);
  VoidCallback? onLand;

  double time = 0;
  double? _playAt;
  double? _landAt;
  double _landPower = 1;
  double? _tipAt;
  double? _tossAt;
  double? _glintAt;
  bool _landed = false;
  double phi = 0;
  double _phiV = 0;
  final List<_Puff> puffs = <_Puff>[];

  // The scene's geometry, kept by the painter.
  double unit = 1;
  double restX = 0;
  double restY = 0;
  double hatW = 1;
  double restRot = 0;

  /// Starts the drop [delay] seconds from now; a negative delay joins a drop
  /// already under way.
  void play(double delay) {
    final playAt = time + delay;
    _playAt = playAt;
    _landAt = null;
    _landed = false;
    _tipAt = null;
    _tossAt = null;
    _glintAt = playAt + dropAfter + fall + 0.1;
    phi = 0;
    _phiV = 0;
  }

  /// The hat on the logo, at rest.
  void rest() {
    _playAt = time - 10;
    _landAt = time - 10;
    _landed = true;
    _tipAt = null;
    _tossAt = null;
    _glintAt = null;
    phi = 0;
    _phiV = 0;
    puffs.clear();
    notifyListeners();
  }

  bool get _onHead => _landAt != null && _tossAt == null;

  bool tip() {
    final landAt = _landAt;
    if (landAt == null || !_onHead || time - landAt < 0.5) return false;
    _tipAt = time;
    _phiV -= 2.6;
    return true;
  }

  bool toss() {
    final landAt = _landAt;
    if (landAt == null || !_onHead || time - landAt < 0.35) return false;
    _tossAt = time;
    _tipAt = null;
    _phiV -= 1.6;
    return true;
  }

  bool get isIdle {
    final landAt = _landAt;
    if (_playAt != null && landAt == null) return false;
    if (_tossAt != null || _tipAt != null || puffs.isNotEmpty) return false;
    if (glintProgress != null) return false;
    return landAt == null || time - landAt > 3;
  }

  /// Where the glint is across the logo, from about -0.35 to 1.35, or null.
  double? get glintProgress {
    final glintAt = _glintAt;
    if (glintAt == null) return null;
    final t = (time - glintAt) / 1.2;
    if (t < 0 || t > 1) return null;
    return -0.35 + 1.7 * (t * t * (3 - 2 * t));
  }

  double get logoDip => _settle().dip * 0.6;

  void _impact(double power) {
    _landAt = time;
    _landPower = power;
    _phiV += 3.1 * power;
    final half = hatW * 0.42;
    final count = (40 * power).round();
    for (var i = 0; i < count; i++) {
      final side = i.isOdd ? 1.0 : -1.0;
      final along = 0.25 + _random.nextDouble() * 0.8;
      puffs.add(
        _Puff(
          restX + side * half * along,
          restY - _random.nextDouble() * 6 * unit,
          side * (22 + _random.nextDouble() * 104) * unit * power,
          -(10 + _random.nextDouble() * 78) * unit * power,
          (1.2 + _random.nextDouble() * 1.6) * unit * 2.4,
          0.7 + _random.nextDouble(),
          0.5 + _random.nextDouble() * 0.45,
        ),
      );
    }
    if (!_landed) {
      _landed = true;
      onLand?.call();
    }
  }

  void advance(double dt) {
    time += dt;
    final playAt = _playAt;
    if (playAt != null &&
        _landAt == null &&
        time - (playAt + dropAfter) >= fall) {
      _impact(1);
    }
    final tossAt = _tossAt;
    if (tossAt != null && time - tossAt >= tossTime) {
      _tossAt = null;
      _impact(0.62);
    }
    final tipAt = _tipAt;
    if (tipAt != null && time - tipAt > 1.7) _tipAt = null;
    final falling =
        playAt != null && _landAt == null && time >= playAt + dropAfter;
    const stiff = 10.5;
    final target = falling ? -0.24 : (_tossAt != null ? -0.2 : 0.0);
    final idle = _onHead
        ? 2.1 * math.sin(time * 1.6) + 1.1 * math.sin(time * 2.9 + 1)
        : 0.0;
    _phiV +=
        (-stiff * stiff * (phi - target) - 2 * 0.15 * stiff * _phiV + idle) *
        dt;
    phi += _phiV * dt;
    if (phi > 0.085) {
      phi = 0.085;
      _phiV = -_phiV.abs() * 0.38;
    }
    if (phi < -0.5) {
      phi = -0.5;
      _phiV = _phiV.abs() * 0.3;
    }
    for (var i = puffs.length - 1; i >= 0; i--) {
      final p = puffs[i]
        ..age += dt
        ..vy += 300 * unit * dt;
      p
        ..vx *= 1 - 1.8 * dt
        ..x += p.vx * dt
        ..y += p.vy * dt;
      if (p.age > p.life) puffs.removeAt(i);
    }
    notifyListeners();
  }

  ({double y, double rot, double sx, double sy, double dip}) _settle() {
    final landAt = _landAt;
    if (landAt == null || time < landAt) {
      return (y: 0, rot: 0, sx: 1, sy: 1, dip: 0);
    }
    final s = time - landAt;
    final k = _landPower;
    final squash = math.exp(-10 * s) * math.cos(24 * s) * k;
    return (
      y: -4.5 * unit * k * math.exp(-7.5 * s) * math.sin(13 * s).abs(),
      rot: 0.085 * k * math.exp(-4.4 * s) * math.sin(12.5 * s + 0.5),
      sx: 1 + 0.055 * squash,
      sy: 1 - 0.1 * squash,
      dip: 4.2 * unit * k * math.exp(-9 * s) * math.sin(19 * s),
    );
  }

  _Pose pose(double hatH) {
    const hidden = (
      show: false,
      x: 0.0,
      y: 0.0,
      rot: 0.0,
      sx: 1.0,
      sy: 1.0,
      dip: 0.0,
      air: 1.0,
      opacity: 0.0,
    );
    final playAt = _playAt;
    if (playAt == null) return hidden;
    final t = time - (playAt + dropAfter);
    if (t < 0) return hidden;
    if (_landAt == null) {
      final p = (t / fall).clamp(0.0, 1.0);
      final drop = 1 - math.pow(p, 1.85).toDouble();
      final fromY = -(restY + hatH * 1.15);
      return (
        show: true,
        x: restX - 10 * unit * drop,
        y: restY + fromY * drop,
        rot: restRot - 0.24 * drop,
        sx: 1 - 0.03 * (1 - drop),
        sy: 1 + 0.05 * (1 - drop),
        dip: 0.0,
        air: drop,
        opacity: (p / 0.18).clamp(0.0, 1.0),
      );
    }
    final s = _settle();
    var x = restX;
    var y = restY + s.y;
    var rot = restRot + s.rot;
    var air = 0.0;
    final tipAt = _tipAt;
    if (tipAt != null) {
      final q = time - tipAt;
      rot += -0.23 * math.exp(-3 * q) * math.sin(6.6 * q);
      y +=
          -5 * unit * math.exp(-3.2 * q) * math.sin(math.min(math.pi, 6.6 * q));
    }
    final tossAt = _tossAt;
    if (tossAt != null) {
      final p = ((time - tossAt) / tossTime).clamp(0.0, 1.0);
      final arc = 4 * p * (1 - p);
      final turn = p * p * (3 - 2 * p);
      y = restY - hatH * 0.46 * arc;
      x = restX + 10 * unit * arc;
      rot = restRot - 2 * math.pi * turn;
      air = arc;
    }
    return (
      show: true,
      x: x,
      y: y,
      rot: rot,
      sx: s.sx,
      sy: s.sy,
      dip: s.dip,
      air: air,
      opacity: 1.0,
    );
  }
}

class _HatScenePainter extends CustomPainter {
  _HatScenePainter({
    required this.motion,
    required this.hatWidth,
    required this.hatPosition,
    required this.hatRotation,
    required this.cornerRadius,
  }) : super(repaint: motion);

  final _HatMotion motion;
  final double hatWidth;
  final Offset hatPosition;
  final double hatRotation;
  final double cornerRadius;

  @override
  void paint(Canvas canvas, Size size) {
    final hatW = size.width * hatWidth;
    motion
      ..unit = size.height / 320
      ..hatW = hatW
      ..restX = size.width * hatPosition.dx
      ..restY = size.height * hatPosition.dy
      ..restRot = hatRotation;
    final pose = motion.pose(hatW);
    if (pose.show) {
      final near = 1 - pose.air.clamp(0.0, 1.0);
      // The hat's shadow on the logo, darker and sharper as it comes down.
      canvas
        ..save()
        ..clipRRect(
          RRect.fromRectAndRadius(
            Offset.zero & size,
            Radius.circular(size.shortestSide * cornerRadius),
          ),
        );
      _drawHat(
        canvas,
        pose,
        hatW,
        y:
            motion.restY +
            (pose.y - motion.restY) * 0.25 +
            (6 + 18 * pose.air) * motion.unit,
        shadow: Paint()
          ..colorFilter = ColorFilter.mode(
            Color.fromRGBO(0, 6, 64, (0.18 + 0.4 * near) * pose.opacity),
            BlendMode.srcIn,
          )
          ..imageFilter = _blur((4 + 8 * (1 - near)) * motion.unit + 1),
      );
      canvas.restore();
      _drawHat(canvas, pose, hatW);
    }
    for (final p in motion.puffs) {
      final fade = (1 - p.age / p.life).clamp(0.0, 1.0);
      canvas.drawCircle(
        Offset(p.x, p.y),
        p.r,
        Paint()
          ..color = Color.fromRGBO(
            255,
            255,
            255,
            p.alpha * math.pow(fade, 0.8).toDouble(),
          )
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, p.r * 0.6),
      );
    }
  }

  static ImageFilter _blur(double sigma) =>
      ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);

  void _drawHat(
    Canvas canvas,
    _Pose pose,
    double hatW, {
    double? y,
    Paint? shadow,
  }) {
    final scale = hatW / 100;
    canvas
      ..save()
      ..translate(pose.x, (y ?? pose.y) + pose.dip)
      ..rotate(pose.rot)
      ..scale(pose.sx, pose.sy)
      ..translate(-_Hat.seat.dx * scale, -_Hat.seat.dy * scale)
      ..scale(scale);
    final layer =
        shadow ??
        (pose.opacity < 1
            ? (Paint()..color = Color.fromRGBO(0, 0, 0, pose.opacity))
            : null);
    if (layer != null) canvas.saveLayer(null, layer);
    paintSantaHat(canvas, swing: motion.phi);
    if (layer != null) canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HatScenePainter old) =>
      old.motion != motion ||
      old.hatWidth != hatWidth ||
      old.hatPosition != hatPosition ||
      old.hatRotation != hatRotation ||
      old.cornerRadius != cornerRadius;
}

/// Snow falling across whatever it covers, in three depths (the near flakes
/// large and soft): the rest of the web component, for the splash screen.
/// White at night; on paper, a cool grey that reads as snow.
class SSnowfall extends StatefulWidget {
  const SSnowfall({super.key, this.density = 1, this.wind = 12});

  final double density;

  /// Logical pixels a second, sideways.
  final double wind;

  @override
  State<SSnowfall> createState() => _SSnowfallState();
}

class _Flake {
  _Flake(
    this.x,
    this.y,
    this.z,
    this.r,
    this.vy,
    this.sway,
    this.phase,
    this.rate,
    this.alpha,
  );

  double x;
  double y;
  final int z;
  final double r;
  final double vy;
  final double sway;
  double phase;
  final double rate;
  final double alpha;
}

class _SSnowfallState extends State<SSnowfall>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);
  final math.Random _random = math.Random(11);
  List<_Flake> _flakes = <_Flake>[];
  Size _size = Size.zero;
  Duration _last = Duration.zero;

  static double _hash(double n) {
    final x = math.sin(n * 127.1 + 311.7) * 43758.5453;
    return x - x.floorToDouble();
  }

  void _seed(Size size) {
    _size = size;
    final scale = (size.height / 900).clamp(0.62, 1.35);
    final count =
        ((size.width * size.height / 7600).clamp(40, 260) * widget.density)
            .round();
    _flakes = <_Flake>[
      for (var i = 0; i < count; i++)
        () {
          final pick = _hash(i * 3.17 + 1);
          final z = pick < 0.44 ? 0 : (pick < 0.82 ? 1 : 2);
          final a = _hash(i * 5.3 + 2);
          final b = _hash(i * 7.9 + 3);
          return _Flake(
            _hash(i * 11.1 + 4) * size.width,
            _hash(i * 13.7 + 5) * size.height,
            z,
            (z == 0 ? 0.8 + a * 0.9 : (z == 1 ? 1.5 + a * 1.4 : 4 + a * 4.6)) *
                scale,
            (z == 0 ? 17 + b * 13 : (z == 1 ? 40 + b * 30 : 92 + b * 56)) *
                scale,
            (z == 2 ? 16 : 9) + a * 12,
            b * 2 * math.pi,
            0.45 + a * 0.8,
            z == 0
                ? 0.26 + b * 0.3
                : (z == 1 ? 0.64 + b * 0.34 : 0.1 + b * 0.16),
          );
        }(),
    ];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _ticker.stop();
    } else if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    final w = _size.width;
    final h = _size.height;
    for (final f in _flakes) {
      f
        ..phase += f.rate * dt
        ..y += f.vy * dt
        ..x +=
            (widget.wind * (0.5 + f.z * 0.45) +
                math.sin(f.phase) * f.sway * 0.55) *
            dt;
      if (f.y > h + 14) {
        f
          ..y = -12 - _random.nextDouble() * 20
          ..x = _random.nextDouble() * w;
      }
      if (f.x > w + 14) f.x -= w + 28;
      if (f.x < -14) f.x += w + 28;
    }
    _frame.value++;
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          if (size != _size) _seed(size);
          return CustomPaint(
            size: size,
            painter: _SnowPainter(
              flakes: _flakes,
              frame: _frame,
              colour: dark ? Colors.white : const Color(0xFFAFBDD6),
            ),
          );
        },
      ),
    );
  }
}

class _SnowPainter extends CustomPainter {
  _SnowPainter({
    required this.flakes,
    required ValueNotifier<int> frame,
    required this.colour,
  }) : super(repaint: frame);

  final List<_Flake> flakes;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (final f in flakes) {
      final r = f.r * (f.z == 2 ? 1.6 : 1.3);
      paint
        ..color = colour.withValues(alpha: f.alpha)
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          f.z == 2 ? r * 0.55 : r * 0.35,
        );
      canvas.drawCircle(Offset(f.x, f.y), r * 0.6, paint);
    }
  }

  @override
  bool shouldRepaint(_SnowPainter old) =>
      old.flakes != flakes || old.colour != colour;
}
