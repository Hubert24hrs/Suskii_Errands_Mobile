import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:suskii_design/suskii_design.dart';

/// One person in the Discover deck: a full-bleed rounded photo with page
/// dots (tap the left or right side to change photo, the middle to open the
/// profile), name, age and the verified tick, the area and a distance band
/// (never a distance), a status pill and a one-line bio. The action buttons
/// float over the deck, not the card, so they stay put while it moves.
class MeetSwipeCard extends StatefulWidget {
  const MeetSwipeCard({
    super.key,
    required this.photoPaths,
    required this.name,
    required this.age,
    required this.verified,
    required this.verifiedLabel,
    this.placeLine,
    this.status,
    this.bio,
    this.tagLabel,
    this.semanticLabel,
    this.nextPhotoLabel,
    this.previousPhotoLabel,
    this.openLabel,
    this.moreLabel,
    this.onOpen,
    this.onMore,
    this.railWidth = 0,
    this.pills = const <Widget>[],
    this.badge,
    this.moodLine,
  });

  final List<String> photoPaths;
  final String name;
  final int? age;
  final bool verified;
  final String verifiedLabel;

  /// "Lekki, Lagos · Under 5 km".
  final String? placeLine;

  /// "Ready to chat".
  final String? status;
  final String? bio;

  /// "New here", "Popular".
  final String? tagLabel;
  final String? semanticLabel;
  final String? nextPhotoLabel;
  final String? previousPhotoLabel;
  final String? openLabel;
  final String? moreLabel;
  final VoidCallback? onOpen;

  /// Report and block, within two taps (design §8.4).
  final VoidCallback? onMore;

  /// Room on the right for the action buttons over the card.
  final double railWidth;

  /// Pills over the photo, top left ("Online", "Trending"); they replace
  /// [tagLabel] when given.
  final List<Widget> pills;

  /// A mark after the name (the VIP badge).
  final Widget? badge;

  /// "Feeling chill" and the like, under the place line.
  final String? moodLine;

  @override
  State<MeetSwipeCard> createState() => _MeetSwipeCardState();
}

class _MeetSwipeCardState extends State<MeetSwipeCard> {
  int _index = 0;

  void _step(int delta) {
    final n = widget.photoPaths.length;
    if (n < 2) return;
    setState(() => _index = (_index + delta).clamp(0, n - 1));
  }

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final paths = widget.photoPaths;
    final n = paths.length;
    final i = _index.clamp(0, n < 1 ? 0 : n - 1);
    final canNext = n > 1 && i < n - 1;
    final canPrevious = n > 1 && i > 0;
    const radius = BorderRadius.all(Radius.circular(28));
    return Semantics(
      container: true,
      label: widget.semanticLabel ?? widget.name,
      value: n > 1 ? '${i + 1} / $n' : null,
      increasedValue: canNext ? '${i + 2} / $n' : null,
      decreasedValue: canPrevious ? '$i / $n' : null,
      onIncrease: canNext ? () => _step(1) : null,
      onDecrease: canPrevious ? () => _step(-1) : null,
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        if (canNext && widget.nextPhotoLabel != null)
          CustomSemanticsAction(label: widget.nextPhotoLabel!): () => _step(1),
        if (canPrevious && widget.previousPhotoLabel != null)
          CustomSemanticsAction(label: widget.previousPhotoLabel!): () =>
              _step(-1),
        if (widget.onOpen != null && widget.openLabel != null)
          CustomSemanticsAction(label: widget.openLabel!): widget.onOpen!,
      },
      child: DecoratedBox(
        decoration: const BoxDecoration(
          borderRadius: radius,
          boxShadow: <BoxShadow>[
            BoxShadow(color: Color(0x66000000), blurRadius: 24),
          ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              SNetworkPhoto(path: n == 0 ? null : paths[i]),
              Row(
                children: <Widget>[
                  Expanded(
                    child: GestureDetector(
                      key: const ValueKey<String>('meet.card.previous'),
                      behavior: HitTestBehavior.translucent,
                      onTap: () => _step(-1),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: widget.onOpen,
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      key: const ValueKey<String>('meet.card.next'),
                      behavior: HitTestBehavior.translucent,
                      onTap: () => _step(1),
                    ),
                  ),
                ],
              ),
              if (n > 1)
                Positioned(
                  top: SSpacing.md,
                  left: 0,
                  right: 0,
                  child: ExcludeSemantics(
                    child: _Dots(count: n, index: i),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 300,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: m.photoScrim,
                        stops: const <double>[0, 0.45, 1],
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.pills.isNotEmpty)
                Positioned(
                  top: SSpacing.xl + SSpacing.xs,
                  left: SSpacing.lg,
                  right: SSpacing.xxxl,
                  child: Wrap(
                    spacing: SSpacing.xs,
                    runSpacing: SSpacing.xs,
                    children: widget.pills,
                  ),
                )
              else if (widget.tagLabel != null)
                Positioned(
                  top: SSpacing.xl + SSpacing.xs,
                  left: SSpacing.lg,
                  child: SPhotoChip(label: widget.tagLabel!),
                ),
              if (widget.onMore != null)
                Positioned(
                  top: SSpacing.xl,
                  right: SSpacing.sm,
                  child: SPhotoIconButton(
                    key: const ValueKey<String>('meet.card.more'),
                    icon: Icons.more_horiz_rounded,
                    tooltip: widget.moreLabel ?? '',
                    onPressed: widget.onMore,
                  ),
                ),
              Positioned(
                left: SSpacing.lg,
                right: widget.railWidth + SSpacing.md,
                bottom: SSpacing.lg,
                child: _Details(widget: widget),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.widget});

  final MeetSwipeCard widget;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final muted = TextStyle(
      color: m.onPhotoMuted,
      fontSize: 14,
      fontWeight: FontWeight.w600,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        GestureDetector(
          onTap: widget.onOpen,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Flexible(
                child: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: meetDisplayStyle(30, m.onPhoto),
                ),
              ),
              if (widget.age != null) ...<Widget>[
                const SizedBox(width: SSpacing.sm),
                Text(
                  '${widget.age}',
                  style: meetDisplayStyle(26, m.onPhoto).copyWith(
                    fontWeight: FontWeight.w400,
                    fontVariations: const <FontVariation>[
                      FontVariation.weight(400),
                    ],
                  ),
                ),
              ],
              if (widget.verified) ...<Widget>[
                const SizedBox(width: SSpacing.sm),
                SVerifiedTick(size: 20, semanticLabel: widget.verifiedLabel),
              ],
              if (widget.badge != null) ...<Widget>[
                const SizedBox(width: SSpacing.sm),
                widget.badge!,
              ],
            ],
          ),
        ),
        if (widget.placeLine != null) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          Row(
            children: <Widget>[
              Icon(Icons.near_me_rounded, size: 14, color: m.onPhotoMuted),
              const SizedBox(width: SSpacing.xs),
              Flexible(
                child: Text(
                  widget.placeLine!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              ),
            ],
          ),
        ],
        if (widget.moodLine != null) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          Text(
            widget.moodLine!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: muted,
          ),
        ],
        if (widget.status != null) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          _StatusPill(label: widget.status!),
        ],
        if (widget.bio != null) ...<Widget>[
          const SizedBox(height: SSpacing.sm),
          Text(
            widget.bio!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: muted.copyWith(fontWeight: FontWeight.w500, height: 1.35),
          ),
        ],
      ],
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SSpacing.md,
        vertical: SSpacing.xs + 2,
      ),
      decoration: BoxDecoration(
        color: m.chipOnPhoto,
        borderRadius: SRadius.borderPill,
        border: Border.all(color: m.onPhoto.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.forum_rounded, size: 14, color: m.verified),
          const SizedBox(width: SSpacing.xs + 2),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: m.onPhoto,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Which photo is showing: a short bar for the current one, dots for the
/// rest.
class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.index});

  final int count;
  final int index;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: SMotion.of(context, SMotion.fast),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i == index ? 26 : 7,
            height: 5,
            decoration: BoxDecoration(
              borderRadius: SRadius.borderPill,
              color: i == index ? m.onPhoto : m.onPhoto.withValues(alpha: 0.45),
            ),
          ),
      ],
    );
  }
}

/// The round buttons on the right of the deck, top to bottom: super
/// interest (also a swipe up), chat (a wink from the profile, or the chat
/// after a match), like, pass. Every one has a tooltip, a semantics label
/// and a semantics tap, so nobody has to swipe and a screen reader can
/// press each one.
class MeetSwipeRail extends StatelessWidget {
  const MeetSwipeRail({
    super.key,
    required this.onSuperInterest,
    required this.onChat,
    required this.onLike,
    required this.onPass,
    required this.superInterestLabel,
    required this.chatLabel,
    required this.likeLabel,
    required this.passLabel,
    this.onRewind,
    this.rewindLabel,
  });

  static const double width = 72;

  final VoidCallback? onSuperInterest;
  final VoidCallback? onChat;
  final VoidCallback? onLike;
  final VoidCallback? onPass;
  final String superInterestLabel;
  final String chatLabel;
  final String likeLabel;
  final String passLabel;

  /// Rewind (Gold): brings back the last pass. Shown only when given.
  final VoidCallback? onRewind;
  final String? rewindLabel;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    Widget disc({
      required String key,
      required double size,
      required IconData icon,
      required String label,
      required VoidCallback? onTap,
      required bool solid,
      required Color iconColor,
    }) => Tooltip(
      message: label,
      child: Semantics(
        button: true,
        enabled: onTap != null,
        label: label,
        // The InkWell's own tap is excluded with the rest of the subtree,
        // so the handler is given to the node a screen reader activates.
        onTap: onTap,
        excludeSemantics: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: solid
                ? null
                : Border.all(
                    color: m.onPhoto.withValues(alpha: 0.7),
                    width: 1.5,
                  ),
            boxShadow: solid
                ? <BoxShadow>[
                    BoxShadow(
                      color: m.love.withValues(alpha: 0.35),
                      blurRadius: 22,
                    ),
                  ]
                : null,
          ),
          child: Material(
            key: ValueKey<String>(key),
            color: solid ? Colors.white : const Color(0x8C050B18),
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox.square(
                dimension: size,
                child: Icon(icon, color: iconColor, size: size * 0.46),
              ),
            ),
          ),
        ),
      ),
    );
    return SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (onRewind != null) ...<Widget>[
            disc(
              key: 'meet.rewind',
              size: 40,
              icon: Icons.replay_rounded,
              label: rewindLabel ?? '',
              onTap: onRewind,
              solid: false,
              iconColor: m.cowrieGold,
            ),
            const SizedBox(height: SSpacing.md),
          ],
          disc(
            key: 'meet.superInterest',
            size: 46,
            icon: Icons.star_rounded,
            label: superInterestLabel,
            onTap: onSuperInterest,
            solid: false,
            iconColor: m.verified,
          ),
          const SizedBox(height: SSpacing.md),
          disc(
            key: 'meet.chat',
            size: 58,
            icon: Icons.chat_bubble_rounded,
            label: chatLabel,
            onTap: onChat,
            solid: false,
            iconColor: Colors.white,
          ),
          const SizedBox(height: SSpacing.md),
          disc(
            key: 'meet.like',
            size: 70,
            icon: Icons.favorite_rounded,
            label: likeLabel,
            onTap: onLike,
            solid: true,
            iconColor: m.love,
          ),
          const SizedBox(height: SSpacing.md),
          disc(
            key: 'meet.pass',
            size: 58,
            icon: Icons.close_rounded,
            label: passLabel,
            onTap: onPass,
            solid: false,
            iconColor: Colors.white,
          ),
        ],
      ),
    );
  }
}
