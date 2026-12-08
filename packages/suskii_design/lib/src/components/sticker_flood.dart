import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

// A Flutter port of the sticker-flood web component the owner chose for the
// Suskii Meet banner (2026-12-08): a liquid made of cartoon stickers that
// pours in, runs along the floor, rises up the walls and settles, and that a
// finger pushes through. It is a particle fluid (double density relaxation):
// each sticker is pushed out of crowded spots by its neighbours, so the pile
// flows and levels like water. Constants keep the original's names and
// values; distances are logical pixels.

const Color _ink = Color(0xFF121212);

// ---------------------------------------------------------------------------
// The sticker sheet. Each sticker is flat art in a 100 × 100 box with a dark
// outline; the art the component shipped with is kept as its SVG path data,
// which [_svgPath] reads, and the rest is drawn in the same style.
// ---------------------------------------------------------------------------

final RegExp _token = RegExp(
  r'[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?',
);

/// SVG path data to a [Path]: M L H V C S Q T A Z, absolute and relative.
Path _svgPath(String d) {
  final tokens = <String>[for (final m in _token.allMatches(d)) m[0]!];
  final path = Path();
  var i = 0;
  var command = 'M';
  var x = 0.0;
  var y = 0.0;
  var startX = 0.0;
  var startY = 0.0;
  // The last control points, for S and T.
  double? cubicX;
  double? cubicY;
  double? quadX;
  double? quadY;
  bool isCommand(String t) => t.length == 1 && RegExp('[A-Za-z]').hasMatch(t);
  double next() => double.parse(tokens[i++]);
  while (i < tokens.length) {
    if (isCommand(tokens[i])) {
      command = tokens[i++];
    } else if (command == 'Z' || command == 'z') {
      throw FormatException('Numbers after Z in "$d"');
    }
    final relative = command == command.toLowerCase();
    final ox = relative ? x : 0.0;
    final oy = relative ? y : 0.0;
    switch (command.toUpperCase()) {
      case 'M':
        x = ox + next();
        y = oy + next();
        path.moveTo(x, y);
        startX = x;
        startY = y;
        // Further pairs after a move are lines.
        command = relative ? 'l' : 'L';
        cubicX = quadX = null;
      case 'L':
        x = ox + next();
        y = oy + next();
        path.lineTo(x, y);
        cubicX = quadX = null;
      case 'H':
        x = ox + next();
        path.lineTo(x, y);
        cubicX = quadX = null;
      case 'V':
        y = oy + next();
        path.lineTo(x, y);
        cubicX = quadX = null;
      case 'C':
        final x1 = ox + next();
        final y1 = oy + next();
        final x2 = ox + next();
        final y2 = oy + next();
        x = ox + next();
        y = oy + next();
        path.cubicTo(x1, y1, x2, y2, x, y);
        cubicX = x2;
        cubicY = y2;
        quadX = null;
      case 'S':
        final x1 = cubicX == null ? x : 2 * x - cubicX;
        final y1 = cubicY == null || cubicX == null ? y : 2 * y - cubicY;
        final x2 = ox + next();
        final y2 = oy + next();
        x = ox + next();
        y = oy + next();
        path.cubicTo(x1, y1, x2, y2, x, y);
        cubicX = x2;
        cubicY = y2;
        quadX = null;
      case 'Q':
        final x1 = ox + next();
        final y1 = oy + next();
        x = ox + next();
        y = oy + next();
        path.quadraticBezierTo(x1, y1, x, y);
        quadX = x1;
        quadY = y1;
        cubicX = null;
      case 'T':
        final x1 = quadX == null ? x : 2 * x - quadX;
        final y1 = quadY == null || quadX == null ? y : 2 * y - quadY;
        x = ox + next();
        y = oy + next();
        path.quadraticBezierTo(x1, y1, x, y);
        quadX = x1;
        quadY = y1;
        cubicX = null;
      case 'A':
        final rx = next();
        final ry = next();
        final rotation = next();
        final large = next() != 0;
        final sweep = next() != 0;
        x = ox + next();
        y = oy + next();
        path.arcToPoint(
          Offset(x, y),
          radius: Radius.elliptical(rx, ry),
          rotation: rotation,
          largeArc: large,
          clockwise: sweep,
        );
        cubicX = quadX = null;
      case 'Z':
        path.close();
        x = startX;
        y = startY;
        cubicX = quadX = null;
      default:
        throw FormatException('Unknown path command $command in "$d"');
    }
  }
  return path;
}

Float64List _rotation(double degrees, Offset about) {
  final a = degrees * math.pi / 180;
  final c = math.cos(a);
  final s = math.sin(a);
  return Float64List.fromList(<double>[
    c, s, 0, 0, //
    -s, c, 0, 0,
    0, 0, 1, 0,
    about.dx - c * about.dx + s * about.dy,
    about.dy - s * about.dx - c * about.dy, 0, 1,
  ]);
}

class _Piece {
  const _Piece(this.path, this.fill, this.stroke, this.width, this.cap);

  final Path path;
  final Color? fill;
  final Color? stroke;
  final double width;
  final StrokeCap cap;
}

/// One sticker's art, built up shape by shape. Every shape is outlined in
/// ink unless `o: false`; `stroke` draws a line of its own instead.
class _Art {
  final List<_Piece> pieces = <_Piece>[];

  void _add(
    Path path,
    Color? fill, {
    bool o = true,
    Color? stroke,
    double? w,
    double opacity = 1,
    StrokeCap cap = StrokeCap.round,
    double rotate = 0,
    Offset about = const Offset(50, 50),
  }) {
    final shape = rotate == 0 ? path : path.transform(_rotation(rotate, about));
    Color? fade(Color? c) => c?.withValues(alpha: c.a * opacity);
    final line = stroke ?? (o ? _ink : null);
    pieces.add(
      _Piece(shape, fade(fill), fade(line), line == null ? 0 : w ?? 3.2, cap),
    );
  }

  void p(
    String d,
    Color? fill, {
    bool o = true,
    Color? stroke,
    double? w,
    double opacity = 1,
    StrokeCap cap = StrokeCap.round,
    double rotate = 0,
    Offset about = const Offset(50, 50),
  }) => _add(
    _svgPath(d),
    fill,
    o: o,
    stroke: stroke,
    w: w,
    opacity: opacity,
    cap: cap,
    rotate: rotate,
    about: about,
  );

  void circle(
    double cx,
    double cy,
    double r,
    Color? fill, {
    bool o = true,
    Color? stroke,
    double? w,
    double opacity = 1,
  }) => _add(
    Path()..addOval(Rect.fromCircle(center: Offset(cx, cy), radius: r)),
    fill,
    o: o,
    stroke: stroke,
    w: w,
    opacity: opacity,
  );

  void ellipse(
    double cx,
    double cy,
    double rx,
    double ry,
    Color? fill, {
    bool o = true,
    double rotate = 0,
    Offset? about,
  }) => _add(
    Path()..addOval(
      Rect.fromCenter(center: Offset(cx, cy), width: rx * 2, height: ry * 2),
    ),
    fill,
    o: o,
    rotate: rotate,
    about: about ?? Offset(cx, cy),
  );

  void rect(
    double x,
    double y,
    double width,
    double height,
    Color? fill, {
    double rx = 0,
    bool o = true,
    double rotate = 0,
    Offset about = const Offset(50, 50),
  }) => _add(
    Path()..addRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, width, height),
        Radius.circular(rx),
      ),
    ),
    fill,
    o: o,
    rotate: rotate,
    about: about,
  );

  /// Two eyes and a smile, as the component draws them.
  void face(double cx, double cy, [double s = 1]) {
    ellipse(cx - 9 * s, cy - 4 * s, 3.2 * s, 4.6 * s, _ink, o: false);
    ellipse(cx + 9 * s, cy - 4 * s, 3.2 * s, 4.6 * s, _ink, o: false);
    p(
      'M${cx - 12 * s} ${cy + 6 * s} '
      'Q$cx ${cy + 17 * s} ${cx + 12 * s} ${cy + 6 * s}',
      null,
    );
  }
}

const Color _white = Color(0xFFFFFFFF);
const Color _yellow = Color(0xFFFFD400);
const Color _red = Color(0xFFFF2D3D);
const Color _blue = Color(0xFF2F6BFF);
const Color _navy = Color(0xFF1A3FB0);
const Color _purple = Color(0xFF8B4DFF);
const Color _cyan = Color(0xFF3FD0FF);
const Color _orange = Color(0xFFFF9D2E);
const Color _black = Color(0xFF1B1B1F);
const Color _paper = Color(0xFFF4F5FB);

const String _heartPath =
    'M50 86C20 66 9 47 17 30c8-15 26-14 33 1 7-15 25-16 33-1 8 17-3 36-33 56z';
const String _starPath =
    'M50 8l11 25 27 3-20 18 6 27-24-14-24 14 6-27-20-18 27-3z';

final Map<String, void Function(_Art a)>
_sheet = <String, void Function(_Art a)>{
  // From the component's sheet.
  'heart': (a) => a
    ..p(_heartPath, const Color(0xFFFF2D55))
    ..p('M28 32c4-5 10-5 13 0', null, o: false, stroke: _white, w: 5),
  'smiley': (a) => a
    ..circle(50, 50, 38, _yellow)
    ..face(50, 50, 1.25),
  'wink': (a) => a
    ..circle(50, 50, 38, const Color(0xFF3C6BFF))
    ..p('M32 44q6-6 12 0', null)
    ..ellipse(62, 44, 4, 5.6, _ink, o: false)
    ..p('M34 60q16 16 32 0', _white),
  'daisy': (a) {
    for (final r in <double>[0, 45, 90, 135, 180, 225, 270, 315]) {
      a.ellipse(50, 24, 11, 18, _white, rotate: r, about: const Offset(50, 50));
    }
    a
      ..circle(50, 50, 17, _yellow)
      ..face(50, 50, 0.62);
  },
  'star': (a) => a
    ..p(_starPath, const Color(0xFFFF7AD9))
    ..face(50, 50, 0.7),
  'sparkle': (a) => a
    ..p(
      'M50 6c4 26 18 40 44 44-26 4-40 18-44 44-4-26-18-40-44-44 '
      '26-4 40-18 44-44z',
      _cyan,
    )
    ..p(
      'M50 30c2 10 8 16 18 18',
      null,
      o: false,
      stroke: _white,
      w: 4,
      opacity: 0.7,
    ),
  'eightball': (a) => a
    ..circle(50, 50, 38, const Color(0xFF161616))
    ..circle(57, 41, 15, _white, o: false)
    ..circle(57, 36, 4, null, o: false, stroke: _black, w: 2.8)
    ..circle(57, 45, 5, null, o: false, stroke: _black, w: 2.8)
    ..p(
      'M26 34c3-6 8-10 14-12',
      null,
      o: false,
      stroke: _white,
      w: 3.5,
      opacity: 0.55,
    ),
  'glasses': (a) => a
    ..p(
      'M6 40h88v18c0 8-4 11-11 11H63c-5 0-7-4-9-8l-4-7-4 7c-2 4-4 8-9 '
      '8H17c-7 0-11-3-11-11z',
      _white,
    )
    ..rect(13, 45, 30, 17, _red, rx: 4, o: false)
    ..rect(57, 45, 30, 17, _blue, rx: 4, o: false),
  'lips': (a) => a
    ..p('M10 50c12-22 28-22 40-12 12-10 28-10 40 12-12 26-68 26-80 0z', _red)
    ..p(
      'M22 50c14-5 42-5 56 0-10 12-46 12-56 0z',
      const Color(0xFF4A0B18),
      o: false,
    )
    ..p('M30 49h40v4c-13 2-27 2-40 0z', _white, o: false)
    ..p('M42 55c4 14 18 14 20 0', const Color(0xFFFF8FB3)),
  'planet': (a) {
    a.circle(50, 50, 26, const Color(0xFFA35BFF));
    for (final ring in <String>[
      'M12 62c-6-8 18-22 40-28s46-6 48 4c1 6-9 13-24 19',
      'M76 57c-14 6-40 12-56 9',
    ]) {
      a
        ..p(ring, null, o: false, stroke: _ink, w: 10)
        ..p(ring, null, o: false, stroke: _orange, w: 5);
    }
    a.circle(40, 40, 4, _white, o: false, opacity: 0.7);
  },
  // Drawn for Suskii Meet in the same style, after the owner's banner.
  'heartPink': (a) => a
    ..p(_heartPath, const Color(0xFFFF7AB8))
    ..p('M28 32c4-5 10-5 13 0', null, o: false, stroke: _white, w: 5),
  'starGold': (a) => a
    ..p(_starPath, _yellow)
    ..p('M44 30l4-9', null, o: false, stroke: _white, w: 4, opacity: 0.8),
  'starPurple': (a) => a
    ..p(_starPath, _purple)
    ..p('M44 30l4-9', null, o: false, stroke: _white, w: 4, opacity: 0.7),
  'tongue': (a) => a
    ..circle(50, 50, 38, _yellow)
    ..p('M30 42q7-6 14 0', null)
    ..ellipse(64, 40, 4.2, 6, _ink, o: false)
    ..p('M32 58q18 12 36 0', null)
    ..p('M46 63c0 10 4 15 9 15s8-6 7-16', const Color(0xFFFF5F8F)),
  'laugh': (a) => a
    ..circle(50, 50, 38, _yellow)
    ..p('M28 42q7-8 14 0M58 42q7-8 14 0', null)
    ..p('M28 56h44c0 14-10 22-22 22S28 70 28 56z', const Color(0xFF7A1D2E))
    ..p(
      'M38 71c6-5 18-5 24 0-6 6-18 6-24 0z',
      const Color(0xFFFF6B8A),
      o: false,
    )
    ..p('M18 46c-6 6-8 12-4 15s8-2 8-10z', _cyan)
    ..p('M82 46c6 6 8 12 4 15s-8-2-8-10z', _cyan),
  'cool': (a) => a
    ..circle(50, 50, 38, _yellow)
    ..p(
      'M18 40h64v6c0 8-4 12-11 12h-6c-6 0-9-4-10-9h-10c-1 5-4 9-10 '
      '9h-6c-7 0-11-4-11-12z',
      _ink,
      o: false,
    )
    ..p(
      'M26 44l6 6M60 44l6 6',
      null,
      o: false,
      stroke: _white,
      w: 2.5,
      opacity: 0.8,
    )
    ..p('M36 66q14 8 28-4', null),
  'vinyl': (a) {
    a.circle(50, 50, 40, _black);
    for (final r in <double>[33, 27, 21]) {
      a.circle(
        50,
        50,
        r,
        null,
        o: false,
        stroke: const Color(0xFF4A4A57),
        w: 1.6,
      );
    }
    a
      ..circle(50, 50, 13, const Color(0xFFFF3D7F))
      ..circle(50, 50, 3, _ink, o: false)
      ..p(
        'M24 34c4-7 10-12 17-15',
        null,
        o: false,
        stroke: _white,
        w: 3.5,
        opacity: 0.45,
      );
  },
  'headphones': (a) => a
    ..p(
      'M20 60V48c0-17 13-30 30-30s30 13 30 30v12',
      null,
      o: false,
      stroke: _ink,
      w: 13,
    )
    ..p(
      'M20 60V48c0-17 13-30 30-30s30 13 30 30v12',
      null,
      o: false,
      stroke: _blue,
      w: 6.6,
    )
    ..rect(11, 52, 21, 32, _blue, rx: 9)
    ..rect(68, 52, 21, 32, _blue, rx: 9)
    ..rect(27, 57, 8, 22, _navy, rx: 4)
    ..rect(65, 57, 8, 22, _navy, rx: 4)
    ..p('M16 61v12', null, o: false, stroke: _white, w: 3, opacity: 0.6),
  'note': (a) => a
    ..rect(35, 26, 8, 50, _purple)
    ..rect(72, 16, 8, 48, _purple)
    ..ellipse(29, 76, 13, 9.5, _purple, rotate: -20)
    ..ellipse(66, 66, 13, 9.5, _purple, rotate: -20)
    ..p('M35 24L80 12v14L35 38z', _purple)
    ..p('M23 72q4-4 9-4', null, o: false, stroke: _white, w: 3, opacity: 0.7),
  'mic': (a) => a
    ..p('M42 56h16l-3 34c0 4-10 4-10 0z', const Color(0xFF2B2B33))
    ..circle(50, 34, 22, const Color(0xFFB8BFCC))
    ..p(
      'M34 26h32M30 34h40M34 42h32',
      null,
      o: false,
      stroke: const Color(0xFF6B7280),
      w: 2.5,
    )
    ..rect(37, 53, 26, 8, const Color(0xFFFF3D7F), rx: 3)
    ..p(
      'M37 22c3-4 7-6 11-7',
      null,
      o: false,
      stroke: _white,
      w: 3,
      opacity: 0.8,
    ),
  'controller': (a) => a
    ..p(
      'M28 30h44c12 0 20 10 22 26 2 14-2 24-10 24-6 0-10-5-14-10H30c-4 '
      '5-8 10-14 10-8 0-12-10-10-24 2-16 10-26 22-26z',
      _paper,
    )
    ..p('M24 44h6v-6h6v6h6v6h-6v6h-6v-6h-6z', const Color(0xFF2B2B33), o: false)
    ..circle(68, 40, 4.4, _red, o: false)
    ..circle(77, 48, 4.4, _blue, o: false)
    ..circle(59, 48, 4.4, _yellow, o: false)
    ..circle(68, 56, 4.4, const Color(0xFF2FD27A), o: false)
    ..rect(44, 36, 12, 5, const Color(0xFFC3C7D4), rx: 2.5, o: false),
  'popcorn': (a) => a
    ..p(
      'M24 46c-8-6-3-18 6-16 1-10 14-12 18-4 4-9 18-7 18 3 10-2 16 9 '
      '9 17z',
      const Color(0xFFFFF3C4),
    )
    ..circle(36, 30, 7, const Color(0xFFFFF7D6))
    ..circle(60, 28, 7, const Color(0xFFFFF7D6))
    ..p('M22 42h56l-8 48H30z', _white)
    ..p('M33 42l4 48h8l-2-48zM55 42l-2 48h8l4-48z', _red, o: false)
    ..p('M22 42h56l-8 48H30z', null),
  'cup': (a) => a
    ..p('M57 26l9-16h9', null, o: false, stroke: _ink, w: 9)
    ..p('M57 26l9-16h9', null, o: false, stroke: _white, w: 4)
    ..rect(25, 25, 50, 11, _paper, rx: 4)
    ..p('M28 36h44l-6 54H34z', _red)
    ..p('M31 54h38l-1 10H32z', _white, o: false)
    ..p('M37 42l3 42', null, o: false, stroke: _white, w: 3, opacity: 0.55),
  'camera': (a) => a
    ..p('M34 32l6-11h20l6 11z', _blue)
    ..rect(11, 30, 78, 52, _blue, rx: 10)
    ..circle(50, 56, 18, _white)
    ..circle(50, 56, 11, _black, o: false)
    ..circle(45.5, 51.5, 3.2, _white, o: false)
    ..rect(70, 36, 11, 7, _yellow, rx: 2),
  'clapper': (a) => a
    ..rect(14, 42, 72, 44, _black, rx: 4)
    ..rect(
      13,
      27,
      74,
      14,
      _black,
      rx: 2,
      rotate: -14,
      about: const Offset(13, 41),
    )
    ..p(
      'M21 27l-5 14h8l5-14zM38 27l-5 14h8l5-14zM55 27l-5 14h8l5-14z'
      'M72 27l-5 14h8l5-14z',
      _white,
      o: false,
      rotate: -14,
      about: const Offset(13, 41),
    )
    ..p(
      'M24 58h30M24 68h40M24 78h22',
      null,
      o: false,
      stroke: _white,
      w: 3,
      opacity: 0.8,
    ),
  'sneaker': (a) => a
    ..p(
      'M9 72h82c3 0 4 2 4 4v5c0 3-2 5-5 5H11c-3 0-5-2-5-5v-5c0-2 1-4 '
      '3-4z',
      _white,
    )
    ..p(
      'M10 72c0-10 4-24 10-30 6 4 14 6 20 2l8-10c8 8 18 14 30 18 8 2 '
      '13 8 12 20z',
      const Color(0xFFFF5FA8),
    )
    ..p('M44 48l8 4M48 42l8 4M40 54l8 4', null, o: false, stroke: _white, w: 3)
    ..p('M70 72c2-6 8-10 16-10 4 2 6 6 5 10z', _white)
    ..p('M22 62c8 2 18 2 26-2', null, o: false, stroke: _white, w: 3),
  'cap': (a) => a
    ..p('M14 64c0-26 16-42 38-42s36 14 36 34c0 4-2 8-6 8z', _blue)
    ..p('M50 62h40c6 0 8 4 6 8-2 3-6 4-10 4H50z', _navy)
    ..circle(52, 22, 4, _navy)
    ..p(
      'M59 34c-4-3-12-3-13 2s12 5 12 11-10 8-15 3',
      null,
      o: false,
      stroke: _white,
      w: 4.6,
    ),
  'rocket': (a) => a
    ..p('M40 78c-2 8 0 14 10 18 10-4 12-10 10-18z', _orange)
    ..p('M31 56l-13 19 18-4zM69 56l13 19-18-4z', _red)
    ..p('M50 6c14 10 20 28 18 52l-4 16H36l-4-16c-2-24 4-42 18-52z', _paper)
    ..circle(50, 40, 9, _cyan)
    ..p('M50 6c6 4 10 9 13 15H37c3-6 7-11 13-15z', _red),
  'megaphone': (a) => a
    ..p('M38 62l-4 20h10l4-18z', const Color(0xFF2B2B33))
    ..rect(9, 41, 15, 26, _paper, rx: 4)
    ..p('M20 44l50-24v62L20 64z', _red)
    ..ellipse(72, 51, 8, 31, _paper)
    ..p('M87 33l8-6M89 51h9M87 69l8 6', null),
  'play': (a) => a
    ..p('M30 18c0-6 6-9 11-6l44 30c5 3 5 9 0 12L41 84c-5 3-11 0-11-6z', _yellow)
    ..p(
      'M30 18c0-6 6-9 11-6l44 30c5 3 5 9 0 12L41 84c-5 3-11 0-11-6z',
      null,
      o: false,
      stroke: _blue,
      w: 3.2,
    )
    ..p('M38 28v18', null, o: false, stroke: _white, w: 4, opacity: 0.7),
};

/// Draws one sticker cut out of the sheet: a white border round its outline
/// and a soft shadow under it, as the component's SVG filter does. [lift] is
/// how far it stands off the page: 1 floats, 0.5 is stuck down.
void _paintSticker(Canvas canvas, _Art art, double lift) {
  void silhouette() {
    final fill = Paint();
    for (final piece in art.pieces) {
      if (piece.fill != null) canvas.drawPath(piece.path, fill);
      canvas.drawPath(
        piece.path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = piece.width + 11
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  const box = Rect.fromLTWH(-12, -12, 124, 124);
  canvas
    ..save()
    ..clipRect(box)
    ..saveLayer(
      box,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: 3.5 * lift,
          sigmaY: 3.5 * lift,
        )
        ..colorFilter = ColorFilter.mode(
          Color.fromRGBO(0, 0, 0, 0.45 * lift),
          BlendMode.srcIn,
        ),
    )
    ..translate(0, 4 * lift);
  silhouette();
  canvas
    ..restore()
    ..saveLayer(
      box,
      Paint()..colorFilter = const ColorFilter.mode(_white, BlendMode.srcIn),
    );
  silhouette();
  canvas.restore();
  for (final piece in art.pieces) {
    final fill = piece.fill;
    if (fill != null) canvas.drawPath(piece.path, Paint()..color = fill);
    final stroke = piece.stroke;
    if (stroke != null) {
      canvas.drawPath(
        piece.path,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = stroke
          ..strokeWidth = piece.width
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = piece.cap,
      );
    }
  }
  canvas.restore();
}

/// Every sticker on the sheet, cut out, in one image, so a frame draws them
/// all in a single call.
class _Atlas {
  _Atlas._(this.image, this.cell, this.columns);

  final ui.Image image;
  final double cell;
  final int columns;

  static final Map<String, _Atlas> _cache = <String, _Atlas>{};

  static _Atlas of(List<String> names, double cell) {
    final key = '${names.join(',')}@${cell.round()}';
    final hit = _cache[key];
    if (hit != null) return hit;
    final columns = math.max(1, math.sqrt(names.length).ceil());
    final rows = math.max(1, (names.length / columns).ceil());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    for (var i = 0; i < names.length; i++) {
      final art = _Art();
      _sheet[names[i]]!(art);
      canvas
        ..save()
        ..translate((i % columns) * cell, (i ~/ columns) * cell)
        ..scale(cell / 124)
        ..translate(12, 12);
      _paintSticker(canvas, art, 0.7);
      canvas.restore();
    }
    final image = recorder.endRecording().toImageSync(
      (columns * cell).ceil(),
      (rows * cell).ceil(),
    );
    if (_cache.length > 6) _cache.remove(_cache.keys.first)?.image.dispose();
    return _cache[key] = _Atlas._(image, cell, columns);
  }
}

// ---------------------------------------------------------------------------
// The fluid.
// ---------------------------------------------------------------------------

const double _step = 1 / 120;
const double _gravity = 5200 * _step * _step; // strong, so pieces drop fast
const double _stiff = 0.04; // how hard crowding pushes
const double _nearStiff = 0.12; // keeps neighbours from collapsing together
const double _pull = 0.6; // sparse spots pull back in: it holds together
const double _viscosity = 0.12; // speeds blend toward the neighbours'
const double _pourSeconds = 0.7;
const double _fresh = 0.35 / _step; // a new piece stays soft this long
const double _grow = 0.6 / _step; // and grows from half size this long
const int _holdEvery = 4; // steps between pieces in each line of a stream
const int _lines = 4; // lines fanning out of a held finger
const double _fan = 0.42; // how far the outer lines lean from straight down
const double _spout = 420; // a stream's gentle start, px/s
const double _leave = 0.2 / _step; // a recycled piece shrinks away this long

class _Flood extends ChangeNotifier {
  _Flood(this.names);

  List<String> names;
  final math.Random _random = math.Random(7);

  double width = 0;
  double height = 0;
  double half = 6; // half the drawn sticker
  double gap = 18; // the spacing the fluid settles at
  double lo = 6; // how close a centre comes to a wall
  double reachOf = 43; // how far a piece feels its neighbours
  double rest = 1; // the crowding the fluid settles at
  RRect? obstacle;
  int n = 0;
  int poured = 0;
  bool pouring = false;
  double pourAfter = 0;
  double now = 0;

  Float64List x = Float64List(0);
  Float64List y = Float64List(0);
  Float64List vx = Float64List(0);
  Float64List vy = Float64List(0);
  Float64List xp = Float64List(0);
  Float64List yp = Float64List(0);
  Float64List ang = Float64List(0);
  Float64List spin = Float64List(0);
  Float64List crowd = Float64List(0);
  Float64List age = Float64List(0);
  Float64List leaving = Float64List(0);
  Float64List laneOf = Float64List(0);
  Float64List bx = Float64List(0);
  Float64List by = Float64List(0);
  Int32List kind = Int32List(0);

  int cols = 1;
  int rows = 1;
  Int32List count = Int32List(0);
  Int32List start = Int32List(0);
  Int32List sorted = Int32List(0);
  Int32List home = Int32List(0);
  final Int32List _nb = Int32List(256);
  final Float64List _nw = Float64List(256);
  final Float64List _nx = Float64List(256);
  final Float64List _ny = Float64List(256);
  final Float64List _nd = Float64List(256);

  // The finger: a solid ball moving through the liquid.
  double px = -9999;
  double py = -9999;
  double plx = -9999;
  double ply = -9999;
  bool touching = false;
  bool holding = false;
  int held = 0;
  double pace = 0;
  double lastMove = -10;
  double calm = 0;
  double _carry = 0;

  /// Lays the pieces out for a box of [size], sized by [sizeShare] of its
  /// shorter side, as many as fill [fill] of the room the obstacle leaves.
  void layout(
    Size size, {
    required double sizeShare,
    required double fill,
    required RRect? around,
    required bool settled,
  }) {
    width = size.width;
    height = size.height;
    obstacle = around;
    final sz = (math.min(width, height) * sizeShare).clamp(18.0, 44.0);
    half = sz * 0.62;
    gap = sz * 0.86;
    lo = sz * 0.5;
    reachOf = gap * 2.4;
    // The crowding of a piece in a hexagonal pack at the resting spacing.
    rest = 0;
    for (var a = -4; a <= 4; a++) {
      for (var b = -4; b <= 4; b++) {
        final q =
            math.sqrt(
              math.pow((a + (b % 2) * 0.5) * gap, 2) +
                  math.pow(b * gap * 0.866, 2),
            ) /
            reachOf;
        if (q > 0 && q < 1) rest += (1 - q) * (1 - q);
      }
    }
    var room = width * height;
    final o = obstacle;
    if (o != null) {
      final inside = o.outerRect.intersect(Offset.zero & size);
      if (inside.width > 0 && inside.height > 0) {
        room -= inside.width * inside.height;
      }
    }
    final spots = names.isEmpty
        ? const <Offset>[]
        : _restingSpots(math.max(0, room * fill ~/ (gap * gap * 0.866)));
    // A moving pile packs a little tighter than the still one, so a pour
    // brings a few more to come up as high.
    n = settled ? spots.length : (spots.length * 1.12).round();
    cols = (width / reachOf).ceil() + 1;
    rows = (height / reachOf).ceil() + 1;
    count = Int32List(cols * rows);
    start = Int32List(cols * rows + 1);
    sorted = Int32List(n);
    home = Int32List(n);
    x = Float64List(n);
    y = Float64List(n);
    vx = Float64List(n);
    vy = Float64List(n);
    xp = Float64List(n);
    yp = Float64List(n);
    ang = Float64List(n);
    spin = Float64List(n);
    crowd = Float64List(n);
    age = Float64List(n)..fillRange(0, n, 1e6);
    leaving = Float64List(n);
    laneOf = Float64List(n);
    bx = Float64List(n);
    by = Float64List(n);
    kind = Int32List(n);
    for (var i = 0; i < n; i++) {
      kind[i] = (i * 7) % names.length;
      ang[i] = (_random.nextDouble() - 0.5) * 1.3;
    }
    if (settled) {
      for (var i = 0; i < spots.length; i++) {
        x[i] = xp[i] = spots[i].dx;
        y[i] = yp[i] = spots[i].dy;
      }
      poured = n;
      pouring = false;
    } else {
      poured = 0;
    }
    notifyListeners();
  }

  /// Where [want] pieces lie once the liquid is still: a hexagonal pack
  /// from the floor up, each row filled from the walls in, so both sides of
  /// the obstacle rise together. Deterministic, so a still banner looks the
  /// same on every device.
  List<Offset> _restingSpots(int want) {
    final spots = <Offset>[];
    final jitter = math.Random(3);
    for (var row = 0; spots.length < want; row++) {
      final yy = height - lo - row * gap * 0.866;
      if (yy < lo - 0.01) break;
      final line = <Offset>[];
      for (
        var xx = lo + (row.isOdd ? gap * 0.5 : 0);
        xx <= width - lo + 0.01;
        xx += gap
      ) {
        if (_clearance(xx, yy) >= lo * 0.92) line.add(Offset(xx, yy));
      }
      line.sort(
        (a, b) => (b.dx - width / 2).abs().compareTo((a.dx - width / 2).abs()),
      );
      for (final spot in line) {
        if (spots.length == want) break;
        spots.add(
          spot +
              Offset(
                (jitter.nextDouble() - 0.5) * gap * 0.14,
                (jitter.nextDouble() - 0.5) * gap * 0.14,
              ),
        );
      }
    }
    return spots;
  }

  /// The distance from a point to the obstacle's edge: negative inside.
  double _clearance(double px, double py) {
    final o = obstacle;
    if (o == null) return double.infinity;
    final r = o.blRadiusX;
    final cx = o.outerRect.center.dx;
    final cy = o.outerRect.center.dy;
    final qx = (px - cx).abs() - o.width / 2 + r;
    final qy = (py - cy).abs() - o.height / 2 + r;
    final ox = math.max(qx, 0.0);
    final oy = math.max(qy, 0.0);
    return math.sqrt(ox * ox + oy * oy) + math.min(math.max(qx, qy), 0.0) - r;
  }

  /// Pushes piece [i] out of the obstacle, a little at a time, so a piece
  /// that finds itself inside slides out instead of jumping.
  void _keepOut(int i) {
    final o = obstacle;
    if (o == null) return;
    final d = _clearance(x[i], y[i]);
    if (d >= lo) return;
    final r = o.blRadiusX;
    final cx = o.outerRect.center.dx;
    final cy = o.outerRect.center.dy;
    final sx = x[i] >= cx ? 1.0 : -1.0;
    final sy = y[i] >= cy ? 1.0 : -1.0;
    final qx = (x[i] - cx).abs() - o.width / 2 + r;
    final qy = (y[i] - cy).abs() - o.height / 2 + r;
    double nx;
    double ny;
    if (qx > 0 && qy > 0) {
      final l = math.sqrt(qx * qx + qy * qy);
      nx = sx * qx / l;
      ny = sy * qy / l;
    } else if (qx > qy) {
      nx = sx;
      ny = 0;
    } else {
      nx = 0;
      ny = sy;
    }
    final move = math.min(lo - d, gap * 0.5);
    x[i] += nx * move;
    y[i] += ny * move;
  }

  void startPour(double after) {
    pouring = true;
    pourAfter = now + after;
    poured = 0;
    lastMove = now;
  }

  /// Lets go of this step's share of the pieces. With an obstacle in the
  /// middle they pour down both sides of it, from the top corners; without
  /// one, from the middle, as the component does.
  void _pourSome() {
    final each = math.max(1, (n / (_pourSeconds / _step)).round());
    final o = obstacle;
    for (var k = 0; k < each && poured < n; k++) {
      final i = poured++;
      double sx;
      double sy;
      if (o == null) {
        sx = width / 2;
        sy = height * 0.7;
      } else {
        sx = i.isEven
            ? math.max(lo, o.left / 2)
            : math.min(width - lo, (o.right + width) / 2);
        sy = lo;
      }
      x[i] = xp[i] = sx + (_random.nextDouble() - 0.5) * gap * 0.3;
      y[i] = yp[i] = sy + (_random.nextDouble() - 0.5) * gap * 0.3;
      vx[i] = vy[i] = 0;
      age[i] = 0;
    }
  }

  /// A held finger pours a thin stream of fresh pieces, each one recycled
  /// from the bottom of the pool, so the count stays the same.
  void _holdPour() {
    held++;
    for (var lane = 0; lane < _lines; lane++) {
      final every = math.max(
        _holdEvery,
        ((_lines / _step) / (n * 0.25)).round(),
      );
      if ((held + lane * 3) % every != 0) continue;
      var pick = -1;
      var low = -1.0;
      for (var t = 0; t < 40; t++) {
        final i = _random.nextInt(n);
        if (leaving[i] > 0 || age[i] < _grow) continue;
        if (y[i] > low) {
          low = y[i];
          pick = i;
        }
      }
      if (pick >= 0) {
        leaving[pick] = _leave;
        laneOf[pick] = ((lane - (_lines - 1) / 2) / ((_lines - 1) / 2)) * _fan;
      }
    }
  }

  double _reach() =>
      math.min(width, height) * (0.01 + 0.13 * math.min(1, pace / 70)) +
      gap * 0.4;

  void _stepOnce() {
    const vmax = 4000 * _step;
    if (pouring && now >= pourAfter && poured < n) _pourSome();
    if (poured == n) pouring = false;
    final m0 = poured;
    for (var i = 0; i < m0; i++) {
      age[i]++;
    }
    if (holding && poured == n && n > 0) _holdPour();
    for (var i = 0; i < m0; i++) {
      if (leaving[i] > 0) {
        leaving[i]--;
        if (leaving[i] <= 0) {
          leaving[i] = 0;
          final a = laneOf[i] + (_random.nextDouble() - 0.5) * 0.04;
          x[i] = xp[i] = px;
          y[i] = yp[i] = py;
          vx[i] = math.sin(a) * _spout * _step;
          vy[i] = math.cos(a) * _spout * _step;
          age[i] = 0;
        }
      }
    }
    // Move, with resting friction for a piece barely moving in the packed
    // pool, so it can go fully still.
    for (var i = 0; i < m0; i++) {
      final slow = vx[i].abs() + vy[i].abs();
      final keep = slow < 0.6 && crowd[i] > rest * 0.85 ? 0.8 : 0.999;
      vx[i] *= keep;
      vy[i] = vy[i] * keep + _gravity;
      final v = math.sqrt(vx[i] * vx[i] + vy[i] * vy[i]);
      if (v > vmax) {
        vx[i] *= vmax / v;
        vy[i] *= vmax / v;
      }
      xp[i] = x[i];
      yp[i] = y[i];
      x[i] += vx[i];
      y[i] += vy[i];
    }
    // Sort into the grid, one cell per interaction radius.
    count.fillRange(0, count.length, 0);
    for (var i = 0; i < m0; i++) {
      final c =
          math.min(math.max((x[i] / reachOf).floor(), 0), cols - 1) +
          math.min(math.max((y[i] / reachOf).floor(), 0), rows - 1) * cols;
      home[i] = c;
      count[c]++;
    }
    start[0] = 0;
    for (var c = 0; c < cols * rows; c++) {
      start[c + 1] = start[c] + count[c];
    }
    count.fillRange(0, count.length, 0);
    for (var i = 0; i < m0; i++) {
      sorted[start[home[i]] + count[home[i]]++] = i;
    }
    // Double density relaxation.
    final h2 = reachOf * reachOf;
    final touch = gap * 0.8;
    final scale = 0.5 * reachOf * (13 / gap);
    final cap = gap * 0.2;
    for (var i = 0; i < m0; i++) {
      final cx = home[i] % cols;
      final cy = home[i] ~/ cols;
      var rho = 0.0;
      var rhoN = 0.0;
      var m = 0;
      for (var yy = cy - 1; yy <= cy + 1; yy++) {
        if (yy < 0 || yy >= rows) continue;
        for (var xx = cx - 1; xx <= cx + 1; xx++) {
          if (xx < 0 || xx >= cols) continue;
          final c = xx + yy * cols;
          for (var a = start[c]; a < start[c + 1]; a++) {
            final j = sorted[a];
            if (j == i) continue;
            final dx = x[j] - x[i];
            final dy = y[j] - y[i];
            final q2 = (dx * dx + dy * dy) / h2;
            if (q2 >= 1 || q2 < 1e-9) continue;
            final q = math.sqrt(q2);
            final w = 1 - q;
            rho += w * w;
            rhoN += w * w * w;
            if (m < 256) {
              final d = q * reachOf;
              _nb[m] = j;
              _nw[m] = w;
              _nx[m] = dx / d;
              _ny[m] = dy / d;
              _nd[m] = d;
              m++;
            }
          }
        }
      }
      crowd[i] = rho;
      final pressure = (rho > rest ? _stiff : _stiff * _pull) * (rho - rest);
      final nearPressure = _nearStiff * rhoN;
      var sx = 0.0;
      var sy = 0.0;
      for (var k = 0; k < m; k++) {
        final w = _nw[k];
        var push = (pressure * w + nearPressure * w * w) * scale;
        if (_nd[k] < touch) push += (touch - _nd[k]) * 0.25;
        // A fresh piece is soft: its push fades in, so pieces let go
        // together clump and fall instead of firing apart.
        final j = _nb[k];
        final soft = math.min(age[i], age[j]) / _fresh;
        if (soft < 1) {
          push *= soft * soft;
          if (push < 0) push = 0;
        }
        push = push.clamp(-cap, cap);
        // A fresh piece can be pushed sideways or down, never up.
        final jy = _ny[k] * push;
        x[j] += _nx[k] * push;
        y[j] += age[j] < _fresh && jy < 0 ? 0 : jy;
        sx -= _nx[k] * push;
        sy -= _ny[k] * push;
      }
      if (age[i] < _fresh && sy < 0) sy = 0;
      final st = math.sqrt(sx * sx + sy * sy);
      if (st > gap * 0.5) {
        sx *= gap * 0.5 / st;
        sy *= gap * 0.5 / st;
      }
      x[i] += sx;
      y[i] += sy;
    }
    // The ball, the obstacle, then the walls, the ceiling and the floor.
    final pr = _reach();
    final sxp = px - plx;
    final syp = py - ply;
    final sl = sxp * sxp + syp * syp;
    for (var i = 0; i < m0; i++) {
      if (touching && !holding && age[i] > _fresh) {
        final t = sl > 0
            ? (((x[i] - plx) * sxp + (y[i] - ply) * syp) / sl).clamp(0.0, 1.0)
            : 1.0;
        final bx0 = plx + sxp * t;
        final by0 = ply + syp * t;
        final dx = x[i] - bx0;
        final dy = y[i] - by0;
        final d = math.max(math.sqrt(dx * dx + dy * dy), 1e-3);
        if (d < pr) {
          x[i] = bx0 + dx / d * pr;
          y[i] = by0 + dy / d * pr;
        }
      }
      _keepOut(i);
      x[i] = x[i].clamp(lo, math.max(lo, width - lo));
      y[i] = y[i].clamp(lo, math.max(lo, height - lo));
      vx[i] = x[i] - xp[i];
      vy[i] = y[i] - yp[i];
      final sp = math.sqrt(vx[i] * vx[i] + vy[i] * vy[i]);
      if (sp > vmax) {
        vx[i] *= vmax / sp;
        vy[i] *= vmax / sp;
      }
      spin[i] += (vx[i] * 0.02 - spin[i]) * 0.1;
      ang[i] += spin[i];
    }
    // Viscosity: speeds blend toward the neighbours', so a splash travels
    // as one sheet instead of scattering into drops.
    for (var i = 0; i < m0; i++) {
      final cx = home[i] % cols;
      final cy = home[i] ~/ cols;
      var ax = 0.0;
      var ay = 0.0;
      var wt = 0.0;
      for (var yy = cy - 1; yy <= cy + 1; yy++) {
        if (yy < 0 || yy >= rows) continue;
        for (var xx = cx - 1; xx <= cx + 1; xx++) {
          if (xx < 0 || xx >= cols) continue;
          final c = xx + yy * cols;
          for (var a = start[c]; a < start[c + 1]; a++) {
            final j = sorted[a];
            if (j == i) continue;
            final dx = x[j] - x[i];
            final dy = y[j] - y[i];
            final q = math.sqrt(dx * dx + dy * dy) / reachOf;
            if (q >= 1) continue;
            final w = 1 - q;
            ax += vx[j] * w;
            ay += vy[j] * w;
            wt += w;
          }
        }
      }
      if (wt > 0 && age[i] > _fresh) {
        bx[i] = vx[i] + (ax / wt - vx[i]) * _viscosity;
        by[i] = vy[i] + (ay / wt - vy[i]) * _viscosity;
      } else {
        bx[i] = vx[i];
        by[i] = vy[i];
      }
    }
    for (var i = 0; i < m0; i++) {
      vx[i] = bx[i];
      vy[i] = by[i];
    }
  }

  /// Advances by [dt] seconds. False once the pool is still and the finger
  /// has rested, when the frame loop can sleep.
  bool advance(double dt) {
    now += dt;
    _carry += dt;
    final total = math.min(math.max((_carry / _step).round(), 1), 4);
    pace +=
        (math.sqrt(math.pow(px - plx, 2) + math.pow(py - ply, 2)) - pace) *
        0.35;
    final fromX = plx;
    final fromY = ply;
    final toX = px;
    final toY = py;
    var steps = 0;
    while (_carry >= _step && steps < 4) {
      plx = fromX + (toX - fromX) * steps / total;
      ply = fromY + (toY - fromY) * steps / total;
      px = fromX + (toX - fromX) * (steps + 1) / total;
      py = fromY + (toY - fromY) * (steps + 1) / total;
      _stepOnce();
      _carry -= _step;
      steps++;
    }
    if (steps == 4) _carry = 0;
    px = plx = toX;
    py = ply = toY;
    notifyListeners();
    var fast = 0.0;
    for (var i = 0; i < poured; i += 3) {
      fast = math.max(fast, vx[i].abs() + vy[i].abs());
    }
    calm = fast < 0.3 && poured == n && !pouring ? calm + dt : 0;
    return !(calm > 1 && now - lastMove > 1.5 && !holding);
  }

  void pointerAt(Offset at) {
    if (!touching) {
      plx = at.dx;
      ply = at.dy;
    }
    px = at.dx;
    py = at.dy;
    touching = true;
    lastMove = now;
  }

  void pointerGone() {
    touching = false;
    holding = false;
  }
}

/// A box that fills with a liquid made of stickers (owner, 2026-12-08: the
/// Suskii Meet banner). As it first appears the stickers pour in, run out
/// along the floor and rise up the walls; a finger is a solid ball moving
/// through them, and holding a finger down pours a stream of them from it.
/// With an [obstacle] they flow round it, so a headline there stays clear.
///
/// [child] is drawn under the stickers and receives the taps: the stickers
/// themselves never take a pointer. With [animate] false, or with the
/// platform's reduce-motion setting on, the stickers are simply there, still.
class SStickerFlood extends StatefulWidget {
  const SStickerFlood({
    required this.child,
    super.key,
    this.stickers = meetStickers,
    this.size = 0.15,
    this.fill = 1,
    this.obstacle,
    this.animate = true,
    this.delay = const Duration(milliseconds: 250),
  });

  /// The banner's stickers, in the order they are dealt.
  static const List<String> meetStickers = <String>[
    'heart',
    'smiley',
    'vinyl',
    'starGold',
    'headphones',
    'tongue',
    'heartPink',
    'camera',
    'daisy',
    'controller',
    'laugh',
    'note',
    'starPurple',
    'popcorn',
    'cool',
    'mic',
    'sparkle',
    'sneaker',
    'wink',
    'cup',
    'eightball',
    'rocket',
    'lips',
    'clapper',
    'glasses',
    'cap',
    'star',
    'megaphone',
    'planet',
    'play',
  ];

  /// Every sticker on the sheet.
  static Iterable<String> get sheet => _sheet.keys;

  /// Where the stickers of a still flood lie in a box of [box], and how close
  /// a centre may come to a wall or to [obstacle]: what a test needs to check
  /// that no sticker rests on the words.
  @visibleForTesting
  static ({List<Offset> centres, double margin}) debugStillLayout(
    Size box, {
    double size = 0.15,
    double fill = 1,
    RRect? obstacle,
    List<String> stickers = meetStickers,
  }) {
    final flood = _Flood(stickers)
      ..layout(
        box,
        sizeShare: size,
        fill: fill,
        around: obstacle,
        settled: true,
      );
    final centres = <Offset>[
      for (var i = 0; i < flood.n; i++) Offset(flood.x[i], flood.y[i]),
    ];
    final margin = flood.lo;
    flood.dispose();
    return (centres: centres, margin: margin);
  }

  final Widget child;
  final List<String> stickers;

  /// A sticker's size as a share of the box's shorter side.
  final double size;

  /// How much of the room left round the obstacle the stickers take up.
  final double fill;

  final RRect? obstacle;
  final bool animate;
  final Duration delay;

  @override
  State<SStickerFlood> createState() => _SStickerFloodState();
}

class _SStickerFloodState extends State<SStickerFlood>
    with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  late final _Flood _flood = _Flood(widget.stickers);
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  Size? _laidOut;
  RRect? _laidAround;
  bool _poured = false;
  Timer? _holdTimer;
  Offset? _downAt;

  @override
  bool get wantKeepAlive => true;

  bool _reduceMotion = false;

  bool get _still => !widget.animate || _reduceMotion;

  @override
  void didUpdateWidget(SStickerFlood old) {
    super.didUpdateWidget(old);
    if (old.stickers.join(',') != widget.stickers.join(',')) {
      _flood.names = widget.stickers;
      _laidOut = null;
    }
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _ticker.dispose();
    _flood.dispose();
    super.dispose();
  }

  void _ensureLayout(Size size) {
    if (size.isEmpty) return;
    if (size == _laidOut && widget.obstacle == _laidAround) return;
    final first = _laidOut == null;
    _laidOut = size;
    _laidAround = widget.obstacle;
    // A box that changes size afterwards (a rotation, larger text) settles
    // at once: the pour is for arriving, not for every relayout.
    final settled = _still || _poured || !first;
    _flood.layout(
      size,
      sizeShare: widget.size,
      fill: widget.fill,
      around: widget.obstacle,
      settled: settled,
    );
    if (!settled) {
      _poured = true;
      _flood.startPour(widget.delay.inMicroseconds / 1e6);
      _wake();
    }
  }

  void _wake() {
    if (_still || _ticker.isActive) return;
    _last = Duration.zero;
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    if (!_flood.advance(dt)) _ticker.stop();
  }

  void _down(PointerDownEvent event) {
    if (_still) return;
    _flood.pointerAt(event.localPosition);
    _downAt = event.localPosition;
    _holdTimer?.cancel();
    _holdTimer = Timer(const Duration(milliseconds: 450), () {
      _flood.holding = true;
      _wake();
    });
    _wake();
  }

  void _move(PointerEvent event) {
    if (_still) return;
    final from = _downAt;
    if (from != null && (event.localPosition - from).distance > 12) {
      _holdTimer?.cancel();
    }
    _flood.pointerAt(event.localPosition);
    _wake();
  }

  void _up(PointerEvent event) {
    _holdTimer?.cancel();
    _downAt = null;
    _flood.pointerGone();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_still && _ticker.isActive) _ticker.stop();
    final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerHover: _move,
      onPointerUp: _up,
      onPointerCancel: _up,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          widget.child,
          IgnorePointer(
            child: LayoutBuilder(
              builder: (context, constraints) {
                _ensureLayout(constraints.biggest);
                return CustomPaint(painter: _FloodPainter(_flood, ratio));
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _FloodPainter extends CustomPainter {
  _FloodPainter(this.flood, this.ratio) : super(repaint: flood);

  final _Flood flood;
  final double ratio;
  final Paint _paint = Paint()..filterQuality = FilterQuality.low;

  @override
  void paint(Canvas canvas, Size size) {
    final count = flood.poured;
    if (count == 0 || flood.names.isEmpty) return;
    final cell = (flood.half * 2 * ratio).ceilToDouble();
    final atlas = _Atlas.of(flood.names, cell);
    final transforms = Float32List(count * 4);
    final rects = Float32List(count * 4);
    final anchor = cell / 2;
    for (var i = 0; i < count; i++) {
      // Let go at about half size, grown to full as it gets moving; a fast
      // piece swells a little with its speed; a recycled one shrinks away.
      final t = math.min(1.0, flood.age[i] / _grow);
      final grow = 0.5 + 0.5 * t * t * (3 - 2 * t);
      final speed =
          math.sqrt(flood.vx[i] * flood.vx[i] + flood.vy[i] * flood.vy[i]) /
          _step;
      final swell = 1 + math.min(0.75, speed / 2000);
      final leave = flood.leaving[i] > 0 ? flood.leaving[i] / _leave : 1.0;
      final s = grow * swell * leave * flood.half * 2 / cell;
      final c = math.cos(flood.ang[i]) * s;
      final sn = math.sin(flood.ang[i]) * s;
      transforms
        ..[i * 4] = c
        ..[i * 4 + 1] = sn
        ..[i * 4 + 2] = flood.x[i] - c * anchor + sn * anchor
        ..[i * 4 + 3] = flood.y[i] - sn * anchor - c * anchor;
      final k = flood.kind[i];
      final left = (k % atlas.columns) * cell;
      final top = (k ~/ atlas.columns) * cell;
      rects
        ..[i * 4] = left
        ..[i * 4 + 1] = top
        ..[i * 4 + 2] = left + cell
        ..[i * 4 + 3] = top + cell;
    }
    canvas.drawRawAtlas(
      atlas.image,
      transforms,
      rects,
      null,
      null,
      null,
      _paint,
    );
  }

  @override
  bool shouldRepaint(_FloodPainter old) =>
      old.flood != flood || old.ratio != ratio;
}
