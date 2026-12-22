import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../tokens/meet_colors.dart';
import '../../tokens/radius.dart';
import '../../tokens/spacing.dart';
import 'meet_card.dart';
import 'meet_photo.dart';

/// "It's a Match!": two tilted photo cards over a blurred glow, the white
/// heart disc between them, and the words in the love colour (the approved
/// Match mockup). Static under reduced motion; there is no animation to
/// switch off yet, which is the point.
class SMatchCelebration extends StatelessWidget {
  const SMatchCelebration({
    super.key,
    required this.myPhotoPath,
    required this.theirPhotoPath,
    required this.lead,
    required this.headline,
    required this.semanticLabel,
  });

  final String? myPhotoPath;
  final String? theirPhotoPath;

  /// "It's a".
  final String lead;

  /// "Match!".
  final String headline;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    Widget tilted(String? path, double degrees, Alignment alignment) => Align(
      alignment: alignment,
      child: Transform.rotate(
        angle: degrees * math.pi / 180,
        child: Container(
          width: 150,
          height: 210,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Colors.white, width: 3),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0x80000000),
                blurRadius: 40,
                offset: Offset(0, 18),
              ),
            ],
          ),
          child: SNetworkPhoto(
            path: path,
            borderRadius: BorderRadius.circular(19),
          ),
        ),
      ),
    );
    return Semantics(
      label: semanticLabel,
      container: true,
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(
            height: 270,
            width: 340,
            child: Stack(
              children: <Widget>[
                tilted(myPhotoPath, -9, const Alignment(-1, -0.6)),
                tilted(theirPhotoPath, 8, const Alignment(1, -1)),
                Align(
                  alignment: const Alignment(0, 0.95),
                  child: Container(
                    width: 68,
                    height: 68,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: m.love.withValues(alpha: 0.5),
                          blurRadius: 30,
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.favorite_rounded,
                      color: m.love,
                      size: 34,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: SSpacing.lg),
          Text(lead, style: meetDisplayStyle(24, m.onBubbleTheirs)),
          Text(headline, style: meetDisplayStyle(58, m.loveText)),
        ],
      ),
    );
  }
}

/// A pill composer with emoji quick replies that send at once and a
/// love-gradient send button (match screen and chat).
class SQuickReplyBar extends StatefulWidget {
  const SQuickReplyBar({
    super.key,
    required this.hintText,
    required this.sendLabel,
    required this.onSend,
    this.quickReplies = const <String>[],
    this.onQuickReply,
    this.enabled = true,
    this.disabledText,
    this.leading,
    this.controller,
  });

  /// Owned by the caller, who clears it after a delivered send and never
  /// after a block, so the draft survives a refusal.
  final TextEditingController? controller;
  final String hintText;
  final String sendLabel;
  final ValueChanged<String> onSend;
  final List<String> quickReplies;
  final ValueChanged<String>? onQuickReply;
  final bool enabled;

  /// Shown instead of the field while sending is restricted.
  final String? disabledText;

  /// A slot before the field (the games die in chat).
  final Widget? leading;

  @override
  State<SQuickReplyBar> createState() => _SQuickReplyBarState();
}

class _SQuickReplyBarState extends State<SQuickReplyBar> {
  TextEditingController? _own;
  TextEditingController get _text =>
      widget.controller ?? (_own ??= TextEditingController());

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  void _send() {
    final value = _text.text.trim();
    if (value.isEmpty || !widget.enabled) return;
    widget.onSend(value);
  }

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (widget.quickReplies.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: SSpacing.sm),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                for (final e in widget.quickReplies)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SSpacing.xs,
                    ),
                    child: Material(
                      color: m.bubbleTheirs,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: widget.enabled
                            ? () => widget.onQuickReply?.call(e)
                            : null,
                        child: SizedBox(
                          width: SSpacing.minTouchTarget,
                          height: SSpacing.minTouchTarget,
                          child: Center(
                            child: Text(
                              e,
                              style: const TextStyle(fontSize: 22),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        Row(
          children: <Widget>[
            ?widget.leading,
            Expanded(
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsets.symmetric(horizontal: SSpacing.lg),
                decoration: BoxDecoration(
                  color: m.bubbleTheirs,
                  // A pill's ends would cut into words that take several lines.
                  borderRadius: widget.enabled
                      ? SRadius.borderPill
                      : SRadius.borderLg,
                ),
                alignment: Alignment.centerLeft,
                child: widget.enabled
                    ? TextField(
                        key: const ValueKey<String>('meet.composer.field'),
                        controller: _text,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 1000,
                        textCapitalization: TextCapitalization.sentences,
                        style: TextStyle(color: m.onBubbleTheirs, fontSize: 15),
                        decoration: InputDecoration(
                          hintText: widget.hintText,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          counterText: '',
                          isDense: true,
                        ),
                        onSubmitted: (_) => _send(),
                      )
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: SSpacing.sm,
                        ),
                        child: Text(
                          widget.disabledText ?? '',
                          style: TextStyle(
                            color: m.onBubbleTheirs,
                            fontSize: 14,
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: SSpacing.sm),
            Tooltip(
              message: widget.sendLabel,
              child: Semantics(
                button: true,
                enabled: widget.enabled,
                label: widget.sendLabel,
                // The child's tap is excluded with its semantics, so the node carries it:
                // without this a screen reader finds nothing to press (audit 2026-12-19).
                onTap: _send,
                excludeSemantics: true,
                child: GestureDetector(
                  key: const ValueKey<String>('meet.composer.send'),
                  onTap: _send,
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        colors: widget.enabled
                            ? m.loveGradient
                            : <Color>[m.bubbleTheirs, m.bubbleTheirs],
                      ),
                    ),
                    child: Icon(Icons.send_rounded, color: m.onLove, size: 20),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// A ring that drains over a match's 24 hours. The caller rebuilds it (a
/// one-minute ticker is plenty); it keeps no timer of its own, so a golden
/// is deterministic.
class SCountdownRing extends StatelessWidget {
  const SCountdownRing({
    super.key,
    required this.remaining,
    this.total = const Duration(hours: 24),
    this.size = 64,
    required this.child,
  });

  final Duration remaining;
  final Duration total;
  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final fraction = total.inSeconds == 0
        ? 0.0
        : (remaining.inSeconds / total.inSeconds).clamp(0.0, 1.0);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _RingPainter(
          fraction: fraction,
          track: m.bubbleTheirs,
          colors: m.loveGradient,
        ),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: ClipOval(child: child),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.fraction,
    required this.track,
    required this.colors,
  });

  final double fraction;
  final Color track;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final inset = rect.deflate(1.5);
    canvas.drawArc(
      inset,
      0,
      math.pi * 2,
      false,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    if (fraction <= 0) return;
    canvas.drawArc(
      inset,
      -math.pi / 2,
      math.pi * 2 * fraction,
      false,
      Paint()
        ..shader = SweepGradient(colors: colors).createShader(rect)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.fraction != fraction || old.track != track;
}

/// A new match in the strip: photo in a draining ring, first name below.
class SMatchBubble extends StatelessWidget {
  const SMatchBubble({
    super.key,
    required this.photoPath,
    required this.name,
    this.remaining,
    this.onTap,
    this.semanticLabel,
  });

  final String? photoPath;
  final String name;

  /// Null once the match is engaged (no ring).
  final Duration? remaining;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final photo = SNetworkPhoto(path: photoPath);
    return Semantics(
      button: onTap != null,
      label: semanticLabel ?? name,
      // The child's tap is excluded with its semantics, so the node carries it:
      // without this a screen reader finds nothing to press (audit 2026-12-19).
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: SRadius.borderMd,
        child: SizedBox(
          width: 76,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (remaining != null)
                SCountdownRing(remaining: remaining!, child: photo)
              else
                SizedBox(width: 64, height: 64, child: ClipOval(child: photo)),
              const SizedBox(height: SSpacing.xs),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: m.onBubbleTheirs,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
