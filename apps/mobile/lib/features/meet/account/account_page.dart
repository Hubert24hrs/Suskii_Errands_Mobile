import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/external_links.dart';
import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../boost/boost_sheet.dart';
import '../common/meet_common.dart';
import '../common/meet_explore_labels.dart';
import '../common/meet_perks.dart';
import '../me/basics_page.dart';
import '../shell/meet_shell.dart';
import '../vip/meet_vip_page.dart';

/// Account (Meet redesign): settings, notifications and safety at the top;
/// anything the safety team has to tell you;
/// your photo in a ring that fills as the profile does; today's mood;
/// tiles for boost, verification and events; what is
/// left to fill in; and Membership. Every setting is under Settings.
class MeetAccountPage extends ConsumerWidget {
  const MeetAccountPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final access = ref.watch(meetAccessProvider).value;
    final me = ref.watch(meetMyProfileProvider);
    final mood = ref.watch(meetMyDetailsProvider).value?.mood;
    final verifyOn = access?.has(MeetFeature.photoVerification) ?? false;
    final vipOn = ref.watch(meetPlansOnProvider);
    final boostOn = ref.watch(meetPerkInReachProvider(MeetPerks.weeklyBoost));
    return Scaffold(
      backgroundColor: m.background,
      appBar: AppBar(
        title: Text(l10n.meetTabAccount),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('meet.account.notifications'),
            tooltip: l10n.meetNotifications,
            icon: const Icon(Icons.notifications_none_rounded),
            onPressed: () => context.push(AppRoutes.meetMeNotifications),
          ),
          IconButton(
            key: const ValueKey<String>('meet.account.safety'),
            tooltip: l10n.meetSafetyCentre,
            icon: const Icon(Icons.shield_outlined),
            onPressed: () => context.push(AppRoutes.meetSafety),
          ),
          IconButton(
            key: const ValueKey<String>('meet.account.settings'),
            tooltip: l10n.meetSettingsTitle,
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => context.push(AppRoutes.meetMeSettings),
          ),
        ],
      ),
      body: MeetAsync<MeetMyProfile>(
        value: me,
        onRetry: () => ref.invalidate(meetMyProfileProvider),
        data: (p) {
          final profile = p.profile;
          final photos = <MeetOwnPhoto>[
            for (final ph in p.photos)
              if (ph.status == MeetPhotoStatus.approved) ph,
          ]..sort((a, b) => a.position.compareTo(b.position));
          final missing =
              profile?.completeness ?? const <MeetCompletenessStep>[];
          final complete =
              ((MeetCompletenessStep.values.length - missing.length) /
                      MeetCompletenessStep.values.length)
                  .clamp(0.0, 1.0);
          final percent = (complete * 100).round();
          return ListView(
            padding: const EdgeInsets.only(bottom: SSpacing.xxl),
            children: <Widget>[
              for (final notice in ref.watch(meetAccountNoticesProvider))
                _Notice(notice),
              const SizedBox(height: SSpacing.md),
              Center(
                child: Semantics(
                  label: l10n.meetProfileComplete(percent),
                  child: SizedBox.square(
                    dimension: 132,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        CircularProgressIndicator(
                          key: const ValueKey<String>('meet.account.ring'),
                          value: complete,
                          strokeWidth: 6,
                          color: m.love,
                          backgroundColor: m.love.withValues(alpha: 0.15),
                          strokeCap: StrokeCap.round,
                        ),
                        Padding(
                          padding: const EdgeInsets.all(10),
                          child: SNetworkPhoto(
                            path: photos.firstOrNull?.thumbPath,
                            borderRadius: SRadius.borderPill,
                          ),
                        ),
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: SSpacing.sm,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: m.love,
                              borderRadius: SRadius.borderPill,
                            ),
                            child: Text(
                              '$percent%',
                              style: TextStyle(
                                color: m.onLove,
                                fontWeight: FontWeight.w900,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: SSpacing.md),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Flexible(
                    child: Text(
                      profile?.firstName ?? '',
                      key: const ValueKey<String>('meet.account.name'),
                      style: meetDisplayStyle(
                        26,
                        theme.brightness == Brightness.dark
                            ? m.onPhoto
                            : theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  if (profile?.verified ?? false) ...<Widget>[
                    const SizedBox(width: SSpacing.sm),
                    SVerifiedTick(size: 20, semanticLabel: l10n.meetVerified),
                  ],
                ],
              ),
              const SizedBox(height: SSpacing.sm),
              Center(
                child: Wrap(
                  spacing: SSpacing.sm,
                  children: <Widget>[
                    ActionChip(
                      key: const ValueKey<String>('meet.account.mood'),
                      avatar: Text(
                        mood == null ? '✨' : MeetExLabels.moodEmoji(mood),
                      ),
                      label: Text(
                        mood == null
                            ? l10n.meetMoodSet
                            : MeetExLabels.mood(l10n, mood),
                      ),
                      onPressed: () => unawaited(showMeetMoodSheet(context)),
                    ),
                    ActionChip(
                      key: const ValueKey<String>('meet.me.edit'),
                      avatar: const Icon(Icons.edit_outlined, size: 16),
                      label: Text(l10n.meetEditProfile),
                      onPressed: () => context.push(AppRoutes.meetMeEdit),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SSpacing.lg),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SSpacing.gutter,
                ),
                child: GridView.count(
                  crossAxisCount: 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: SSpacing.sm,
                  crossAxisSpacing: SSpacing.sm,
                  childAspectRatio: 2.3,
                  children: <Widget>[
                    if (boostOn)
                      _Tile(
                        keyName: 'boost',
                        icon: Icons.rocket_launch_rounded,
                        label: l10n.meetBoostShort,
                        onTap: () => unawaited(showMeetBoostSheet(context)),
                      ),
                    if (verifyOn)
                      _Tile(
                        keyName: 'verify',
                        icon: Icons.verified_outlined,
                        label: (profile?.verified ?? false)
                            ? l10n.meetVerified
                            : l10n.meetGetVerified,
                        onTap: () => context.push(AppRoutes.meetMeVerify),
                      ),
                    _Tile(
                      keyName: 'events',
                      icon: Icons.celebration_rounded,
                      label: l10n.meetChipEvents,
                      onTap: () => context.push(AppRoutes.meetEvents),
                    ),
                  ],
                ),
              ),
              if (missing.isNotEmpty) ...<Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    SSpacing.gutter,
                    SSpacing.xl,
                    SSpacing.gutter,
                    SSpacing.xs,
                  ),
                  child: Text(
                    l10n.meetAccountChecklist,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                for (final step in missing)
                  ListTile(
                    key: ValueKey<String>('meet.account.todo.${step.name}'),
                    leading: Icon(Icons.radio_button_unchecked, color: m.love),
                    title: Text(_step(l10n, step)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => context.push(
                      step == MeetCompletenessStep.photo
                          ? AppRoutes.meetMePhotos
                          : AppRoutes.meetMeEdit,
                    ),
                  ),
              ],
              ListTile(
                key: const ValueKey<String>('meet.account.basics'),
                leading: const Icon(Icons.badge_outlined),
                title: Text(l10n.meetBasicsTitle),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.push(AppRoutes.meetMeBasics),
              ),
              if (vipOn) const _Membership(),
              const Divider(),
              ListTile(
                key: const ValueKey<String>('meet.me.back'),
                leading: const Icon(Icons.home_outlined),
                title: Text(l10n.meetBackToErrands),
                onTap: () => context.go(meetErrandsHome(ref)),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _step(AppLocalizations l10n, MeetCompletenessStep s) =>
      switch (s) {
        MeetCompletenessStep.photo => l10n.meetTodoPhoto,
        MeetCompletenessStep.area => l10n.meetTodoArea,
        MeetCompletenessStep.bio => l10n.meetTodoBio,
        MeetCompletenessStep.interests => l10n.meetTodoInterests,
        MeetCompletenessStep.prompt => l10n.meetTodoPrompt,
      };
}

/// A decision of the safety team, in words, until it is put away. The push
/// that brings somebody here never says which one it is.
class _Notice extends ConsumerWidget {
  const _Notice(this.notice);

  final AppNotification notice;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    final access = ref.watch(meetAccessProvider).value;
    final guidelines = access?.guidelines?.url;
    final (
      IconData icon,
      String action,
      VoidCallback? onAction,
    ) = switch (notice.body) {
      'notification.meet.verification.rejected' => (
        Icons.verified_outlined,
        l10n.meetVerifyAgain,
        access?.has(MeetFeature.photoVerification) ?? false
            ? () => context.push(AppRoutes.meetMeVerify)
            : null,
      ),
      'notification.meet.review.overturned' => (
        Icons.check_circle_outline_rounded,
        '',
        null,
      ),
      _ => (
        Icons.shield_outlined,
        l10n.meetGuidelines,
        guidelines == null ? null : () => openExternalUrl(guidelines),
      ),
    };
    return Padding(
      key: ValueKey<String>('meet.account.notice.${notice.id}'),
      padding: const EdgeInsets.fromLTRB(
        SSpacing.gutter,
        SSpacing.md,
        SSpacing.gutter,
        0,
      ),
      child: Material(
        color: m.surface,
        borderRadius: SRadius.borderLg,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.all(SSpacing.md),
              child: Icon(icon, color: m.loveText),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: SSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      MeetLabels.notification(l10n, notice.title) ?? '',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: SSpacing.xs),
                    Text(MeetLabels.notification(l10n, notice.body) ?? ''),
                    if (onAction != null)
                      TextButton(
                        key: const ValueKey<String>(
                          'meet.account.notice.action',
                        ),
                        onPressed: onAction,
                        child: Text(action),
                      ),
                  ],
                ),
              ),
            ),
            IconButton(
              key: ValueKey<String>('meet.account.notice.close.${notice.id}'),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              icon: const Icon(Icons.close_rounded),
              onPressed: () => unawaited(
                ref.read(meetNoticesPutAwayProvider.notifier).add(notice.id),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.keyName,
    required this.icon,
    required this.label,
    this.onTap,
  });

  final String keyName;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final muted = dark ? m.onPhotoMuted : theme.colorScheme.onSurfaceVariant;
    return Material(
      key: ValueKey<String>('meet.account.$keyName'),
      color: m.surface,
      borderRadius: SRadius.borderLg,
      child: InkWell(
        borderRadius: SRadius.borderLg,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: SSpacing.md),
          child: Row(
            children: <Widget>[
              Icon(icon, color: onTap == null ? muted : m.loveText),
              const SizedBox(width: SSpacing.sm),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: onTap == null ? muted : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Membership: what the caller holds, from the server, and the three
/// tiers. Shown only with `meet.vip` on.
class _Membership extends ConsumerWidget {
  const _Membership();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final held =
        ref.watch(meetEntitlementsProvider).value ?? MeetEntitlements.none;
    final top = held.topTier;
    // Only VIP carries the badge; Gold includes Premium but not VIP.
    final vip = held.holds(MeetTier.vip);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SSpacing.gutter,
            SSpacing.xl,
            SSpacing.gutter,
            SSpacing.xs,
          ),
          child: Text(
            l10n.meetMembership,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        ListTile(
          key: const ValueKey<String>('meet.me.vip'),
          leading: const Icon(Icons.workspace_premium_outlined),
          title: Text(
            top == null
                ? l10n.meetMembershipFree
                : MeetExLabels.tier(l10n, top),
          ),
          subtitle: Text(switch (top) {
            null => l10n.meetMembershipFreeBody,
            MeetTier.vip => l10n.meetVipEntryActive,
            final MeetTier tier => l10n.meetPaywallActive(
              MeetExLabels.tier(l10n, tier),
            ),
          }),
          trailing: vip
              ? const MeetVipBadge(key: ValueKey<String>('meet.me.vipBadge'))
              : const Icon(Icons.chevron_right_rounded),
          onTap: () =>
              unawaited(openMeetPaywall(context, tier: top ?? MeetTier.gold)),
        ),
        for (final tier in MeetTier.values)
          if (!held.holds(tier))
            ListTile(
              key: ValueKey<String>('meet.account.tier.${tier.wire}'),
              dense: true,
              leading: const SizedBox(width: 24),
              title: Text(l10n.meetUpsellGet(MeetExLabels.tier(l10n, tier))),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => unawaited(openMeetPaywall(context, tier: tier)),
            ),
      ],
    );
  }
}
