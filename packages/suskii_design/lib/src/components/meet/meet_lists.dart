import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../tokens/meet_colors.dart';
import '../../tokens/radius.dart';
import '../../tokens/spacing.dart';
import 'meet_card.dart';
import 'meet_photo.dart';

/// A story ring: one gradient segment per unseen status, grey once seen, and
/// a "+" on your own. Statuses are never a feed (D13).
class SStoryRing extends StatelessWidget {
  const SStoryRing({
    super.key,
    required this.photoPath,
    required this.label,
    this.segments = 1,
    this.seen = 0,
    this.isMe = false,
    this.onTap,
    this.semanticLabel,
  });

  final String? photoPath;
  final String label;
  final int segments;
  final int seen;
  final bool isMe;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Semantics(
      button: onTap != null,
      label: semanticLabel ?? label,
      // The child's tap is excluded with its semantics, so the node carries it:
      // without this a screen reader finds nothing to press (audit 2026-12-19).
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: SRadius.borderMd,
        child: SizedBox(
          width: 72,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SizedBox(
                width: 64,
                height: 64,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _SegmentsPainter(
                          segments: math.max(segments, 1),
                          seen: seen,
                          colors: m.loveGradient,
                          grey: const Color(0xFF2C3A57),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(5),
                          child: ClipOval(
                            child: SNetworkPhoto(path: photoPath),
                          ),
                        ),
                      ),
                    ),
                    if (isMe)
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(colors: m.loveGradient),
                            border: Border.all(color: m.background, width: 2),
                          ),
                          child: Icon(
                            Icons.add_rounded,
                            size: 14,
                            color: m.onLove,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: SSpacing.xs),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: m.onBubbleTheirs,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SegmentsPainter extends CustomPainter {
  _SegmentsPainter({
    required this.segments,
    required this.seen,
    required this.colors,
    required this.grey,
  });

  final int segments;
  final int seen;
  final List<Color> colors;
  final Color grey;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1.5);
    final gap = segments > 1 ? 0.12 : 0.0;
    final sweep = (math.pi * 2) / segments;
    for (var i = 0; i < segments; i++) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round;
      if (i < seen) {
        paint.color = grey;
      } else {
        paint.shader = SweepGradient(colors: colors)
            .createShader(Offset.zero & size);
      }
      canvas.drawArc(
        rect,
        -math.pi / 2 + i * sweep + gap / 2,
        sweep - gap,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SegmentsPainter old) =>
      old.segments != segments || old.seen != seen;
}

/// The Nearby header's "Visible / Hidden" switch (`meet_set_discoverable`).
class SVisibleToggle extends StatelessWidget {
  const SVisibleToggle({
    super.key,
    required this.visible,
    required this.visibleLabel,
    required this.hiddenLabel,
    this.onChanged,
  });

  final bool visible;
  final String visibleLabel;
  final String hiddenLabel;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final ink = visible
        ? m.likeStamp
        : Theme.of(context).colorScheme.onSurfaceVariant;
    return Semantics(
      toggled: visible,
      label: visible ? visibleLabel : hiddenLabel,
      // The child's tap is excluded with its semantics, so the node carries it:
      // without this a screen reader finds nothing to press (audit 2026-12-19).
      onTap: onChanged == null ? null : () => onChanged!(!visible),
      excludeSemantics: true,
      child: InkWell(
        borderRadius: SRadius.borderPill,
        onTap: onChanged == null ? null : () => onChanged!(!visible),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: SSpacing.md),
          decoration: BoxDecoration(
            color: visible
                ? m.likeStamp.withValues(alpha: 0.16)
                : m.bubbleTheirs,
            borderRadius: SRadius.borderPill,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                visible
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                size: 16,
                color: ink,
              ),
              const SizedBox(width: 6),
              Text(
                visible ? visibleLabel : hiddenLabel,
                style: TextStyle(
                  color: ink,
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Initials overlapping in a row ("N going"): never photos of attendees.
class SAvatarStack extends StatelessWidget {
  const SAvatarStack({super.key, required this.initials, this.size = 26});

  final List<String> initials;
  final double size;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final shown = initials.take(4).toList();
    return SizedBox(
      height: size,
      width: shown.isEmpty ? 0 : size + (shown.length - 1) * size * 0.65,
      child: Stack(
        children: <Widget>[
          for (var i = 0; i < shown.length; i++)
            Positioned(
              left: i * size * 0.65,
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: m
                        .placeholderGradients[i % m.placeholderGradients.length]
                        .take(2)
                        .toList(),
                  ),
                  border: Border.all(color: m.surface, width: 2),
                ),
                alignment: Alignment.center,
                child: Text(
                  shown[i],
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: size * 0.42,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A meet-up as a perforated ticket (the approved Nearby mockup): a cover in
/// the topic's gradient with the day, the details, a dashed tear line and
/// "N going".
class STicketCard extends StatelessWidget {
  const STicketCard({
    super.key,
    required this.day,
    required this.month,
    required this.title,
    required this.when,
    required this.where,
    required this.goingLabel,
    this.hostInitial,
    this.attendeeInitials = const <String>[],
    this.coverColors,
    this.onTap,
    this.menu,
  });

  final String day;
  final String month;
  final String title;
  final String when;
  final String where;
  final String goingLabel;
  final String? hostInitial;
  final List<String> attendeeInitials;
  final List<Color>? coverColors;
  final VoidCallback? onTap;

  /// An overflow button in the bottom right corner, beside "N going". It is
  /// a button of its own to a screen reader, not part of the card.
  final Widget? menu;

  @override
  Widget build(BuildContext context) {
    final menu = this.menu;
    if (menu == null) return _card(context);
    return Stack(
      // The card keeps the size it has on its own.
      fit: StackFit.passthrough,
      children: <Widget>[
        _card(context),
        Positioned(right: 0, bottom: SSpacing.xs, child: menu),
      ],
    );
  }

  Widget _card(BuildContext context) {
    final m = context.meetColors;
    final cover = coverColors ?? m.placeholderGradients[1];
    return Semantics(
      button: onTap != null,
      label: '$title, $when, $where, $goingLabel',
      // The child's tap is excluded with its semantics, so the node carries it:
      // without this a screen reader finds nothing to press (audit 2026-12-19).
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        child: ClipPath(
          clipper: const _TicketClipper(notchAt: 96, radius: 10),
          child: Container(
            color: m.surface,
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Container(
                    width: 96,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: cover,
                      ),
                    ),
                    padding: const EdgeInsets.all(SSpacing.md),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Text(day, style: meetDisplayStyle(26, Colors.white)),
                        Text(
                          month.toUpperCase(),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                            letterSpacing: 1.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  CustomPaint(
                    size: const Size(1, double.infinity),
                    painter: _DashPainter(color: const Color(0xFF2C3A57)),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(SSpacing.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: meetDisplayStyle(17, m.onBubbleTheirs),
                          ),
                          const SizedBox(height: SSpacing.xs),
                          _line(context, Icons.schedule_rounded, when),
                          _line(context, Icons.place_outlined, where),
                          const SizedBox(height: SSpacing.sm),
                          Row(
                            children: <Widget>[
                              if (hostInitial != null) ...<Widget>[
                                SAvatarStack(
                                  initials: <String>[hostInitial!],
                                  size: 24,
                                ),
                                const SizedBox(width: SSpacing.sm),
                              ],
                              SAvatarStack(
                                initials: attendeeInitials,
                                size: 24,
                              ),
                              const SizedBox(width: SSpacing.sm),
                              Flexible(
                                child: Text(
                                  goingLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: m.loveText,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              if (menu != null)
                                const SizedBox(width: SSpacing.xxl),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _line(BuildContext context, IconData icon, String text) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 14, color: muted),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: muted, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _TicketClipper extends CustomClipper<Path> {
  const _TicketClipper({required this.notchAt, required this.radius});

  final double notchAt;
  final double radius;

  @override
  Path getClip(Size size) {
    final rounded = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(18)),
      );
    final notches = Path()
      ..addOval(Rect.fromCircle(center: Offset(notchAt, 0), radius: radius))
      ..addOval(
        Rect.fromCircle(center: Offset(notchAt, size.height), radius: radius),
      );
    return Path.combine(PathOperation.difference, rounded, notches);
  }

  @override
  bool shouldReclip(_TicketClipper old) =>
      old.notchAt != notchAt || old.radius != radius;
}

class _DashPainter extends CustomPainter {
  _DashPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    for (var y = 14.0; y < size.height - 14; y += 8) {
      canvas.drawLine(Offset(0, y), Offset(0, y + 4), paint);
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) => old.color != color;
}

/// A Nearby tile: photo, first name and age, the band and activity.
class SNearbyTile extends StatelessWidget {
  const SNearbyTile({
    super.key,
    required this.photoPath,
    required this.title,
    this.subtitle,
    this.verified = false,
    this.verifiedLabel = '',
    this.onTap,
  });

  final String? photoPath;
  final String title;

  /// "Active today".
  final String? subtitle;
  final bool verified;
  final String verifiedLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Semantics(
      button: onTap != null,
      label: subtitle == null ? title : '$title, $subtitle',
      // The child's tap is excluded with its semantics, so the node carries it:
      // without this a screen reader finds nothing to press (audit 2026-12-19).
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        child: ClipRRect(
          borderRadius: SRadius.borderLg,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              SNetworkPhoto(path: photoPath),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: m.photoScrim,
                    stops: const <double>[0.35, 0.7, 1],
                  ),
                ),
              ),
              Positioned(
                left: 10,
                right: 10,
                bottom: 10,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: meetDisplayStyle(16, m.onPhoto),
                          ),
                        ),
                        if (verified) ...<Widget>[
                          const SizedBox(width: 4),
                          SVerifiedTick(size: 14, semanticLabel: verifiedLabel),
                        ],
                      ],
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: m.onPhotoMuted, fontSize: 12),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
