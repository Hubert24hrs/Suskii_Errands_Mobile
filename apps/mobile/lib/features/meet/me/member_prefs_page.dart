import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../common/meet_common.dart';
import '../common/meet_explore_labels.dart';
import '../common/meet_perks.dart';

/// Membership preferences: browse privately, show the VIP badge, accept
/// direct requests, and the chat theme. A choice the caller's tier does not
/// include is refused by the server and opens the paywall; with no plans on
/// sale the VIP ones are not there.
class MeetMemberPrefsPage extends ConsumerWidget {
  const MeetMemberPrefsPage({super.key});

  Future<void> _set(
    BuildContext context,
    WidgetRef ref,
    MeetMemberPrefsPatch patch,
  ) async {
    final done = await runMeetAction<MeetMemberPrefs>(
      context,
      ref,
      null,
      (_) => ref.read(meetExploreRepositoryProvider).setMemberPrefs(patch),
    );
    if (done != null) ref.invalidate(meetMemberPrefsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final value = ref.watch(meetMemberPrefsProvider);
    final badgeOn = ref.watch(meetPerkInReachProvider(MeetPerks.vipBadge));
    final themesOn = ref.watch(meetPerkInReachProvider(MeetPerks.chatThemes));
    return Scaffold(
      backgroundColor: context.meetColors.background,
      appBar: AppBar(title: Text(l10n.meetPrefsTitle)),
      body: MeetAsync<MeetMemberPrefs>(
        value: value,
        onRetry: () => ref.invalidate(meetMemberPrefsProvider),
        data: (p) => ListView(
          children: <Widget>[
            SwitchListTile(
              key: const ValueKey<String>('meet.prefs.private'),
              title: Text(l10n.meetPrefsBrowsePrivately),
              subtitle: Text(l10n.meetPrefsBrowsePrivatelyBody),
              value: p.browsePrivately,
              onChanged: (v) =>
                  _set(context, ref, MeetMemberPrefsPatch(browsePrivately: v)),
            ),
            if (badgeOn)
              SwitchListTile(
                key: const ValueKey<String>('meet.prefs.badge'),
                title: Text(l10n.meetPrefsShowBadge),
                value: p.showVipBadge,
                onChanged: (v) =>
                    _set(context, ref, MeetMemberPrefsPatch(showVipBadge: v)),
              ),
            SwitchListTile(
              key: const ValueKey<String>('meet.prefs.requests'),
              title: Text(l10n.meetPrefsAllowRequests),
              value: p.allowRequests,
              onChanged: (v) =>
                  _set(context, ref, MeetMemberPrefsPatch(allowRequests: v)),
            ),
            if (themesOn) ...<Widget>[
              ListTile(title: Text(l10n.meetPrefsTheme)),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SSpacing.gutter,
                ),
                child: Wrap(
                  spacing: SSpacing.sm,
                  runSpacing: SSpacing.sm,
                  children: <Widget>[
                    for (final t in p.themes)
                      ChoiceChip(
                        key: ValueKey<String>('meet.prefs.theme.$t'),
                        label: Text(MeetExLabels.theme(l10n, t)),
                        selected: p.chatTheme == t,
                        onSelected: (_) => _set(
                          context,
                          ref,
                          MeetMemberPrefsPatch(chatTheme: t),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
