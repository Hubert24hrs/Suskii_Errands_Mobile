import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/error_l10n.dart';
import '../../../app/idempotency_keys.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import 'meet_common.dart';
import 'meet_explore_labels.dart';

/// Opens the three-tab paywall on [tier].
Future<void> openMeetPaywall(
  BuildContext context, {
  MeetTier tier = MeetTier.gold,
}) => GoRouter.of(context).push(AppRoutes.meetPaywallPath(tier));

/// The tier a refusal asks for: ERR_MEET_PERK_REQUIRED names the perk in
/// its details. Null for any other error.
MeetTier? meetTierForError(Object error) {
  if (error is! AppError || error.code != ErrorCodes.meetPerkRequired) {
    return null;
  }
  final perk = error.details?.toString().trim();
  return MeetPerks.tierFor(perk) ?? MeetTier.gold;
}

/// Gold, for a like or a wink refused for today's allowance, unless Gold is
/// already held (it has no like limit and the most winks). Null otherwise.
MeetTier? meetGoldForLimit(WidgetRef ref, Object error) {
  if (error is! AppError || error.code != ErrorCodes.meetDailyLimit) {
    return null;
  }
  // With no plans on sale (`meet.vip` off) the router sends the paywall back
  // to Discover, so the refusal would vanish unsaid: say it instead.
  final plans =
      ref.read(meetAccessProvider).value?.has(MeetFeature.vip) ?? false;
  if (!plans) return null;
  final gold = ref.read(meetEntitlementsProvider).value?.holds(MeetTier.gold);
  return gold ?? false ? null : MeetTier.gold;
}

/// Runs one Meet action. With an [intent], its key is held until the action
/// succeeds, so a retry is the same operation to the server; without one the
/// action takes no key (a setting). A perk refusal opens the paywall on the
/// tier that carries it, and so does a like or wink over today's allowance
/// when [goldForDailyLimit]; any other failure is shown, localised. Returns
/// null on failure.
Future<T?> runMeetAction<T>(
  BuildContext context,
  WidgetRef ref,
  String? intent,
  Future<T> Function(String key) action, {
  bool goldForDailyLimit = false,
}) async {
  final keys = ref.read(idempotencyKeysProvider);
  final l10n = AppLocalizations.of(context);
  try {
    final result = await action(intent == null ? '' : keys.forIntent(intent));
    if (intent != null) keys.done(intent);
    return result;
  } on Object catch (error) {
    if (meetAccessChanged(error)) ref.invalidate(meetAccessProvider);
    if (!context.mounted) return null;
    final tier =
        meetTierForError(error) ??
        (goldForDailyLimit ? meetGoldForLimit(ref, error) : null);
    if (tier != null) {
      // The server just said the tier is not held: what the app last read
      // (a plan that has since lapsed) must not tell the paywall otherwise.
      ref.invalidate(meetEntitlementsProvider);
      unawaited(openMeetPaywall(context, tier: tier));
    } else {
      showMeetMessage(context, localizedError(l10n, error));
    }
    return null;
  }
}

/// The small "VIP" mark on other people's cards (the server says whether
/// they show it).
class MeetVipMark extends StatelessWidget {
  const MeetVipMark({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : SSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: m.loveGradient),
        borderRadius: SRadius.borderPill,
      ),
      child: Text(
        AppLocalizations.of(context).meetVipBadge,
        style: TextStyle(
          color: m.onLove,
          fontWeight: FontWeight.w900,
          fontSize: compact ? 10 : 11.5,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

/// A pill over a photo: "Online", "Trending", "New", an intent.
class MeetPhotoPill extends StatelessWidget {
  const MeetPhotoPill({
    required this.label,
    super.key,
    this.dot,
    this.icon,
    this.iconColor,
  });

  final String label;

  /// A coloured dot before the label ("Online").
  final Color? dot;
  final IconData? icon;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SSpacing.sm + 2,
        vertical: SSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: m.chipOnPhoto,
        borderRadius: SRadius.borderPill,
        border: Border.all(color: m.onPhoto.withValues(alpha: 0.16)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (dot != null) ...<Widget>[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
          ] else if (icon != null) ...<Widget>[
            Icon(icon, size: 13, color: iconColor ?? m.onPhoto),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: m.onPhoto,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The green of "Online" (presence, owner decision ADR-0038).
const Color meetOnlineGreen = Color(0xFF2EC27E);

/// The pills an Explore card shows over its photo, in order: presence,
/// then the server's tags.
List<Widget> meetCardPills(AppLocalizations l10n, ExploreCard c) => <Widget>[
  if (c.online)
    MeetPhotoPill(label: l10n.meetPillOnline, dot: meetOnlineGreen)
  else if (c.active == ActivityBand.today)
    MeetPhotoPill(label: l10n.meetActiveToday),
  for (final t in c.tags)
    MeetPhotoPill(
      label: MeetExLabels.tag(l10n, t),
      icon: t == 'trending' ? Icons.bolt_rounded : Icons.fiber_new_rounded,
      iconColor: t == 'trending' ? const Color(0xFFFFC23D) : null,
    ),
];

/// A rocket in a soft glowing circle, for the "get more" empty states.
class MeetRocketGlow extends StatelessWidget {
  const MeetRocketGlow({super.key, this.size = 112});

  final double size;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: <Color>[
            m.love.withValues(alpha: 0.45),
            m.love.withValues(alpha: 0.08),
          ],
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(color: m.love.withValues(alpha: 0.35), blurRadius: 40),
        ],
      ),
      child: Icon(
        Icons.rocket_launch_rounded,
        size: size * 0.42,
        color: Colors.white,
      ),
    );
  }
}

/// "Do you want to get **more messages**?" with a body and a "Get
/// discovered" button: the empty Chats and Likes.
class MeetGetDiscovered extends StatelessWidget {
  const MeetGetDiscovered({
    required this.lead,
    required this.emphasis,
    required this.body,
    required this.onPressed,
    super.key,
  });

  final String lead;
  final String emphasis;
  final String body;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(SSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const MeetRocketGlow(),
          const SizedBox(height: SSpacing.xl),
          Text.rich(
            TextSpan(
              text: lead,
              children: <InlineSpan>[
                TextSpan(
                  text: emphasis,
                  style: TextStyle(color: context.meetColors.loveText),
                ),
                const TextSpan(text: '?'),
              ],
            ),
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: SSpacing.md),
          Text(
            body,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SSpacing.xl),
          SButton(
            key: const ValueKey<String>('meet.getDiscovered'),
            label: l10n.meetGetDiscovered,
            icon: Icons.rocket_launch_rounded,
            expand: false,
            onPressed: onPressed,
          ),
        ],
      ),
    );
  }
}
