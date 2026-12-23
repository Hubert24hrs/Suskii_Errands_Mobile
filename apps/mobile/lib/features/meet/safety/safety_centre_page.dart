import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/dialler.dart';
import '../../../app/external_links.dart';
import '../../../app/labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../me/me_page.dart';
import '../shell/meet_shell.dart';
import 'ended_chats_sheet.dart';

/// The child-safety inbox named on the CSAE standards page (design §8.11).
const String kMeetChildSafetyEmail = 'childsafety@suskiierrand.com';

/// The safety centre (design §8.4): tips, how reports work, a report from a
/// chat that has ended, a child-safety concern that needs nobody to be named,
/// the local emergency numbers, and the guidelines. Works while suspended,
/// which is when it is also the landing page.
class MeetSafetyCentrePage extends ConsumerWidget {
  const MeetSafetyCentrePage({this.suspended = false, super.key});

  final bool suspended;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final access = ref.watch(meetAccessProvider).value;
    final boot = ref.watch(bootstrapProvider).value;
    final guidelines = access?.guidelines?.url;
    final until = access?.suspension?.endsAt;
    final numbers =
        boot?.countryPack.emergencyNumbers ?? const <EmergencyNumber>[];
    // Deleting the profile has its place in Me, which is closed to somebody
    // suspended or not yet on the changed guidelines. They can do it here.
    final canDelete =
        access?.profile != null &&
        meetLanding(access!) != AppRoutes.meetDiscover;
    // Read before the delete dialog needs it, so its text does not grow.
    if (canDelete) ref.watch(meetEntitlementsProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.meetSafetyCentre),
        leading: BackButton(
          onPressed: () => context.canPop()
              ? context.pop()
              : context.go(
                  suspended ? meetErrandsHome(ref) : AppRoutes.meetDiscover,
                ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        children: <Widget>[
          if (suspended || access?.suspended == true) ...<Widget>[
            SSafetyBanner(
              key: const ValueKey<String>('meet.safety.suspended'),
              message: until == null
                  ? l10n.meetSuspendedBody
                  : l10n.meetSuspendedUntil(
                      MaterialLocalizations.of(context)
                          .formatMediumDate(until.toLocal()),
                    ),
              icon: Icons.pause_circle_outline_rounded,
            ),
            const SizedBox(height: SSpacing.lg),
          ],
          Text(l10n.meetSafetyTips, style: theme.textTheme.titleMedium),
          const SizedBox(height: SSpacing.sm),
          for (final tip in <String>[
            l10n.meetTipPublic,
            l10n.meetTipTellFriend,
            l10n.meetTipNoMoney,
            l10n.meetTipStayOnSuskii,
          ])
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.check_circle_outline_rounded),
              title: Text(tip),
            ),
          const SizedBox(height: SSpacing.lg),
          Text(l10n.meetHowReportsWork, style: theme.textTheme.titleMedium),
          const SizedBox(height: SSpacing.sm),
          Text(l10n.meetReportConfirm),
          if (access?.profile != null)
            ListTile(
              key: const ValueKey<String>('meet.safety.endedChats'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.speaker_notes_off_outlined),
              title: Text(l10n.meetEndedChatsReport),
              onTap: () => showMeetEndedChats(context),
            ),
          const SizedBox(height: SSpacing.lg),
          SButton(
            key: const ValueKey<String>('meet.safety.childSafety'),
            label: l10n.meetChildSafetyConcern,
            icon: Icons.child_care_outlined,
            variant: SButtonVariant.danger,
            onPressed: () => showMeetReportSheet(
              context,
              subjectKind: MeetSubjectKind.none,
              subjectId: null,
            ),
          ),
          const SizedBox(height: SSpacing.sm),
          TextButton(
            onPressed: () => openEmail(kMeetChildSafetyEmail),
            child: Text(l10n.meetChildSafetyEmail(kMeetChildSafetyEmail)),
          ),
          if (numbers.isNotEmpty) ...<Widget>[
            const SizedBox(height: SSpacing.lg),
            Text(l10n.sosEmergencyNumbers, style: theme.textTheme.titleMedium),
            for (final number in numbers)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.phone_in_talk_outlined),
                title: Text(emergencyNumberLabel(l10n, number.labelKey)),
                trailing: Text(
                  number.number,
                  style: theme.textTheme.titleMedium,
                ),
                onTap: () => dialWithToast(context, ref, number.number),
              ),
          ],
          if (guidelines != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.menu_book_outlined),
              title: Text(l10n.meetGuidelines),
              onTap: () => openExternalUrl(guidelines),
            ),
          if (suspended || access?.suspended == true)
            ListTile(
              key: const ValueKey<String>('meet.safety.blocked'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.block_rounded),
              title: Text(l10n.meetBlockedList),
              onTap: () => context.push(AppRoutes.meetMeBlocked),
            ),
          if (canDelete)
            ListTile(
              key: const ValueKey<String>('meet.safety.delete'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(l10n.meetDeleteProfile),
              onTap: () async {
                final deleted = await MeetMePage.delete(context, ref);
                if (deleted && context.mounted) {
                  showMeetMessage(context, l10n.meetProfileDeleted);
                }
              },
            ),
        ],
      ),
    );
  }
}
