import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/providers.dart';
import 'provider_offer_card.dart';

/// The provider's negotiations across all requests (M8.6), one card per
/// thread: withdraw an offer that waits on the customer; accept, counter or
/// decline when the customer countered. Answered rows are history and are
/// not shown.
class MyOffersPage extends ConsumerWidget {
  const MyOffersPage({super.key});

  /// Changes when an offer is added or answered: that moves the errand on
  /// too, so what is known about it is read again.
  static String? _answers(List<Offer>? offers) =>
      offers?.map((o) => '${o.id} ${o.status.name}').join(',');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final offers = ref.watch(myOffersProvider);
    // The offers show without it when it cannot be read.
    final about =
        ref.watch(myOfferRequestsProvider).value ??
        const <String, OfferRequest>{};
    ref.listen<String?>(myOffersProvider.select((o) => _answers(o.value)), (
      before,
      now,
    ) {
      if (before != null) ref.invalidate(myOfferRequestsProvider);
    });
    return Scaffold(
      appBar: AppBar(title: Text(l10n.myOffersTitle)),
      body: SafeArea(
        child: offers.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(SSpacing.lg),
            child: Column(
              children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
            ),
          ),
          error: (Object error, _) => SErrorState(
            title: l10n.stateErrorGeneric,
            message: localizedError(l10n, error),
            retryLabel: l10n.actionRetry,
            onRetry: () => ref.invalidate(myOffersProvider),
          ),
          data: (List<Offer> data) {
            final current = currentOffers(data);
            return RefreshIndicator(
              onRefresh: () async {
                ref
                  ..invalidate(myOffersProvider)
                  ..invalidate(myOfferRequestsProvider);
                await ref.read(myOffersProvider.future);
              },
              child: current.isEmpty
                  ? ListView(
                      children: <Widget>[
                        const SizedBox(height: SSpacing.xxxl),
                        SEmptyState(
                          icon: Icons.handshake_outlined,
                          title: l10n.myOffersEmpty,
                        ),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(SSpacing.lg),
                      itemCount: current.length,
                      // A newer offer moves the cards down. Without this each
                      // starts anew, and a counter being typed is lost.
                      findChildIndexCallback: (Key key) {
                        final at = current.indexWhere(
                          (o) => ValueKey<String>(o.id) == key,
                        );
                        return at < 0 ? null : at;
                      },
                      itemBuilder: (BuildContext context, int index) =>
                          ProviderOfferCard(
                            key: ValueKey<String>(current[index].id),
                            offer: current[index],
                            about: about[current[index].requestId],
                          ),
                    ),
            );
          },
        ),
      ),
    );
  }
}
