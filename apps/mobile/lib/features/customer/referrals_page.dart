import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/providers.dart';
import '../../app/share_text.dart';
import '../account/friend_code.dart';
import 'wallet_page.dart';

/// Referrals (M5): the person's own code and link, how many friends joined
/// with them, and a friend's code for somebody who has not entered one. What
/// referrals earn shows only once there is something: no reward is paid at
/// launch, and nothing here may promise one.
class ReferralsPage extends ConsumerWidget {
  const ReferralsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final summary = ref.watch(referralSummaryProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.referralTitle)),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(referralSummaryProvider);
          await ref.read(referralSummaryProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.all(SSpacing.lg),
          children: <Widget>[
            summary.when(
              loading: () => const Column(
                children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
              ),
              error: (Object error, _) => SErrorState(
                title: l10n.stateErrorGeneric,
                message: localizedError(l10n, error),
                retryLabel: l10n.actionRetry,
                onRetry: () => ref.invalidate(referralSummaryProvider),
              ),
              data: (ReferralSummary data) {
                final earns =
                    data.earnedTotal.minorUnits != 0 ||
                    data.holding.minorUnits != 0 ||
                    data.available.minorUnits != 0;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _MyCode(data),
                    if (!data.hasReferrer) const _FriendCode(),
                    if (earns || data.invitedCount > 0) ...<Widget>[
                      const SizedBox(height: SSpacing.md),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(SSpacing.lg),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              if (earns)
                                _stat(
                                  theme,
                                  l10n.referralTotalEarned,
                                  data.earnedTotal.format(locale: locale),
                                ),
                              _stat(
                                theme,
                                l10n.referralJoined,
                                '${data.invitedCount}',
                              ),
                              if (earns)
                                _stat(
                                  theme,
                                  l10n.referralPending,
                                  data.holding.format(locale: locale),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (earns) ...<Widget>[
                      const SizedBox(height: SSpacing.md),
                      SButton(
                        label: l10n.referralWithdraw,
                        variant: SButtonVariant.secondary,
                        icon: Icons.payments_outlined,
                        onPressed: data.available.minorUnits > 0
                            ? () => showWithdrawSheet(
                                context,
                                currencyCode: data.available.currencyCode,
                                onSubmit: (Money amount, String key) => ref
                                    .read(referralRepositoryProvider)
                                    .requestWithdrawal(
                                      amount,
                                      idempotencyKey: key,
                                    ),
                              )
                            : null,
                      ),
                    ],
                    const SizedBox(height: SSpacing.lg),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(SSpacing.lg),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              l10n.referralHowTitle,
                              style: theme.textTheme.titleMedium,
                            ),
                            const SizedBox(height: SSpacing.sm),
                            Text(
                              l10n.referralHowBody,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (data.invitedCount == 0) ...<Widget>[
                      const SizedBox(height: SSpacing.lg),
                      SEmptyState(
                        icon: Icons.group_add_outlined,
                        title: l10n.referralEmpty,
                      ),
                    ],
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _stat(ThemeData theme, String label, String value) {
    return Expanded(
      child: Column(
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: SSpacing.xs),
          Text(
            value,
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// The person's own code and link, to copy or to share.
class _MyCode extends StatelessWidget {
  const _MyCode(this.data);

  final ReferralSummary data;

  void _copy(BuildContext context, String text, String copied) {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    showSToast(context, copied);
  }

  Future<void> _share(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final shared = await shareText(
      l10n.referralShareMessage(data.code, data.shareLink),
    );
    if (shared || !context.mounted) return;
    _copy(context, data.shareLink, l10n.referralLinkCopied);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    Widget line(
      String label,
      String value,
      TextStyle? style, {
      required String copy,
      required String copied,
    }) => Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SSpacing.xs),
              Text(value, style: style),
            ],
          ),
        ),
        IconButton(
          icon: const Icon(Icons.copy_outlined),
          tooltip: copy,
          onPressed: () => _copy(context, value, copied),
        ),
      ],
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            line(
              l10n.referralYourCode,
              data.code,
              theme.textTheme.headlineSmall,
              copy: l10n.referralCopyCode,
              copied: l10n.referralCopied,
            ),
            const SizedBox(height: SSpacing.md),
            line(
              l10n.referralYourLink,
              data.shareLink,
              theme.textTheme.bodyMedium,
              copy: l10n.referralCopyLink,
              copied: l10n.referralLinkCopied,
            ),
            const SizedBox(height: SSpacing.lg),
            SButton(
              key: const ValueKey<String>('referral.share'),
              label: l10n.referralShare,
              icon: Icons.share_outlined,
              onPressed: () => unawaited(_share(context)),
            ),
          ],
        ),
      ),
    );
  }
}

/// A friend's code, for somebody who did not add one at sign up.
class _FriendCode extends ConsumerStatefulWidget {
  const _FriendCode();

  @override
  ConsumerState<_FriendCode> createState() => _FriendCodeState();
}

class _FriendCodeState extends ConsumerState<_FriendCode> {
  final TextEditingController _code = TextEditingController();
  String? _error;
  bool _adding = false;
  bool _added = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    if (_adding) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _adding = true;
      _error = null;
    });
    final problem = await claimFriendCode(ref, l10n, _code.text);
    if (!mounted) return;
    setState(() {
      _adding = false;
      _error = problem;
      _added = problem == null;
    });
    if (problem != null) return;
    showSToast(context, l10n.referralFriendAdded);
    ref.invalidate(referralSummaryProvider);
  }

  @override
  Widget build(BuildContext context) {
    if (_added) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: SSpacing.md),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(SSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                l10n.referralFriendTitle,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: SSpacing.xs),
              Text(
                l10n.referralFriendBody,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SSpacing.md),
              FriendCodeField(
                fieldKey: const ValueKey<String>('referral.friendCode'),
                controller: _code,
                label: l10n.referralFriendLabel,
                error: _error,
                enabled: !_adding,
                onChanged: () {
                  if (_error != null) setState(() => _error = null);
                },
                onSubmitted: () => unawaited(_add()),
              ),
              const SizedBox(height: SSpacing.md),
              SButton(
                key: const ValueKey<String>('referral.friendCode.add'),
                label: l10n.referralFriendAdd,
                variant: SButtonVariant.secondary,
                loading: _adding,
                onPressed: _adding ? null : () => unawaited(_add()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
