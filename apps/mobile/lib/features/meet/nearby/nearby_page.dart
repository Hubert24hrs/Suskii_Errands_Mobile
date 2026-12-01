import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../events/events_tab.dart';

/// Nearby (design §6.3 item 11): whether you are visible, your approximate
/// area, then People by distance band (no map, no presence, no metres) and
/// Events, today's meet-ups. With `meet.nearby` off it is Events only.
class MeetNearbyPage extends ConsumerStatefulWidget {
  const MeetNearbyPage({super.key});

  @override
  ConsumerState<MeetNearbyPage> createState() => _MeetNearbyPageState();
}

class _MeetNearbyPageState extends ConsumerState<MeetNearbyPage> {
  bool _events = false;

  Future<void> _setVisible(bool visible) async {
    final done = await runMeetIntent<bool>(
      context,
      ref,
      MeetIntents.setDiscoverable(visible),
      (key) async {
        await ref
            .read(meetProfileRepositoryProvider)
            .setDiscoverable(visible, idempotencyKey: key);
        return true;
      },
    );
    if (done == true) {
      ref
        ..invalidate(meetAccessProvider)
        ..invalidate(meetMyProfileProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final access = ref.watch(meetAccessProvider).value;
    final peopleOn = access?.has(MeetFeature.nearby) ?? false;
    final events = _events || !peopleOn;
    final me = ref.watch(meetMyProfileProvider).value;
    final visible = access?.profile?.discoverable ?? false;
    final area = me?.profile?.area?.label;
    return Scaffold(
      backgroundColor: context.meetColors.background,
      appBar: AppBar(
        title: Text(peopleOn ? l10n.meetTabNearby : l10n.meetTabEvents),
        actions: <Widget>[
          if (access?.profile != null)
            Padding(
              padding: const EdgeInsets.only(right: SSpacing.md),
              child: SVisibleToggle(
                key: const ValueKey<String>('meet.visible'),
                visible: visible,
                visibleLabel: l10n.meetVisible,
                hiddenLabel: l10n.meetHidden,
                onChanged: _setVisible,
              ),
            ),
        ],
      ),
      body: Column(
        children: <Widget>[
          if (peopleOn) ...<Widget>[
            ListTile(
              key: const ValueKey<String>('meet.area'),
              leading: const Icon(Icons.place_outlined),
              title: Text(
                area == null
                    ? l10n.meetAreaNotSet
                    : l10n.meetAreaWithin(
                        area,
                        me?.prefs.maxBandKm ?? kMeetMaxBandKm[3],
                      ),
              ),
              trailing: TextButton(
                key: const ValueKey<String>('meet.area.edit'),
                onPressed: () async {
                  if (await updateMeetArea(context, ref)) {
                    ref.invalidate(meetNearbyProvider);
                  }
                },
                child: Text(l10n.meetEdit),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SSpacing.gutter),
              child: SegmentedButton<bool>(
                segments: <ButtonSegment<bool>>[
                  ButtonSegment<bool>(
                    value: false,
                    label: Text(l10n.meetPeople),
                  ),
                  ButtonSegment<bool>(
                    value: true,
                    label: Text(l10n.meetEvents),
                  ),
                ],
                selected: <bool>{events},
                onSelectionChanged: (s) => setState(() => _events = s.first),
              ),
            ),
            const SizedBox(height: SSpacing.sm),
          ],
          Expanded(
            child: events
                ? const MeetEventsTab()
                : _People(muted: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _People extends ConsumerWidget {
  const _People({required this.muted});

  final Color muted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final page = ref.watch(meetNearbyProvider(null));
    if (page.hasError &&
        !page.hasValue &&
        page.error is AppError &&
        (page.error! as AppError).code == ErrorCodes.meetProfileIncomplete) {
      return SEmptyState(
        icon: Icons.near_me_outlined,
        title: l10n.meetNearbyNeedsProfile,
      );
    }
    return MeetAsync<NearbyPage>(
      value: page,
      onRetry: () => ref.invalidate(meetNearbyProvider(null)),
      data: (p) {
        final byBand = <DistanceBand, List<MeetCardLite>>{};
        for (final c in p.cards) {
          final band = c.distanceBand;
          if (band != null) (byBand[band] ??= <MeetCardLite>[]).add(c);
        }
        return ListView(
          key: const ValueKey<String>('meet.nearby.people'),
          padding: const EdgeInsets.fromLTRB(
            SSpacing.gutter,
            SSpacing.sm,
            SSpacing.gutter,
            SSpacing.xxl,
          ),
          children: <Widget>[
            if (p.cards.isEmpty)
              SEmptyState(
                icon: Icons.near_me_outlined,
                title: p.capped ? l10n.meetNearbyCapped : l10n.meetNearbyEmpty,
              ),
            for (final band in DistanceBand.values)
              if (byBand[band] != null) ...<Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: SSpacing.sm),
                  child: Text(
                    MeetLabels.band(l10n, band),
                    key: ValueKey<String>('meet.band.${band.name}'),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                GridView.count(
                  crossAxisCount: 3,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: SSpacing.sm,
                  crossAxisSpacing: SSpacing.sm,
                  childAspectRatio: 0.72,
                  children: <Widget>[
                    for (final c in byBand[band]!)
                      SNearbyTile(
                        key: ValueKey<String>('meet.nearby.${c.profileId}'),
                        photoPath: c.photo?.thumbPath,
                        title: meetTitle(l10n, c.firstName, c.age),
                        subtitle: MeetLabels.activity(l10n, c.active),
                        verified: c.verified,
                        verifiedLabel: l10n.meetVerified,
                        onTap: () => context.push(
                          AppRoutes.meetProfilePath(c.profileId),
                        ),
                      ),
                  ],
                ),
              ],
            if (p.capped && p.cards.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.lg),
                child: Text(
                  l10n.meetNearbyCapped,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ),
          ],
        );
      },
    );
  }
}
