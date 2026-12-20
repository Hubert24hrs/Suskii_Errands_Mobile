import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../tokens/meet_colors.dart';
import '../../tokens/motion.dart';
import '../../tokens/radius.dart';
import '../../tokens/spacing.dart';
import '../../tokens/typography.dart';
import 'meet_photo.dart';

TextStyle _sora(
  double size,
  Color color, {
  FontWeight weight = FontWeight.w800,
}) => TextStyle(
  fontFamily: STypography.displayFamily,
  package: STypography.package,
  fontSize: size,
  fontWeight: weight,
  fontVariations: <FontVariation>[
    FontVariation.weight(weight.value.toDouble()),
  ],
  letterSpacing: -0.5,
  height: 1.1,
  color: color,
);

/// The blue tick of a person a reviewer has photo-verified.
class SVerifiedTick extends StatelessWidget {
  const SVerifiedTick({super.key, this.size = 22, required this.semanticLabel});

  final double size;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticLabel,
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: context.meetColors.verified,
        shape: BoxShape.circle,
      ),
      child: Icon(Icons.check_rounded, size: size * 0.72, color: Colors.white),
    ),
  );
}

/// A translucent chip drawn on a photo: a distance band, an intent, an
/// interest.
class SPhotoChip extends StatelessWidget {
  const SPhotoChip({super.key, required this.label, this.icon});

  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: m.chipOnPhoto,
        borderRadius: SRadius.borderPill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 14, color: m.onPhoto),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: m.onPhoto,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A distance band, never a distance: "Under 5 km", "Lekki, Lagos".
class SDistanceBandChip extends StatelessWidget {
  const SDistanceBandChip({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) =>
      SPhotoChip(label: label, icon: Icons.place_outlined);
}

/// A full-bleed photo card (design §6.4, the approved Discover mockup):
/// segmented photo bars, tap the left or right third to move between
/// photos, a bottom scrim, a tag chip, name + age + tick, chips, the shared
/// interest line and today's answer. Labels come localised from the caller.
class SPhotoCard extends StatefulWidget {
  const SPhotoCard({
    super.key,
    required this.photoPaths,
    required this.title,
    this.verified = false,
    this.verifiedLabel = '',
    this.tagLabel,
    this.chips = const <Widget>[],
    this.sharedLine,
    this.answerLine,
    this.onOpen,
    this.onMore,
    this.moreLabel,
    this.semanticLabel,
    this.nextPhotoLabel,
    this.previousPhotoLabel,
    this.bottomInset = 0,
  });

  /// Object paths of the approved photos, in order.
  final List<String> photoPaths;

  /// "Ada, 27".
  final String title;
  final bool verified;
  final String verifiedLabel;

  /// "New here", "Popular", "Verified".
  final String? tagLabel;
  final List<Widget> chips;

  /// "You both love Afrobeats".
  final String? sharedLine;
  final String? answerLine;

  /// Opens the full profile (tapping the name).
  final VoidCallback? onOpen;

  /// The overflow: report and block, reachable in two taps (§8.4).
  final VoidCallback? onMore;
  final String? moreLabel;
  final String? semanticLabel;

  /// "Next photo" / "Previous photo": semantics actions for the tap zones,
  /// so a screen reader reaches every photo. With more than one photo the
  /// card is also adjustable (increase / decrease) whether or not these are
  /// given.
  final String? nextPhotoLabel;
  final String? previousPhotoLabel;

  /// Room left at the bottom for an action rail or nav.
  final double bottomInset;

  @override
  State<SPhotoCard> createState() => _SPhotoCardState();
}

class _SPhotoCardState extends State<SPhotoCard> {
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
    final path = paths.isEmpty
        ? null
        : paths[_index.clamp(0, paths.length - 1)];
    final n = paths.length;
    final i = _index.clamp(0, n < 1 ? 0 : n - 1);
    final canNext = n > 1 && i < n - 1;
    final canPrevious = n > 1 && i > 0;
    return Semantics(
      container: true,
      label: widget.semanticLabel ?? widget.title,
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
      },
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(30)),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            SNetworkPhoto(path: path),
            Row(
              children: <Widget>[
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => _step(-1),
                  ),
                ),
                const Expanded(child: SizedBox.expand()),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => _step(1),
                  ),
                ),
              ],
            ),
            if (paths.length > 1)
              Positioned(
                top: SSpacing.sm,
                left: 14,
                right: 14,
                child: ExcludeSemantics(
                  child: Row(
                    children: <Widget>[
                      for (var i = 0; i < paths.length; i++) ...<Widget>[
                        if (i > 0) const SizedBox(width: 4),
                        Expanded(
                          child: AnimatedContainer(
                            duration: SMotion.of(context, SMotion.fast),
                            height: 3,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(2),
                              color: i == _index
                                  ? m.onPhoto
                                  : m.onPhoto.withValues(alpha: 0.35),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 320 + widget.bottomInset,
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
            if (widget.tagLabel != null)
              Positioned(
                top: 64,
                left: SSpacing.gutter,
                child: SPhotoChip(label: widget.tagLabel!),
              ),
            Positioned(
              left: SSpacing.gutter,
              right: 88,
              bottom: 26 + widget.bottomInset,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  GestureDetector(
                    onTap: widget.onOpen,
                    child: Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: _sora(32, m.onPhoto),
                          ),
                        ),
                        if (widget.verified) ...<Widget>[
                          const SizedBox(width: SSpacing.sm),
                          SVerifiedTick(semanticLabel: widget.verifiedLabel),
                        ],
                      ],
                    ),
                  ),
                  if (widget.chips.isNotEmpty) ...<Widget>[
                    const SizedBox(height: SSpacing.sm),
                    Wrap(spacing: 6, runSpacing: 6, children: widget.chips),
                  ],
                  if (widget.sharedLine != null) ...<Widget>[
                    const SizedBox(height: SSpacing.sm),
                    Text(
                      widget.sharedLine!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: m.onPhotoMuted,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (widget.answerLine != null) ...<Widget>[
                    const SizedBox(height: SSpacing.xs),
                    Text(
                      widget.answerLine!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: m.onPhotoMuted, fontSize: 13.5),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.onMore != null)
              Positioned(
                top: 60,
                right: SSpacing.md,
                child: _RoundIcon(
                  icon: Icons.more_horiz_rounded,
                  tooltip: widget.moreLabel ?? '',
                  onPressed: widget.onMore,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: const Color(0x80050B18),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(
          width: SSpacing.minTouchTarget - 4,
          height: SSpacing.minTouchTarget - 4,
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    ),
  );
}

/// The right-hand action rail: super interest, chat (M2; hidden when
/// [onChat] is null), the big white like disc, and pass. Every button has a
/// tooltip and a semantics label, so nobody has to swipe.
class SActionRail extends StatelessWidget {
  const SActionRail({
    super.key,
    required this.onLike,
    required this.onPass,
    required this.likeLabel,
    required this.passLabel,
    this.onSuperInterest,
    this.superInterestLabel = '',
    this.onChat,
    this.chatLabel = '',
  });

  final VoidCallback? onLike;
  final VoidCallback? onPass;
  final String likeLabel;
  final String passLabel;
  final VoidCallback? onSuperInterest;
  final String superInterestLabel;
  final VoidCallback? onChat;
  final String chatLabel;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    Widget disc({
      required double size,
      required IconData icon,
      required String label,
      required VoidCallback? onTap,
      required Color fill,
      required Color iconColor,
      Key? key,
    }) => Tooltip(
      key: key,
      message: label,
      child: Semantics(
        button: true,
        label: label,
        // The child's tap is excluded with its semantics, so the node carries it:
        // without this a screen reader finds nothing to press (audit 2026-12-19).
        onTap: onTap,
        excludeSemantics: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: size > 60
                ? <BoxShadow>[
                    BoxShadow(
                      color: m.love.withValues(alpha: 0.45),
                      blurRadius: 24,
                    ),
                  ]
                : null,
          ),
          child: Material(
            color: fill,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox(
                width: size,
                height: size,
                child: Icon(icon, color: iconColor, size: size * 0.46),
              ),
            ),
          ),
        ),
      ),
    );
    const translucent = Color(0x66050B18);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (onSuperInterest != null) ...<Widget>[
          disc(
            key: const ValueKey<String>('meet.rail.super'),
            size: 48,
            icon: Icons.add_rounded,
            label: superInterestLabel,
            onTap: onSuperInterest,
            fill: translucent,
            iconColor: Colors.white,
          ),
          const SizedBox(height: SSpacing.md),
        ],
        if (onChat != null) ...<Widget>[
          disc(
            size: 48,
            icon: Icons.chat_bubble_outline_rounded,
            label: chatLabel,
            onTap: onChat,
            fill: translucent,
            iconColor: Colors.white,
          ),
          const SizedBox(height: SSpacing.md),
        ],
        disc(
          key: const ValueKey<String>('meet.rail.like'),
          size: 72,
          icon: Icons.favorite_rounded,
          label: likeLabel,
          onTap: onLike,
          fill: Colors.white,
          iconColor: m.love,
        ),
        const SizedBox(height: SSpacing.md),
        disc(
          key: const ValueKey<String>('meet.rail.pass'),
          size: 56,
          icon: Icons.close_rounded,
          label: passLabel,
          onTap: onPass,
          fill: translucent,
          iconColor: Colors.white,
        ),
      ],
    );
  }
}

/// Horizontal intent chips (the Filters sheet): selected is a white fill
/// with navy text.
class SIntentChips extends StatelessWidget {
  const SIntentChips({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  final List<String> labels;
  final Set<int> selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          for (var i = 0; i < labels.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: SSpacing.sm),
            Semantics(
              button: true,
              selected: selected.contains(i),
              child: Material(
                color: selected.contains(i) ? Colors.white : m.chipOnPhoto,
                borderRadius: SRadius.borderPill,
                child: InkWell(
                  borderRadius: SRadius.borderPill,
                  onTap: () => onSelected(i),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 40),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: SSpacing.lg,
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: Text(
                          labels[i],
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13.5,
                            color: selected.contains(i)
                                ? const Color(0xFF0B1636)
                                : Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The centre pill: "Today · 12 left", or the countdown once the set ends.
class STodayPill extends StatelessWidget {
  const STodayPill({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    height: 36,
    padding: const EdgeInsets.symmetric(horizontal: SSpacing.md),
    decoration: const BoxDecoration(
      color: Color(0x80050B18),
      borderRadius: SRadius.borderPill,
    ),
    alignment: Alignment.center,
    child: Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w800,
        fontSize: 13,
      ),
    ),
  );
}

/// The minimal top bar floating over Discover: a leading slot (the Errands
/// home icon in M1), the centre pill, and Filters.
class STopBar extends StatelessWidget {
  const STopBar({
    super.key,
    this.leading,
    this.centre,
    required this.onFilters,
    required this.filtersLabel,
  });

  final Widget? leading;
  final Widget? centre;
  final VoidCallback? onFilters;
  final String filtersLabel;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: SSpacing.lg),
    child: Row(
      children: <Widget>[
        SizedBox(width: SSpacing.minTouchTarget, child: leading),
        Expanded(child: Center(child: centre)),
        SizedBox(
          width: SSpacing.minTouchTarget,
          child: _RoundIcon(
            key: const ValueKey<String>('meet.topbar.filters'),
            icon: Icons.tune_rounded,
            tooltip: filtersLabel,
            onPressed: onFilters,
          ),
        ),
      ],
    ),
  );
}

/// A round translucent icon button for use over photos (the top bar's
/// leading slot, overflow menus).
class SPhotoIconButton extends StatelessWidget {
  const SPhotoIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) =>
      _RoundIcon(icon: icon, tooltip: tooltip, onPressed: onPressed);
}

/// The Sora display style Meet uses for names and big words.
TextStyle meetDisplayStyle(double size, Color color) => _sora(size, color);
