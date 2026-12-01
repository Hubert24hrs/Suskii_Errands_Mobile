import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/providers.dart';
import '../../app/router.dart';

/// The reminder a provider who skipped their documents sees on the home
/// screen until they are sent (owner brief 2026-12-01). Shown to accounts
/// that chose Service Provider at sign up and are not yet in review or
/// approved; nothing for anybody else.
class ProviderVerifyReminder extends ConsumerWidget {
  const ProviderVerifyReminder({super.key});

  static bool shows(AppUser? user) =>
      user != null &&
      user.signupRole == UserMode.provider &&
      switch (user.effectiveProviderStatus) {
        ProviderStatus.notRegistered ||
        ProviderStatus.pendingVerification ||
        ProviderStatus.rejected => true,
        _ => false,
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Bootstrap first: it is fetched again once the role is chosen, while
    // the session's copy of the profile is the one from signing in.
    final user =
        ref.watch(bootstrapProvider).value?.user ??
        ref.watch(authStateProvider).value?.user;
    if (!shows(user)) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final registered =
        user!.effectiveProviderStatus != ProviderStatus.notRegistered;
    return Padding(
      padding: const EdgeInsets.only(bottom: SSpacing.lg),
      child: SGlass(
        key: const ValueKey<String>('home.providerReminder'),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.verified_user_outlined,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: SSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    l10n.providerVerifyReminderTitle,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: SSpacing.xs / 2),
                  Text(
                    l10n.providerVerifyReminderBody,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              key: const ValueKey<String>('home.providerReminder.open'),
              onPressed: () => context.push(
                registered
                    ? AppRoutes.providerKyc
                    : AppRoutes.providerOnboarding,
              ),
              child: Text(l10n.providerVerifyReminderAction),
            ),
          ],
        ),
      ),
    );
  }
}
