import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../tokens/colors.dart';
import '../tokens/elevation.dart';
import '../tokens/spacing.dart';
import 'buttons.dart';
import 'motion.dart';

/// A long lens: two shallow arches meeting in a soft point at either end,
/// like an eye or a grain of rice (owner, 2026-12-08: the Suskii AI and New
/// request buttons on the home screen).
///
/// [tipAngle] is the angle, in degrees from the horizontal, at which the
/// arches meet: 90 rounds the ends like an ellipse, smaller is sharper. It is
/// an angle rather than a share of the width so the points look the same on
/// every screen.
class SLensBorder extends OutlinedBorder {
  const SLensBorder({super.side, this.tipAngle = 45});

  final double tipAngle;

  /// How far each arch's handles reach in from the points.
  static double _reach(Rect rect, double tipAngle) {
    final lift = rect.height * 2 / 3;
    final angle = tipAngle.clamp(5.0, 90.0) * math.pi / 180;
    final reach = angle >= math.pi / 2 - 1e-6 ? 0.0 : lift / math.tan(angle);
    return math.min(reach, rect.width / 3);
  }

  static Path lensPath(Rect rect, {double tipAngle = 45}) {
    // Each arch is a cubic whose middle touches the edge: handles two thirds
    // of the height off the centre line put the curve's peak exactly there.
    final lift = rect.height * 2 / 3;
    final reach = _reach(rect, tipAngle);
    final cy = rect.center.dy;
    return Path()
      ..moveTo(rect.left, cy)
      ..cubicTo(
        rect.left + reach,
        cy - lift,
        rect.right - reach,
        cy - lift,
        rect.right,
        cy,
      )
      ..cubicTo(
        rect.right - reach,
        cy + lift,
        rect.left + reach,
        cy + lift,
        rect.left,
        cy,
      )
      ..close();
  }

  /// Half the lens's height at [x] from its left point, for laying content
  /// out inside it: content of half-height h fits where this is at least h.
  static double halfHeightAt(Size size, double x, {double tipAngle = 45}) {
    final rect = Offset.zero & size;
    final reach = _reach(rect, tipAngle);
    final lift = size.height * 2 / 3;
    final along = x.clamp(0.0, size.width);
    // Solve x(t) = along on the upper arch by bisection; x(t) is monotonic.
    var lo = 0.0;
    var hi = 0.5;
    if (along > size.width / 2) {
      return halfHeightAt(size, size.width - along, tipAngle: tipAngle);
    }
    for (var i = 0; i < 30; i++) {
      final t = (lo + hi) / 2;
      final u = 1 - t;
      final xt =
          3 * u * u * t * reach +
          3 * u * t * t * (size.width - reach) +
          t * t * t * size.width;
      if (xt < along) {
        lo = t;
      } else {
        hi = t;
      }
    }
    final t = (lo + hi) / 2;
    return 3 * t * (1 - t) * lift;
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      lensPath(rect, tipAngle: tipAngle);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      lensPath(rect.deflate(side.strokeInset), tipAngle: tipAngle);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none || side.width == 0) return;
    canvas.drawPath(
      lensPath(
        rect.inflate(side.strokeOffset / 2 - side.width / 2),
        tipAngle: tipAngle,
      ),
      side.toPaint(),
    );
  }

  @override
  SLensBorder copyWith({BorderSide? side, double? tipAngle}) =>
      SLensBorder(side: side ?? this.side, tipAngle: tipAngle ?? this.tipAngle);

  @override
  ShapeBorder scale(double t) =>
      SLensBorder(side: side.scale(t), tipAngle: tipAngle);

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => a is SLensBorder
      ? SLensBorder(
          side: BorderSide.lerp(a.side, side, t),
          tipAngle: a.tipAngle + (tipAngle - a.tipAngle) * t,
        )
      : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) => b is SLensBorder
      ? SLensBorder(
          side: BorderSide.lerp(side, b.side, t),
          tipAngle: tipAngle + (b.tipAngle - tipAngle) * t,
        )
      : super.lerpTo(b, t);

  @override
  bool operator ==(Object other) =>
      other is SLensBorder && other.side == side && other.tipAngle == tipAngle;

  @override
  int get hashCode => Object.hash(side, tipAngle);
}

/// A button in the [SLensBorder] shape, in the [SButton] colours: primary is
/// the brand gradient with its glow, secondary is tonal with an outline.
///
/// The icon sits towards the left point and [child] (or [label] as text)
/// fills the middle, kept inside the lens. [label] is what a screen reader
/// says, so it should describe the action even when [child] shows something
/// else, such as lines that take turns.
class SLensButton extends StatelessWidget {
  const SLensButton({
    required this.label,
    required this.onPressed,
    super.key,
    this.icon,
    this.child,
    this.variant = SButtonVariant.primary,
    this.height = 72,
    this.semanticsHint,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget? child;
  final SButtonVariant variant;
  final double height;
  final String? semanticsHint;

  static const SLensBorder _shape = SLensBorder();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final palette = context.sColors;
    final disabled = onPressed == null;
    final (
      Color fg,
      Color? bg,
      Gradient? gradient,
      BorderSide side,
    ) = switch (variant) {
      SButtonVariant.primary => (
        palette.onGradient,
        null,
        LinearGradient(colors: palette.gradient),
        BorderSide.none,
      ),
      SButtonVariant.secondary => (
        scheme.onSurface,
        scheme.surfaceContainerHighest,
        null,
        BorderSide(color: scheme.outlineVariant),
      ),
      SButtonVariant.ghost => (
        scheme.primary,
        Colors.transparent,
        null,
        BorderSide(color: scheme.outline),
      ),
      SButtonVariant.danger => (
        scheme.onError,
        scheme.error,
        null,
        BorderSide.none,
      ),
    };
    final foreground = disabled ? scheme.onSurfaceVariant : fg;
    final shape = _shape.copyWith(side: disabled ? BorderSide.none : side);
    final decoration = ShapeDecoration(
      shape: shape,
      color: disabled ? scheme.surfaceContainerHigh : bg,
      gradient: disabled ? null : gradient,
      shadows: !disabled && gradient != null
          ? SElevation.glow(palette.glow)
          : null,
    );

    return Semantics(
      button: true,
      enabled: !disabled,
      label: label,
      hint: semanticsHint,
      // The InkWell's own action is excluded with its semantics, so the
      // node carries the tap itself: a screen reader can press it.
      onTap: onPressed,
      excludeSemantics: true,
      child: SPressable(
        enabled: !disabled,
        child: SizedBox(
          height: math.max(height, SSpacing.minTouchTarget),
          child: DecoratedBox(
            decoration: decoration,
            child: Material(
              type: MaterialType.transparency,
              shape: shape,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                customBorder: shape,
                onTap: onPressed,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final size = constraints.biggest;
                    final h = size.height;
                    // The icon sits where the lens is tall enough for it,
                    // the words between two insets mirrored either side so
                    // they stay centred in the lens.
                    const iconSize = 20.0;
                    var iconX = 0.0;
                    while (iconX < size.width / 4 &&
                        SLensBorder.halfHeightAt(size, iconX) <
                            iconSize / 2 + 6) {
                      iconX += 2;
                    }
                    var inset = icon == null ? 0.0 : iconX + iconSize + 8;
                    // Two lines of label text fit where the lens is at least
                    // this tall.
                    final textHalf = h * 0.3;
                    while (inset < size.width / 3 &&
                        SLensBorder.halfHeightAt(size, inset) < textHalf) {
                      inset += 2;
                    }
                    return DefaultTextStyle.merge(
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: foreground,
                      ),
                      textAlign: TextAlign.center,
                      child: IconTheme.merge(
                        data: IconThemeData(color: foreground, size: iconSize),
                        child: Stack(
                          alignment: Alignment.center,
                          children: <Widget>[
                            if (icon != null)
                              PositionedDirectional(
                                start: iconX,
                                child: Icon(icon),
                              ),
                            Padding(
                              padding: EdgeInsets.symmetric(horizontal: inset),
                              child:
                                  child ??
                                  Text(
                                    label,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
