import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';

/// Somebody's full profile: photos, details, prompts and today's answer,
/// with a wink or a poke, and report and block in the overflow. A profile
/// that cannot be seen (blocked, paused, held, gone) says only that, never
/// which (ERR_MEET_PROFILE_NOT_FOUND covers them all).
class MeetProfilePage extends ConsumerWidget {
  const MeetProfilePage({required this.profileId, super.key});

  final String profileId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final value = ref.watch(meetProfileProvider(profileId));
    final card = value.value;
    return Scaffold(
      appBar: AppBar(
        title: Text(card == null ? '' : card.firstName),
        actions: <Widget>[
          if (card != null)
            MeetPersonMenu(
              profileId: profileId,
              name: card.firstName,
              onBlocked: () => context.leave(AppRoutes.meetDiscover),
            ),
        ],
      ),
      body: value.hasError && !value.hasValue && _notFound(value.error)
          ? SEmptyState(
              icon: Icons.person_off_outlined,
              title: l10n.meetProfileUnavailable,
            )
          : MeetAsync<DiscoveryCard>(
              value: value,
              onRetry: () => ref.invalidate(meetProfileProvider(profileId)),
              data: (c) => _Body(card: c),
            ),
    );
  }

  static bool _notFound(Object? e) =>
      e is AppError && e.code == ErrorCodes.meetProfileNotFound;
}

class _Body extends ConsumerWidget {
  const _Body({required this.card});

  final DiscoveryCard card;

  Future<void> _signal(
    BuildContext context,
    WidgetRef ref,
    SignalKind kind,
  ) async {
    final l10n = AppLocalizations.of(context);
    final done = await runMeetIntent<SignalResult>(
      context,
      ref,
      MeetIntents.signal(kind.wire, card.profileId, meetLocalDate(clock.now())),
      (key) => ref
          .read(meetDiscoveryRepositoryProvider)
          .sendSignal(
            profileId: card.profileId,
            kind: kind,
            idempotencyKey: key,
          ),
    );
    if (done != null && context.mounted) {
      showMeetMessage(
        context,
        kind == SignalKind.wink
            ? l10n.meetWinkSent(card.firstName)
            : l10n.meetPokeSent(card.firstName),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final activity = MeetLabels.activity(l10n, card.active);
    final details = <String>[
      if (card.distanceBand != null) MeetLabels.band(l10n, card.distanceBand!),
      ?activity,
      if (card.intent != null) MeetLabels.intent(l10n, card.intent!),
    ];
    return ListView(
      padding: const EdgeInsets.only(bottom: SSpacing.xxl),
      children: <Widget>[
        AspectRatio(
          aspectRatio: 4 / 5,
          child: SPhotoCard(
            photoPaths: <String>[
              for (final p in card.photos) p.path ?? p.thumbPath,
            ],
            title: meetTitle(l10n, card.firstName, card.age),
            verified: card.verified,
            verifiedLabel: l10n.meetVerified,
            nextPhotoLabel: l10n.meetNextPhoto,
            previousPhotoLabel: l10n.meetPreviousPhoto,
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(SSpacing.gutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (details.isNotEmpty)
                Text(details.join(' · '), style: theme.textTheme.bodyMedium),
              if (card.superInterestFromThem) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                Text(
                  l10n.meetSuperInterestFrom(card.firstName),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: m.loveText,
                  ),
                ),
              ],
              if ((card.bio ?? '').isNotEmpty) ...<Widget>[
                const SizedBox(height: SSpacing.lg),
                Text(card.bio!, style: theme.textTheme.bodyLarge),
              ],
              if (card.interests.isNotEmpty) ...<Widget>[
                const SizedBox(height: SSpacing.lg),
                Wrap(
                  spacing: SSpacing.sm,
                  runSpacing: SSpacing.sm,
                  children: <Widget>[
                    for (final i in card.interests)
                      Chip(label: Text(MeetLabels.interest(l10n, i))),
                  ],
                ),
              ],
              for (final p in card.prompts) ...<Widget>[
                const SizedBox(height: SSpacing.lg),
                Text(
                  MeetLabels.prompt(l10n, p.key),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: SSpacing.xs),
                Text(p.answer, style: theme.textTheme.titleMedium),
              ],
              if (card.dailyAnswer != null) ...<Widget>[
                const SizedBox(height: SSpacing.lg),
                Text(
                  card.dailyAnswer!.prompt,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Text(card.dailyAnswer!.answer),
              ],
              const SizedBox(height: SSpacing.xl),
              Row(
                children: <Widget>[
                  Expanded(
                    child: SButton(
                      key: const ValueKey<String>('meet.profile.wink'),
                      label: l10n.meetWink,
                      icon: Icons.sentiment_satisfied_alt_rounded,
                      variant: SButtonVariant.secondary,
                      onPressed: () => _signal(context, ref, SignalKind.wink),
                    ),
                  ),
                  const SizedBox(width: SSpacing.md),
                  Expanded(
                    child: SButton(
                      key: const ValueKey<String>('meet.profile.poke'),
                      label: l10n.meetPoke,
                      icon: Icons.touch_app_outlined,
                      variant: SButtonVariant.secondary,
                      onPressed: () => _signal(context, ref, SignalKind.poke),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
