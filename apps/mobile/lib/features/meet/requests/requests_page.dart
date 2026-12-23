import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../common/meet_perks.dart';

/// Direct requests: notes from people the caller has not matched with.
/// Accepting opens a conversation; declining tells the sender nothing more
/// than that it was not accepted. The sent tab shows where the caller's own
/// requests stand.
class MeetRequestsPage extends ConsumerWidget {
  const MeetRequestsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: context.meetColors.background,
        appBar: AppBar(
          title: Text(l10n.meetRequestsTitle),
          bottom: TabBar(
            tabs: <Widget>[
              Tab(text: l10n.meetRequestsInbox),
              Tab(text: l10n.meetRequestsSent),
            ],
          ),
        ),
        body: const TabBarView(
          children: <Widget>[_List(inbox: true), _List(inbox: false)],
        ),
      ),
    );
  }
}

class _List extends ConsumerStatefulWidget {
  const _List({required this.inbox});

  final bool inbox;

  @override
  ConsumerState<_List> createState() => _ListState();
}

class _ListState extends ConsumerState<_List> {
  /// Requests with an answer on its way: Accept then Decline in quick
  /// succession must not send both.
  final Set<String> _answering = <String>{};

  bool get inbox => widget.inbox;

  Future<void> _respond(
    BuildContext context,
    WidgetRef ref,
    MeetReachRequest r,
    bool accept,
  ) async {
    if (!_answering.add(r.requestId)) return;
    setState(() {});
    try {
      await _answer(context, ref, r, accept);
    } finally {
      if (mounted) setState(() => _answering.remove(r.requestId));
    }
  }

  Future<void> _answer(
    BuildContext context,
    WidgetRef ref,
    MeetReachRequest r,
    bool accept,
  ) async {
    final result = await runMeetAction<({String? conversationId})>(
      context,
      ref,
      MeetIntents.respondReach(r.requestId, accept),
      (key) async => (
        conversationId: await ref
            .read(meetExploreRepositoryProvider)
            .respondReachRequest(
              requestId: r.requestId,
              accept: accept,
              idempotencyKey: key,
            ),
      ),
    );
    if (result == null || !context.mounted) return;
    ref
      ..invalidate(meetReachInboxProvider)
      ..invalidate(meetConversationsProvider)
      // An accepted one is a match too, which the chat needs to end it.
      ..invalidate(meetMatchesProvider)
      ..invalidate(meetAccessProvider);
    final conversation = result.conversationId;
    if (accept && conversation != null) {
      await context.push(AppRoutes.meetChatPath(conversation));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final provider = inbox ? meetReachInboxProvider : meetReachSentProvider;
    final value = ref.watch(provider);
    return MeetAsync<List<MeetReachRequest>>(
      value: value,
      onRetry: () => ref.invalidate(provider),
      data: (list) {
        if (list.isEmpty) {
          return SEmptyState(
            key: ValueKey<String>('meet.requests.empty.$inbox'),
            icon: Icons.mark_email_read_outlined,
            title: inbox ? l10n.meetRequestsEmpty : l10n.meetRequestsSentEmpty,
          );
        }
        return ListView.separated(
          padding: const EdgeInsets.all(SSpacing.gutter),
          itemCount: list.length,
          separatorBuilder: (_, _) => const SizedBox(height: SSpacing.md),
          itemBuilder: (context, i) {
            final r = list[i];
            final p = r.profile;
            return Card(
              key: ValueKey<String>('meet.request.${r.requestId}'),
              child: Padding(
                padding: const EdgeInsets.all(SSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: SizedBox.square(
                        dimension: 48,
                        child: SNetworkPhoto(
                          path: p?.thumbPath,
                          borderRadius: SRadius.borderPill,
                        ),
                      ),
                      title: Text(
                        p == null
                            ? ''
                            : (p.age == null
                                  ? p.firstName
                                  : '${p.firstName}, ${p.age}'),
                      ),
                      subtitle: inbox ? null : Text(_status(l10n, r.status)),
                      trailing: p == null
                          ? null
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (p.vip) const MeetVipMark(compact: true),
                                if (inbox)
                                  MeetPersonMenu(
                                    profileId: p.profileId,
                                    name: p.firstName,
                                    reportDetails: l10n.meetReportTheyWrote(
                                      r.message,
                                    ),
                                  ),
                              ],
                            ),
                      onTap: p == null
                          ? null
                          : () => context.pushInApp(
                              AppRoutes.meetProfilePath(p.profileId),
                            ),
                    ),
                    Text(r.message, style: theme.textTheme.bodyLarge),
                    if (inbox) ...<Widget>[
                      const SizedBox(height: SSpacing.md),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: SButton(
                              key: ValueKey<String>(
                                'meet.request.decline.${r.requestId}',
                              ),
                              label: l10n.meetRequestsDecline,
                              variant: SButtonVariant.secondary,
                              onPressed: _answering.contains(r.requestId)
                                  ? null
                                  : () => _respond(context, ref, r, false),
                            ),
                          ),
                          const SizedBox(width: SSpacing.md),
                          Expanded(
                            child: SButton(
                              key: ValueKey<String>(
                                'meet.request.accept.${r.requestId}',
                              ),
                              label: l10n.meetRequestsAccept,
                              onPressed: _answering.contains(r.requestId)
                                  ? null
                                  : () => _respond(context, ref, r, true),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  static String _status(AppLocalizations l10n, String status) =>
      switch (status) {
        'accepted' => l10n.meetRequestsStatusAccepted,
        // The sender is told "not accepted", never "declined".
        'not_accepted' || 'declined' => l10n.meetRequestsStatusDeclined,
        'expired' => l10n.meetRequestsStatusExpired,
        _ => l10n.meetRequestsStatusPending,
      };
}
