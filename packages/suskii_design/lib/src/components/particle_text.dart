import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// A soft glow behind [SParticleText]: an ellipse of [color] at [opacity],
/// placed by fractions of the box. The drifting dust takes its colours.
@immutable
class SParticleGlow {
  const SParticleGlow(this.color, this.opacity, this.box);

  final Color color;
  final double opacity;

  /// Left, top, width and height as fractions of the box.
  final Rect box;
}

/// Lines of text that take turns: each dissolves into dust drifting through
/// a soft glow, and the next gathers out of it (owner, 2026-12-08: the
/// Suskii AI button). A port of the ParticleTitle component the owner
/// supplied, from a React canvas to a Flutter painter: the six dissolve
/// styles, the bowed paths and the timing curves are the component's.
///
/// Decoration only: wrap it in something that says what it is for, as
/// [SHeroButton] does. With [animate] false, or the platform's reduce-motion
/// setting on, it shows [stillText] as plain text.
class SParticleText extends StatefulWidget {
  const SParticleText({
    required this.texts,
    super.key,
    this.stillText,
    this.style,
    this.maxLines = 2,
    this.page,
    this.glows = brandGlows,
    this.glowStrength = 0.12,
    this.hold = const Duration(milliseconds: 3600),
    this.travel = const Duration(milliseconds: 2200),
    this.pause = const Duration(milliseconds: 450),
    this.animate = true,
  });

  /// Cool light on the brand gradient.
  static const List<SParticleGlow> brandGlows = <SParticleGlow>[
    SParticleGlow(
      Color(0xFFA9CBFF),
      0.55,
      Rect.fromLTWH(0.04, 0.08, 0.62, 0.78),
    ),
    SParticleGlow(Color(0xFFFFFFFF), 0.5, Rect.fromLTWH(0.44, 0.22, 0.54, 0.7)),
    SParticleGlow(
      Color(0xFF7CC8FF),
      0.42,
      Rect.fromLTWH(0.3, 0.44, 0.44, 0.56),
    ),
  ];

  final List<String> texts;
  final String? stillText;
  final TextStyle? style;
  final int maxLines;

  /// The colour under the text, which the dust fades into. Defaults to
  /// transparent, so dust away from a glow simply thins out.
  final Color? page;
  final List<SParticleGlow> glows;

  /// How strongly the glows are drawn behind the words; the dust takes their
  /// full colour. Kept low so the words keep AA contrast on the button
  /// (4.5:1 for white on the light gradient).
  final double glowStrength;

  /// How long each line stays whole.
  final Duration hold;

  /// How long a dissolve, or a gathering, takes.
  final Duration travel;

  /// The empty moment between one line's dust and the next line's.
  final Duration pause;
  final bool animate;

  @override
  State<SParticleText> createState() => _SParticleTextState();
}

class _SParticleTextState extends State<SParticleText>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _Engine _engine = _Engine();
  Timer? _wait;
  Duration _last = Duration.zero;
  bool _reduceMotion = false;

  bool get _still => !widget.animate || _reduceMotion || widget.texts.isEmpty;

  @override
  void didUpdateWidget(SParticleText old) {
    super.didUpdateWidget(old);
    if (old.texts.join('\n') != widget.texts.join('\n') ||
        old.maxLines != widget.maxLines) {
      _engine.key = null;
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _ticker.dispose();
    _engine.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    // At most 50 ms a frame, so a pause (a muted ticker, a slow frame)
    // never jumps the dust to the end of its path.
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    if (_engine.advance(dt, widget.travel.inMicroseconds / 1e6)) return;
    _ticker.stop();
    _afterTravel();
  }

  void _startTravel() {
    if (!mounted || _still) return;
    _last = Duration.zero;
    if (!_ticker.isActive) _ticker.start();
  }

  /// Called when a dissolve or a gathering has finished.
  void _afterTravel() {
    if (_engine.phase == _Phase.field) {
      _wait = Timer(widget.pause, _gather);
    } else {
      _holdThenDissolve();
    }
  }

  void _holdThenDissolve() {
    _wait?.cancel();
    _wait = Timer(widget.hold, () {
      if (_engine.dissolve()) {
        _startTravel();
      } else {
        // The line's dust is still being measured: try again shortly.
        _wait = Timer(const Duration(milliseconds: 120), _holdThenDissolve);
      }
    });
  }

  void _gather() {
    if (_engine.gather()) {
      _startTravel();
    } else {
      _wait = Timer(const Duration(milliseconds: 120), _gather);
    }
  }

  /// Picks up where it stopped, after a spell of being still.
  void _resume() {
    switch (_engine.phase) {
      case _Phase.text:
        _holdThenDissolve();
      case _Phase.field:
        _gather();
      case _Phase.dissolving:
      case _Phase.gathering:
        _startTravel();
    }
  }

  void _restart() {
    _wait?.cancel();
    _ticker.stop();
    _holdThenDissolve();
  }

  @override
  Widget build(BuildContext context) {
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    if (_still) {
      _wait?.cancel();
      if (_ticker.isActive) _ticker.stop();
      return Center(
        child: Text(
          widget.stillText ?? (widget.texts.isEmpty ? '' : widget.texts.first),
          style: style,
          maxLines: widget.maxLines,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
      );
    }
    if (_engine.key != null && _wait?.isActive != true && !_ticker.isActive) {
      _resume();
    }
    final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    final direction = Directionality.of(context);
    final scaler =
        MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          if (_engine.prepare(
            size: size,
            texts: widget.texts,
            style: style,
            scaler: scaler,
            maxLines: widget.maxLines,
            ratio: ratio,
            direction: direction,
            page: widget.page,
            glows: widget.glows,
          )) {
            // A new size or new lines: show the current line whole and start
            // its hold again.
            _restart();
          }
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              RepaintBoundary(
                child: CustomPaint(
                  painter: _GlowPainter(widget.glows, widget.glowStrength),
                ),
              ),
              CustomPaint(painter: _ParticlePainter(_engine)),
            ],
          );
        },
      ),
    );
  }
}

enum _Mode { smoke, vortex, sand, burst, sweep, absorb }

enum _Phase { text, dissolving, field, gathering }

double _clamp01(double t) => t < 0 ? 0 : (t > 1 ? 1 : t);
double _mix(double a, double b, double t) => a + (b - a) * t;
double _smooth(double t) {
  final c = _clamp01(t);
  return c * c * (3 - 2 * c);
}

double _ease(double t) {
  final c = _clamp01(t);
  return c < 0.5 ? 4 * c * c * c : 1 - math.pow(-2 * c + 2, 3).toDouble() / 2;
}

/// One line, measured: the words drawn whole, and the little squares of ink
/// they break into, each with its own dust.
class _Line {
  _Line(this.image, this.textTop, this.textHeight, this.fontSize);

  final ui.Image image;
  final double textTop;
  final double textHeight;
  final double fontSize;
  bool ready = false;
  bool disposed = false;

  int count = 0;
  // Per square, in device pixels: where it is in the image.
  Float64List rx = Float64List(0);
  Float64List ry = Float64List(0);
  Float64List rw = Float64List(0);
  Float64List rh = Float64List(0);
  // In logical pixels: its centre, and where its dust goes or comes from.
  Float64List hx = Float64List(0);
  Float64List hy = Float64List(0);
  Float64List nx = Float64List(0);
  Float64List ny = Float64List(0);
  Float64List r1 = Float64List(0);
  Float64List r2 = Float64List(0);
  Float64List r3 = Float64List(0);
  Float64List grain = Float64List(0);
  Float64List fx = Float64List(0);
  Float64List fy = Float64List(0);
  Int32List fc = Int32List(0);
  // Reused every frame.
  Float32List pieceXf = Float32List(0);
  Float32List pieceRects = Float32List(0);
  Int32List pieceColors = Int32List(0);
  Float32List dustXf = Float32List(0);
  Float32List dustRects = Float32List(0);
  Int32List dustColors = Int32List(0);

  void dispose() {
    disposed = true;
    image.dispose();
  }
}

class _Engine extends ChangeNotifier {
  Object? key;
  final List<_Line> lines = <_Line>[];
  int index = 0;
  _Phase phase = _Phase.text;
  _Mode mode = _Mode.smoke;
  double phaseTime = 0;
  double travel = 2.2;
  Size size = Size.zero;
  double ratio = 1;
  Color ink = const Color(0xFFFFFFFF);
  Color page = const Color(0x00000000);
  List<SParticleGlow> glows = const <SParticleGlow>[];

  final math.Random _cellRandom = math.Random(7);
  final math.Random _random = math.Random();
  final List<_Mode> _bag = <_Mode>[];
  _Mode? _lastMode;
  ui.Image? _dot;

  _Line get line => lines[index];

  _Mode _nextMode() {
    if (_bag.isEmpty) {
      _bag.addAll(_Mode.values);
      for (var i = _bag.length - 1; i > 0; i--) {
        final j = _random.nextInt(i + 1);
        final t = _bag[i];
        _bag[i] = _bag[j];
        _bag[j] = t;
      }
      // No style twice in a row across two shuffles.
      if (_bag.last == _lastMode) {
        final t = _bag.first;
        _bag.first = _bag.last;
        _bag.last = t;
      }
    }
    return _lastMode = _bag.removeLast();
  }

  /// Measures every line for this box and style. True when it had to start
  /// again, because something that shapes the words changed.
  bool prepare({
    required Size size,
    required List<String> texts,
    required TextStyle style,
    required TextScaler scaler,
    required int maxLines,
    required double ratio,
    required TextDirection direction,
    required Color? page,
    required List<SParticleGlow> glows,
  }) {
    if (size.isEmpty || texts.isEmpty) return false;
    final next = Object.hash(
      size,
      Object.hashAll(texts),
      style,
      scaler,
      maxLines,
      ratio,
      direction,
    );
    this.glows = glows;
    if (next == key) {
      this.page = page ?? ink;
      return false;
    }
    key = next;
    for (final l in lines) {
      l.dispose();
    }
    lines.clear();
    this.size = size;
    this.ratio = ratio;
    ink = style.color ?? const Color(0xFFFFFFFF);
    // Away from the glows the dust keeps the words' colour.
    this.page = page ?? ink;
    _dot ??= _paintDot();

    // One size for every line, the largest at which each fits, so the
    // words do not change size from one line to the next.
    var fontSize = style.fontSize ?? 14;
    TextPainter layout(String text, double at) => TextPainter(
      text: TextSpan(
        text: text,
        style: style.copyWith(fontSize: at),
      ),
      textAlign: TextAlign.center,
      textDirection: direction,
      maxLines: maxLines,
      textScaler: scaler,
    )..layout(minWidth: size.width, maxWidth: size.width);
    while (fontSize > 11) {
      final fits = texts.every((text) {
        final painter = layout(text, fontSize);
        final ok =
            !painter.didExceedMaxLines && painter.height <= size.height + 0.5;
        painter.dispose();
        return ok;
      });
      if (fits) break;
      fontSize -= 0.5;
    }
    for (final text in texts) {
      final painter = layout(text, fontSize);
      final top = (size.height - painter.height) / 2;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(ratio);
      painter.paint(canvas, Offset(0, top));
      final picture = recorder.endRecording();
      final image = picture.toImageSync(
        (size.width * ratio).ceil(),
        (size.height * ratio).ceil(),
      );
      picture.dispose();
      final rendered = scaler.scale(fontSize);
      final l = _Line(image, top, painter.height, rendered);
      painter.dispose();
      lines.add(l);
      unawaited(_measure(l));
    }
    if (index >= lines.length) index = 0;
    phase = _Phase.text;
    phaseTime = 0;
    notifyListeners();
    return true;
  }

  static ui.Image _paintDot() {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawCircle(
      const Offset(16, 16),
      15,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(32, 32);
    picture.dispose();
    return image;
  }

  /// Finds the squares of ink in a line's picture. Asynchronous because
  /// reading pixels back is; the line shows whole until it is done.
  Future<void> _measure(_Line l) async {
    final data = await l.image.toByteData();
    if (data == null || l.disposed) return;
    final pixels = data.buffer.asUint8List();
    final w = l.image.width;
    final h = l.image.height;
    final y0 = math.max(0, ((l.textTop - 2) * ratio).floor());
    final y1 = math.min(h, ((l.textTop + l.textHeight + 2) * ratio).ceil());
    var cell = math.max(2, (2 * ratio).round());
    var squares = <List<int>>[];
    while (true) {
      squares = <List<int>>[];
      for (var y = y0; y < y1; y += cell) {
        for (var x = 0; x < w; x += cell) {
          final cw = math.min(cell, w - x);
          final ch = math.min(cell, h - y);
          var hit = false;
          for (var yy = y; yy < y + ch && !hit; yy++) {
            final row = yy * w;
            for (var xx = x; xx < x + cw; xx++) {
              if (pixels[(row + xx) * 4 + 3] > 0) {
                hit = true;
                break;
              }
            }
          }
          if (hit) squares.add(<int>[x, y, cw, ch]);
        }
      }
      if (squares.length <= 1800) break;
      cell++;
    }
    final n = squares.length;
    l
      ..count = n
      ..rx = Float64List(n)
      ..ry = Float64List(n)
      ..rw = Float64List(n)
      ..rh = Float64List(n)
      ..hx = Float64List(n)
      ..hy = Float64List(n)
      ..nx = Float64List(n)
      ..ny = Float64List(n)
      ..r1 = Float64List(n)
      ..r2 = Float64List(n)
      ..r3 = Float64List(n)
      ..grain = Float64List(n)
      ..fx = Float64List(n)
      ..fy = Float64List(n)
      ..fc = Int32List(n)
      ..pieceXf = Float32List(n * 4)
      ..pieceRects = Float32List(n * 4)
      ..pieceColors = Int32List(n)
      ..dustXf = Float32List(n * 4)
      ..dustRects = Float32List(n * 4)
      ..dustColors = Int32List(n);
    var minX = double.infinity;
    var maxX = -double.infinity;
    final scale = (l.fontSize / 22).clamp(0.6, 1.4);
    for (var i = 0; i < n; i++) {
      final s = squares[i];
      l
        ..rx[i] = s[0].toDouble()
        ..ry[i] = s[1].toDouble()
        ..rw[i] = s[2].toDouble()
        ..rh[i] = s[3].toDouble()
        ..hx[i] = (s[0] + s[2] / 2) / ratio
        ..hy[i] = (s[1] + s[3] / 2) / ratio;
      minX = math.min(minX, l.hx[i]);
      maxX = math.max(maxX, l.hx[i]);
      final u = _cellRandom.nextDouble();
      l.grain[i] =
          (u < 0.62
              ? 0.9 + _cellRandom.nextDouble() * 0.8
              : u < 0.9
              ? 1.8 + _cellRandom.nextDouble() * 1.4
              : 3.4 + _cellRandom.nextDouble() * 3.2) *
          scale;
      l
        ..r1[i] = _cellRandom.nextDouble()
        ..r2[i] = _cellRandom.nextDouble()
        ..r3[i] = _cellRandom.nextDouble();
    }
    for (var i = 0; i < n; i++) {
      l
        ..nx[i] = (l.hx[i] - minX) / math.max(1, maxX - minX)
        ..ny[i] = (l.hy[i] - l.textTop) / math.max(1, l.textHeight);
    }
    l.ready = true;
  }

  // ------------------------------------------------------------ the glow --

  double _blob(SParticleGlow g, double x, double y) {
    final bw = g.box.width * size.width;
    final bh = g.box.height * size.height;
    final cx = g.box.left * size.width + bw / 2;
    final cy = g.box.top * size.height + bh / 2;
    final d = math.sqrt(
      math.pow((x - cx) / (bw / 2), 2) + math.pow((y - cy) / (bh / 2), 2),
    );
    return math.max(0.0, 1 - d) * g.opacity;
  }

  double _rim(double x, double y) {
    final r = math.sqrt(
      math.pow((x - size.width / 2) / (size.width / 2), 2) +
          math.pow((y - size.height / 2) / (size.height / 2), 2),
    );
    return r < 0.55 ? 1 : (r >= 1 ? 0 : 1 - (r - 0.55) / 0.45);
  }

  /// The glow's colour at a point, and how strong it is there.
  (Color, double) _glowAt(double x, double y) {
    var r = page.r;
    var g = page.g;
    var b = page.b;
    var strength = 0.0;
    final m = _rim(x, y);
    for (final glow in glows) {
      final s = _blob(glow, x, y) * m;
      r = _mix(r, glow.color.r, s);
      g = _mix(g, glow.color.g, s);
      b = _mix(b, glow.color.b, s);
      strength = math.max(strength, s);
    }
    return (Color.from(alpha: 1, red: r, green: g, blue: b), strength);
  }

  /// New places in the glow for a line's dust: the brightest of four tries
  /// in the field, as the component picks them.
  void _reroll(_Line l) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final rx = size.width * 0.42;
    final ry = size.height * 0.34;
    for (var i = 0; i < l.count; i++) {
      var bx = cx;
      var by = cy;
      Color? bc;
      var best = -1.0;
      for (var k = 0; k < 4; k++) {
        final a = _random.nextDouble() * math.pi * 2;
        final q = math.pow(_random.nextDouble(), 0.6);
        final x = cx + math.cos(a) * rx * q;
        final y = cy + math.sin(a) * ry * q;
        final (c, s) = _glowAt(x, y);
        if (s > best) {
          best = s;
          bx = x;
          by = y;
          bc = c;
        }
      }
      l
        ..fx[i] = bx
        ..fy[i] = by
        ..fc[i] = (bc ?? page).toARGB32();
    }
  }

  // ----------------------------------------------------------- the phases --

  bool dissolve() {
    if (lines.isEmpty || !line.ready) return false;
    mode = _nextMode();
    _reroll(line);
    phase = _Phase.dissolving;
    phaseTime = 0;
    notifyListeners();
    return true;
  }

  bool gather() {
    if (lines.isEmpty) return false;
    final next = (index + 1) % lines.length;
    if (!lines[next].ready) return false;
    index = next;
    _reroll(line);
    phase = _Phase.gathering;
    phaseTime = 0;
    notifyListeners();
    return true;
  }

  /// Moves the dust on. False when this travel has ended.
  bool advance(double dt, double travelSeconds) {
    travel = travelSeconds;
    phaseTime += dt;
    if (phaseTime / travel < 1) {
      notifyListeners();
      return true;
    }
    phase = phase == _Phase.dissolving ? _Phase.field : _Phase.text;
    phaseTime = 0;
    notifyListeners();
    return false;
  }

  (double, double) _plan(_Line l, int i) {
    // The component's bends are for a 360 px stage; this one is a button.
    final k = (size.height / 240).clamp(0.2, 1.0);
    switch (mode) {
      case _Mode.smoke:
        return (
          (1 - _clamp01(l.ny[i])) * 0.35 + l.r3[i] * 0.25,
          (l.r1[i] - 0.5) * 150 * k,
        );
      case _Mode.vortex:
        final d = math.sqrt(
          math.pow(l.hx[i] - size.width / 2, 2) +
              math.pow(l.hy[i] - size.height / 2, 2),
        );
        return (
          d / math.max(1, size.width) * 0.9 + l.r3[i] * 0.15,
          (l.r2[i] > 0.5 ? 1 : -1) * (90 + l.r1[i] * 140) * k,
        );
      case _Mode.sand:
        return (l.nx[i] * 0.6 + l.r3[i] * 0.18, (l.r1[i] - 0.5) * 60 * k);
      case _Mode.burst:
        return (l.r3[i] * 0.1, (l.r2[i] - 0.5) * 26 * k);
      case _Mode.sweep:
        return ((1 - l.nx[i]) * 0.6 + l.r3[i] * 0.18, -(60 + l.r1[i] * 90) * k);
      case _Mode.absorb:
        return (l.r1[i] * 0.55, (l.r2[i] - 0.5) * 100 * k);
    }
  }

  void paint(Canvas canvas) {
    if (lines.isEmpty) return;
    final l = line;
    final whole = Rect.fromLTWH(
      0,
      0,
      l.image.width.toDouble(),
      l.image.height.toDouble(),
    );
    final dst = Rect.fromLTWH(
      0,
      0,
      l.image.width / ratio,
      l.image.height / ratio,
    );
    if (phase == _Phase.text || !l.ready) {
      if (phase != _Phase.field) {
        canvas.drawImageRect(
          l.image,
          whole,
          dst,
          Paint()..filterQuality = FilterQuality.medium,
        );
      }
      return;
    }
    if (phase == _Phase.field) return;
    final out = phase == _Phase.dissolving;
    final prog = _clamp01(phaseTime / travel);
    var pieces = 0;
    var dust = 0;
    final dot = _dot!;
    final inkR = ink.r;
    final inkG = ink.g;
    final inkB = ink.b;
    for (var i = 0; i < l.count; i++) {
      final (delay, bend) = _plan(l, i);
      final lt = _clamp01((prog - delay * 0.55) / 0.45);
      final pa = out ? 1 - _smooth(lt / 0.18) : _smooth((lt - 0.82) / 0.18);
      if (pa > 0.002) {
        final p = pieces * 4;
        l.pieceXf
          ..[p] = 1 / ratio
          ..[p + 1] = 0
          ..[p + 2] = l.rx[i] / ratio
          ..[p + 3] = l.ry[i] / ratio;
        l.pieceRects
          ..[p] = l.rx[i]
          ..[p + 1] = l.ry[i]
          ..[p + 2] = l.rx[i] + l.rw[i]
          ..[p + 3] = l.ry[i] + l.rh[i];
        l.pieceColors[pieces] = ((pa * 255).round() << 24) | 0xFFFFFF;
        pieces++;
      }
      if (lt <= 0 || lt >= 1) continue;
      // Along a bowed path between the word and the glow.
      final ax = out ? l.hx[i] : l.fx[i];
      final ay = out ? l.hy[i] : l.fy[i];
      final bx = out ? l.fx[i] : l.hx[i];
      final by = out ? l.fy[i] : l.hy[i];
      final e0 = _ease(lt);
      final dx = bx - ax;
      final dy = by - ay;
      final len = math.max(1e-6, math.sqrt(dx * dx + dy * dy));
      final bow = math.sin(e0 * math.pi) * (out ? bend : -bend);
      final x = _mix(ax, bx, e0) + (-dy / len) * bow;
      final y = _mix(ay, by, e0) + (dx / len) * bow;
      final e = out ? e0 : 1 - e0;
      var alpha = 0.1 + 0.9 * (1 - _smooth((e - 0.45) / 0.55));
      alpha *= out
          ? 1 - _smooth((lt - 0.85) / 0.15)
          : _smooth(lt / 0.15) * (1 - pa);
      if (alpha <= 0.004) continue;
      final toward = _smooth(e / 0.6);
      final fc = Color(l.fc[i]);
      final color = Color.from(
        alpha: math.min(1, alpha),
        red: _mix(inkR, fc.r, toward),
        green: _mix(inkG, fc.g, toward),
        blue: _mix(inkB, fc.b, toward),
      );
      final diameter = l.grain[i] * _mix(1, 1.7, _smooth(e));
      final s = diameter / 32;
      final d = dust * 4;
      l.dustXf
        ..[d] = s
        ..[d + 1] = 0
        ..[d + 2] = x - 16 * s
        ..[d + 3] = y - 16 * s;
      l.dustRects
        ..[d] = 0
        ..[d + 1] = 0
        ..[d + 2] = 32
        ..[d + 3] = 32;
      l.dustColors[dust] = color.toARGB32();
      dust++;
    }
    final paint = Paint()..filterQuality = FilterQuality.low;
    if (pieces > 0) {
      canvas.drawRawAtlas(
        l.image,
        Float32List.sublistView(l.pieceXf, 0, pieces * 4),
        Float32List.sublistView(l.pieceRects, 0, pieces * 4),
        Int32List.sublistView(l.pieceColors, 0, pieces),
        BlendMode.modulate,
        null,
        paint,
      );
    }
    if (dust > 0) {
      canvas.drawRawAtlas(
        dot,
        Float32List.sublistView(l.dustXf, 0, dust * 4),
        Float32List.sublistView(l.dustRects, 0, dust * 4),
        Int32List.sublistView(l.dustColors, 0, dust),
        BlendMode.modulate,
        null,
        paint,
      );
    }
  }

  @override
  void dispose() {
    for (final l in lines) {
      l.dispose();
    }
    lines.clear();
    _dot?.dispose();
    super.dispose();
  }
}

class _ParticlePainter extends CustomPainter {
  _ParticlePainter(this.engine) : super(repaint: engine);

  final _Engine engine;

  @override
  void paint(Canvas canvas, Size size) => engine.paint(canvas);

  @override
  bool shouldRepaint(_ParticlePainter old) => old.engine != engine;
}

/// The soft glows behind the words, fading out towards the box's edge.
class _GlowPainter extends CustomPainter {
  const _GlowPainter(this.glows, this.strength);

  final List<SParticleGlow> glows;
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    if (glows.isEmpty || strength <= 0 || size.isEmpty) return;
    final whole = Offset.zero & size;
    canvas.saveLayer(whole, Paint());
    for (final g in glows) {
      final w = g.box.width * size.width;
      final h = g.box.height * size.height;
      final centre = Offset(
        g.box.left * size.width + w / 2,
        g.box.top * size.height + h / 2,
      );
      final colour = g.color.withValues(alpha: g.opacity * strength);
      canvas
        ..save()
        ..translate(centre.dx, centre.dy)
        ..scale(1, h / w)
        ..drawCircle(
          Offset.zero,
          w / 2,
          Paint()
            ..shader = RadialGradient(
              colors: <Color>[colour, colour.withValues(alpha: 0)],
            ).createShader(Rect.fromCircle(center: Offset.zero, radius: w / 2)),
        )
        ..restore();
    }
    // Fade the whole glow out towards the edge, as the component's mask does.
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..scale(1, size.height / size.width)
      ..drawRect(
        Rect.fromCenter(
          center: Offset.zero,
          width: size.width,
          height: size.width,
        ),
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader =
              const RadialGradient(
                colors: <Color>[
                  Color(0xFF000000),
                  Color(0xFF000000),
                  Color(0x00000000),
                ],
                stops: <double>[0, 0.55, 1],
              ).createShader(
                Rect.fromCircle(center: Offset.zero, radius: size.width / 2),
              ),
      )
      ..restore()
      ..restore();
  }

  @override
  bool shouldRepaint(_GlowPainter old) =>
      old.strength != strength || !identical(old.glows, glows);
}
