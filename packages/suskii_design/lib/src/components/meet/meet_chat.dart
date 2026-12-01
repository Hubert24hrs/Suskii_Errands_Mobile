import 'package:flutter/material.dart';

import '../../tokens/meet_colors.dart';
import '../../tokens/motion.dart';
import '../../tokens/radius.dart';
import '../../tokens/spacing.dart';
import 'meet_card.dart';
import 'meet_photo.dart';

/// An unread count: "9+" past nine.
class SUnreadBadge extends StatelessWidget {
  const SUnreadBadge({super.key, required this.count, this.semanticLabel});

  final int count;
  final String? semanticLabel;

  static String text(int count) => count > 9 ? '9+' : '$count';

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    final m = context.meetColors;
    return Semantics(
      label: semanticLabel,
      excludeSemantics: semanticLabel != null,
      child: Container(
        constraints: const BoxConstraints(minWidth: 20),
        height: 20,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: m.badge,
          borderRadius: SRadius.borderPill,
        ),
        alignment: Alignment.center,
        child: Text(
          text(count),
          style: TextStyle(
            color: m.onBadge,
            fontSize: 11,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

/// Three dots for "typing…". Still under reduced motion.
class STypingDots extends StatefulWidget {
  const STypingDots({super.key, this.color});

  final Color? color;

  @override
  State<STypingDots> createState() => _STypingDotsState();
}

class _STypingDotsState extends State<STypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (SMotion.of(context, SMotion.fast) == Duration.zero) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.meetColors.loveText;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.5),
              child: Opacity(
                opacity: _c.isAnimating
                    ? 0.35 + 0.65 * (((_c.value * 3) - i) % 3 < 1 ? 1 : 0)
                    : 0.8,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A row of the chat list: avatar, name and tick, preview (or typing), time
/// and the unread count.
class SChatTile extends StatelessWidget {
  const SChatTile({
    super.key,
    required this.photoPath,
    required this.name,
    this.verified = false,
    this.verifiedLabel = '',
    this.preview,
    this.typing = false,
    this.timeLabel,
    this.unread = 0,
    this.unreadLabel,
    this.remaining,
    this.onTap,
    this.onLongPress,
  });

  final String? photoPath;
  final String name;
  final bool verified;
  final String verifiedLabel;
  final String? preview;
  final bool typing;
  final String? timeLabel;
  final int unread;
  final String? unreadLabel;

  /// A pending match's time left: the avatar gets the draining ring.
  final Duration? remaining;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final photo = SNetworkPhoto(path: photoPath);
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        child: Row(
          children: <Widget>[
            if (remaining != null)
              _ringed(photo)
            else
              SizedBox(width: 56, height: 56, child: ClipOval(child: photo)),
            const SizedBox(width: SSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: m.onBubbleTheirs,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (verified) ...<Widget>[
                        const SizedBox(width: 6),
                        SVerifiedTick(size: 16, semanticLabel: verifiedLabel),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  if (typing)
                    const STypingDots()
                  else if (preview != null)
                    Text(
                      preview!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: unread > 0
                            ? m.onBubbleTheirs
                            : const Color(0xFFA9B2C8),
                        fontSize: 14,
                        fontWeight: unread > 0
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: SSpacing.sm),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                if (timeLabel != null)
                  Text(
                    timeLabel!,
                    style: const TextStyle(
                      color: Color(0xFFA9B2C8),
                      fontSize: 12,
                    ),
                  ),
                const SizedBox(height: 6),
                SUnreadBadge(count: unread, semanticLabel: unreadLabel),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _ringed(Widget photo) => Builder(
    builder: (context) {
      final m = context.meetColors;
      return Container(
        width: 56,
        height: 56,
        padding: const EdgeInsets.all(2.5),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: SweepGradient(
            colors: <Color>[...m.loveGradient, m.loveGradient.first],
          ),
        ),
        child: ClipOval(child: photo),
      );
    },
  );
}

/// A reaction under a bubble.
class SReactionData {
  const SReactionData({required this.emoji, required this.mine});

  final String emoji;
  final bool mine;
}

/// A chat bubble. Mine: the love gradient with navy text. Theirs: the raised
/// navy. A removed message keeps its place with [removedText].
class SChatBubble extends StatelessWidget {
  const SChatBubble({
    super.key,
    required this.mine,
    this.text,
    this.removedText,
    this.seenLabel,
    this.reactions = const <SReactionData>[],
    this.onLongPress,
    this.emojiOnly = false,
  });

  final bool mine;
  final String? text;

  /// Shown instead of [text] for a message a moderator removed.
  final String? removedText;

  /// "Seen", under my last read message (only with the peer's read receipts).
  final String? seenLabel;
  final List<SReactionData> reactions;

  /// Opens the reactions and report sheet.
  final VoidCallback? onLongPress;

  /// A lone emoji, drawn large and without a bubble.
  final bool emojiOnly;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final removed = text == null;
    final body = emojiOnly && !removed
        ? Text(text!, style: const TextStyle(fontSize: 40))
        : Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.76,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              gradient: mine && !removed
                  ? LinearGradient(colors: m.loveGradient)
                  : null,
              color: mine && !removed ? null : m.bubbleTheirs,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(mine ? 18 : 6),
                bottomRight: Radius.circular(mine ? 6 : 18),
              ),
            ),
            child: Text(
              removed ? (removedText ?? '') : text!,
              style: TextStyle(
                color: mine && !removed ? m.onLove : m.onBubbleTheirs,
                fontSize: 15,
                height: 1.4,
                fontWeight: mine ? FontWeight.w600 : FontWeight.w500,
                fontStyle: removed ? FontStyle.italic : FontStyle.normal,
              ),
            ),
          );
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: mine
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: <Widget>[
            body,
            if (reactions.isNotEmpty)
              Transform.translate(
                offset: const Offset(0, -6),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: m.surface,
                    borderRadius: SRadius.borderPill,
                    border: Border.all(color: m.background, width: 2),
                  ),
                  child: Text(
                    reactions.map((r) => r.emoji).join(),
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
              ),
            if (seenLabel != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  seenLabel!,
                  style: const TextStyle(
                    color: Color(0xFFA9B2C8),
                    fontSize: 11.5,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// An icebreaker round inline in the chat. Before both have answered it
/// shows the options (or that you are waiting); once revealed, both answers
/// flip over with the result chip.
class SGameCard extends StatelessWidget {
  const SGameCard({
    super.key,
    required this.title,
    required this.prompt,
    this.options,
    this.onChoose,
    this.statusLine,
    this.myAnswer,
    this.theirAnswer,
    this.resultLabel,
  });

  /// "This or that".
  final String title;
  final String prompt;

  /// Choices still open to the caller; null once answered or for free text.
  final List<String>? options;
  final ValueChanged<int>? onChoose;

  /// "Waiting for Kofi", "Kofi answered — your turn".
  final String? statusLine;

  /// Revealed answers.
  final String? myAnswer;
  final String? theirAnswer;

  /// "Same pick!".
  final String? resultLabel;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: SSpacing.sm),
      padding: const EdgeInsets.all(SSpacing.lg),
      decoration: BoxDecoration(
        color: m.surface,
        borderRadius: SRadius.borderLg,
        border: Border.all(color: m.bubbleTheirs),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.casino_outlined, color: m.loveText, size: 18),
              const SizedBox(width: SSpacing.xs),
              Text(
                title,
                style: TextStyle(
                  color: m.loveText,
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          const SizedBox(height: SSpacing.sm),
          Text(prompt, style: meetDisplayStyle(18, m.onBubbleTheirs)),
          if (options != null) ...<Widget>[
            const SizedBox(height: SSpacing.md),
            for (var i = 0; i < options!.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: SSpacing.sm),
                child: OutlinedButton(
                  key: ValueKey<String>('meet.game.option.$i'),
                  onPressed: onChoose == null ? null : () => onChoose!(i),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: m.onBubbleTheirs,
                    side: BorderSide(color: m.loveText),
                    minimumSize: const Size.fromHeight(SSpacing.minTouchTarget),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(options![i]),
                ),
              ),
          ],
          if (myAnswer != null || theirAnswer != null) ...<Widget>[
            const SizedBox(height: SSpacing.md),
            Row(
              children: <Widget>[
                if (myAnswer != null)
                  Expanded(child: _answer(context, myAnswer!, true)),
                if (myAnswer != null && theirAnswer != null)
                  const SizedBox(width: SSpacing.sm),
                if (theirAnswer != null)
                  Expanded(child: _answer(context, theirAnswer!, false)),
              ],
            ),
          ],
          if (resultLabel != null) ...<Widget>[
            const SizedBox(height: SSpacing.md),
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: SSpacing.md,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: m.loveGradient),
                  borderRadius: SRadius.borderPill,
                ),
                child: Text(
                  resultLabel!,
                  style: TextStyle(
                    color: m.onLove,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          ],
          if (statusLine != null) ...<Widget>[
            const SizedBox(height: SSpacing.sm),
            Text(
              statusLine!,
              style: const TextStyle(color: Color(0xFFA9B2C8), fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }

  Widget _answer(BuildContext context, String text, bool mine) {
    final m = context.meetColors;
    return Container(
      padding: const EdgeInsets.all(SSpacing.md),
      decoration: BoxDecoration(
        color: mine ? null : m.bubbleTheirs,
        gradient: mine ? LinearGradient(colors: m.loveGradient) : null,
        borderRadius: SRadius.borderMd,
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: mine ? m.onLove : m.onBubbleTheirs,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// The inline banner for a message the filter refused (no bubble is drawn,
/// the draft stays) or a restriction.
class SSafetyBanner extends StatelessWidget {
  const SSafetyBanner({super.key, required this.message, this.icon});

  final String message;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(SSpacing.md),
        decoration: BoxDecoration(
          color: const Color(0xFF3A1420),
          borderRadius: SRadius.borderMd,
          border: Border.all(color: m.passStamp.withValues(alpha: 0.6)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(icon ?? Icons.shield_outlined, color: m.passStamp, size: 20),
            const SizedBox(width: SSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: m.onBubbleTheirs,
                  fontSize: 14,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The first-chat safety tip ("Keep chatting on Suskii…").
class SSafetyTipCard extends StatelessWidget {
  const SSafetyTipCard({
    super.key,
    required this.title,
    required this.body,
    this.onDismiss,
    this.dismissLabel = '',
  });

  final String title;
  final String body;
  final VoidCallback? onDismiss;
  final String dismissLabel;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Container(
      padding: const EdgeInsets.all(SSpacing.lg),
      decoration: BoxDecoration(
        color: m.surface,
        borderRadius: SRadius.borderLg,
        border: Border.all(color: m.verified.withValues(alpha: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.verified_user_outlined, color: m.verified),
          const SizedBox(width: SSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    color: m.onBubbleTheirs,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: SSpacing.xs),
                Text(
                  body,
                  style: const TextStyle(
                    color: Color(0xFFA9B2C8),
                    fontSize: 14,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          if (onDismiss != null)
            IconButton(
              tooltip: dismissLabel,
              onPressed: onDismiss,
              icon: const Icon(Icons.close_rounded, color: Color(0xFFA9B2C8)),
            ),
        ],
      ),
    );
  }
}

/// Motion used by Meet's own transitions.
Duration meetMotion(BuildContext context) =>
    SMotion.of(context, SMotion.normal);
