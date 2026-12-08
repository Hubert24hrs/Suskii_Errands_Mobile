import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../tokens/colors.dart';
import '../tokens/elevation.dart';
import '../tokens/radius.dart';
import '../tokens/spacing.dart';
import 'buttons.dart';
import 'motion.dart';

/// A large home-screen button in the [SButton] shape, a rounded rectangle,
/// taller than a form button and able to hold content of its own: lines that
/// take turns ([SParticleText]), or faded art behind the label (owner,
/// 2026-12-08: the Suskii AI and New request buttons).
///
/// [variant] picks the [SButton] colours. [color] replaces the fill, with
/// [foreground] for the words and the icon over it and a hairline of the
/// same colour round the edge. [image] is drawn over the fill at
/// [imageOpacity]. [labelWeight] makes the label heavier or lighter than the
/// theme's. [label] is what a screen reader says, so it should describe the
/// action even when [child] shows something else.
class SHeroButton extends StatelessWidget {
  const SHeroButton({
    required this.label,
    required this.onPressed,
    super.key,
    this.icon,
    this.child,
    this.variant = SButtonVariant.primary,
    this.height = 64,
    this.semanticsHint,
    this.color,
    this.foreground,
    this.image,
    this.imageOpacity = 0.16,
    this.labelWeight,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget? child;
  final SButtonVariant variant;
  final double height;
  final String? semanticsHint;
  final Color? color;
  final Color? foreground;
  final ImageProvider? image;
  final double imageOpacity;
  final FontWeight? labelWeight;

  static const double _iconSize = 20;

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
    final custom = color != null;
    final ink = foreground ?? fg;
    final foregroundColor = disabled ? scheme.onSurfaceVariant : ink;
    final fillGradient = custom || disabled ? null : gradient;
    final shape = RoundedRectangleBorder(
      borderRadius: SRadius.borderMd,
      side: disabled
          ? BorderSide.none
          : custom
          ? BorderSide(color: ink.withValues(alpha: 0.16))
          : side,
    );
    final decoration = ShapeDecoration(
      shape: shape,
      color: disabled ? scheme.surfaceContainerHigh : (color ?? bg),
      gradient: fillGradient,
      image: image == null
          ? null
          : DecorationImage(
              image: image!,
              fit: BoxFit.cover,
              opacity: imageOpacity,
            ),
      shadows: fillGradient != null ? SElevation.glow(palette.glow) : null,
    );
    // The words stay centred on the button: the icon's room is kept on both
    // sides.
    final inset = icon == null
        ? SSpacing.md
        : SSpacing.md + _iconSize + SSpacing.sm;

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
                // The theme's ink is dark in light mode and would vanish on
                // a dark fill.
                overlayColor: custom
                    ? WidgetStatePropertyAll<Color>(ink.withValues(alpha: 0.12))
                    : null,
                onTap: onPressed,
                child: DefaultTextStyle.merge(
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: foregroundColor,
                    fontWeight: labelWeight,
                    // The label font is variable: the weight axis has to
                    // move with fontWeight or the glyphs do not change.
                    fontVariations: labelWeight == null
                        ? null
                        : <FontVariation>[
                            FontVariation.weight(labelWeight!.value.toDouble()),
                          ],
                  ),
                  textAlign: TextAlign.center,
                  child: IconTheme.merge(
                    data: IconThemeData(
                      color: foregroundColor,
                      size: _iconSize,
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: inset),
                          child: Center(
                            child:
                                child ??
                                Text(
                                  label,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                ),
                          ),
                        ),
                        if (icon != null)
                          PositionedDirectional(
                            start: SSpacing.md,
                            top: 0,
                            bottom: 0,
                            child: Center(child: Icon(icon)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
