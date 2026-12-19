import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../shared/dispute_widgets.dart';

/// Dispute center: every dispute this person is party to, on either side of
/// the job, with the response date while open and, once decided, what that
/// side actually got back or received. Each opens the dispute page. Opening
/// a dispute happens from the job page via `showOpenDisputeSheet`.
class DisputesPage extends ConsumerWidget {
  const DisputesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final disputes = ref.watch(myDisputesProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.disputesTitle)),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(myDisputesProvider);
          await ref.read(myDisputesProvider.future);
        },
        child: disputes.when(
          loading: () => ListView(
            padding: const EdgeInsets.all(SSpacing.lg),
            children: const <Widget>[SSkeletonListTile(), SSkeletonListTile()],
          ),
          error: (Object error, _) => ListView(
            padding: const EdgeInsets.all(SSpacing.lg),
            children: <Widget>[
              SErrorState(
                title: l10n.stateErrorGeneric,
                message: localizedError(l10n, error),
                retryLabel: l10n.actionRetry,
                onRetry: () => ref.invalidate(myDisputesProvider),
              ),
            ],
          ),
          data: (List<Dispute> data) {
            if (data.isEmpty) {
              return ListView(
                padding: const EdgeInsets.all(SSpacing.lg),
                children: <Widget>[
                  SEmptyState(
                    icon: Icons.gavel_outlined,
                    title: l10n.disputesEmpty,
                  ),
                ],
              );
            }
            return ListView(
              padding: const EdgeInsets.all(SSpacing.lg),
              children: <Widget>[
                for (final Dispute dispute in data)
                  Padding(
                    padding: const EdgeInsets.only(bottom: SSpacing.sm),
                    child: DisputeSummaryCard(
                      dispute: dispute,
                      onOpen: () =>
                          context.push(AppRoutes.disputeDetailPath(dispute.id)),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
