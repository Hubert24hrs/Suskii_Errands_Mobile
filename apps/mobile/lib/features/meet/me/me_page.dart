import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/external_links.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../shell/meet_shell.dart';

/// Me (design §6.3 item 12): your card as others see it, how complete it
/// is, verification, and every setting, ending with the way back to Suskii
/// Errands. With `meet.vip` on, the way to Suskii Meet VIP, marked "VIP"
/// for a subscriber.
class MeetMePage extends ConsumerWidget {
  const MeetMePage({super.key});

  /// Deletes the Meet profile, after a question. True once it is gone. The
  /// safety centre asks the same of those this page is closed to.
  static Future<bool> delete(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        scrollable: true,
        title: Text(l10n.meetDeleteProfile),
        content: const _DeleteBody(),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(d).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            key: const ValueKey<String>('meet.delete.confirm'),
            onPressed: () => Navigator.of(d).pop(true),
            child: Text(l10n.meetDeleteProfileConfirm),
          ),
        ],
      ),
    );
    if (yes != true || !context.mounted) return false;
    final done = await runMeetIntent<bool>(
      context,
      ref,
      MeetIntents.deleteProfile,
      (key) async {
        await ref
            .read(meetProfileRepositoryProvider)
            .deleteMeetProfile(idempotencyKey: key);
        return true;
      },
    );
    if (done != true) return false;
    ref
      ..invalidate(meetMyProfileProvider)
      ..invalidate(meetAccessProvider);
    return true;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final access = ref.watch(meetAccessProvider).value;
    // Read before the delete dialog needs it, so its text does not grow.
    ref.watch(meetEntitlementsProvider);
    final me = ref.watch(meetMyProfileProvider);
    final verifyOn = access?.has(MeetFeature.photoVerification) ?? false;
    final guidelines = access?.guidelines?.url;
    return Scaffold(
      backgroundColor: context.meetPageColor,
      appBar: AppBar(title: Text(l10n.meetSettingsTitle)),
      body: MeetAsync<MeetMyProfile>(
        value: me,
        onRetry: () => ref.invalidate(meetMyProfileProvider),
        data: (p) {
          final profile = p.profile;
          final photos = <MeetOwnPhoto>[
            for (final ph in p.photos)
              if (ph.status == MeetPhotoStatus.approved) ph,
          ]..sort((a, b) => a.position.compareTo(b.position));
          final missing = profile?.completeness.length ?? 0;
          final complete =
              ((MeetCompletenessStep.values.length - missing) /
                      MeetCompletenessStep.values.length)
                  .clamp(0.0, 1.0);
          return ListView(
            padding: const EdgeInsets.only(bottom: SSpacing.xxl),
            children: <Widget>[
              if (profile != null)
                Padding(
                  padding: const EdgeInsets.all(SSpacing.gutter),
                  child: SizedBox(
                    height: 360,
                    child: SPhotoCard(
                      key: const ValueKey<String>('meet.me.card'),
                      photoPaths: <String>[
                        for (final ph in photos) ?ph.mediaPath ?? ph.thumbPath,
                      ],
                      title: profile.firstName ?? '',
                      verified: profile.verified,
                      verifiedLabel: l10n.meetVerified,
                      nextPhotoLabel: l10n.meetNextPhoto,
                      previousPhotoLabel: l10n.meetPreviousPhoto,
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SSpacing.gutter,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.meetProfileComplete((complete * 100).round()),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: SSpacing.xs),
                    LinearProgressIndicator(value: complete),
                  ],
                ),
              ),
              if (verifyOn && profile != null && !profile.verified)
                ListTile(
                  key: const ValueKey<String>('meet.me.verify'),
                  leading: Icon(
                    Icons.verified_outlined,
                    color: context.meetColors.verified,
                  ),
                  title: Text(l10n.meetGetVerified),
                  subtitle: Text(l10n.meetGetVerifiedBody),
                  onTap: () => context.push(AppRoutes.meetMeVerify),
                ),
              const Divider(),
              _Row(
                keyName: 'edit',
                icon: Icons.edit_outlined,
                label: l10n.meetEditProfile,
                onTap: () => context.push(AppRoutes.meetMeEdit),
              ),
              _Row(
                keyName: 'basics',
                icon: Icons.badge_outlined,
                label: l10n.meetBasicsTitle,
                onTap: () => context.push(AppRoutes.meetMeBasics),
              ),
              _Row(
                keyName: 'photos',
                icon: Icons.photo_library_outlined,
                label: l10n.meetPhotos,
                onTap: () => context.push(AppRoutes.meetMePhotos),
              ),
              _Row(
                keyName: 'privacy',
                icon: Icons.lock_outline_rounded,
                label: l10n.meetPrivacy,
                onTap: () => context.push(AppRoutes.meetMePrivacy),
              ),
              _Row(
                keyName: 'notifications',
                icon: Icons.notifications_none_rounded,
                label: l10n.meetNotifications,
                onTap: () => context.push(AppRoutes.meetMeNotifications),
              ),
              SwitchListTile(
                key: const ValueKey<String>('meet.me.dataSaver'),
                secondary: const Icon(Icons.data_saver_on_outlined),
                title: Text(l10n.meetDataSaver),
                subtitle: Text(l10n.meetDataSaverBody),
                value: ref.watch(meetDataSaverProvider),
                onChanged: (v) =>
                    ref.read(meetDataSaverProvider.notifier).set(v),
              ),
              _Row(
                keyName: 'safety',
                icon: Icons.shield_outlined,
                label: l10n.meetSafetyCentre,
                onTap: () => context.push(AppRoutes.meetSafety),
              ),
              _Row(
                keyName: 'blocked',
                icon: Icons.block_rounded,
                label: l10n.meetBlockedList,
                onTap: () => context.push(AppRoutes.meetMeBlocked),
              ),
              if (guidelines != null)
                _Row(
                  keyName: 'guidelines',
                  icon: Icons.menu_book_outlined,
                  label: l10n.meetGuidelines,
                  onTap: () => openExternalUrl(guidelines),
                ),
              if (profile != null)
                _Row(
                  keyName: 'delete',
                  icon: Icons.delete_outline_rounded,
                  label: l10n.meetDeleteProfile,
                  onTap: () => delete(context, ref),
                ),
              const Divider(),
              _Row(
                keyName: 'back',
                icon: Icons.home_outlined,
                label: l10n.meetBackToErrands,
                onTap: () => context.go(meetErrandsHome(ref)),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// What deleting the Meet profile does, and for somebody whose plan renews
/// what it does not do: the store goes on charging (finding M5).
class _DeleteBody extends ConsumerWidget {
  const _DeleteBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final plan = ref.watch(meetEntitlementsProvider).value?.renewing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(l10n.meetDeleteProfileBody),
        if (plan != null) ...<Widget>[
          const SizedBox(height: SSpacing.md),
          Text(
            l10n.meetDeleteProfilePlan(
              plan.store == 'app_store'
                  ? l10n.meetVipStoreApple
                  : l10n.meetVipStorePlay,
            ),
            key: const ValueKey<String>('meet.delete.plan'),
          ),
        ],
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.keyName,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final String keyName;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    key: ValueKey<String>('meet.me.$keyName'),
    leading: Icon(icon),
    title: Text(label),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: onTap,
  );
}
