import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/maps.dart';
import '../../app/meet_providers.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import 'common/meet_common.dart';
import 'gate/meet_gate_page.dart';
import 'meet_labels.dart';

/// Host a meet-up in a public place. The server checks every field again;
/// what is checked here is only what saves a round trip. Somebody Meet is
/// open to who never gave their date of birth is asked for it first.
class CreateMeetPage extends ConsumerStatefulWidget {
  const CreateMeetPage({super.key});

  @override
  ConsumerState<CreateMeetPage> createState() => _CreateMeetPageState();
}

class _CreateMeetPageState extends ConsumerState<CreateMeetPage> {
  final TextEditingController _title = TextEditingController();
  final TextEditingController _description = TextEditingController();
  final TextEditingController _venue = TextEditingController();
  final TextEditingController _capacity = TextEditingController(text: '10');

  MeetupTopic _topic = MeetupTopic.social;
  late DateTime _startsAt = _defaultStart();
  int _hours = 2;

  /// The venue, from the pin on the map: a public place everybody can see,
  /// so never the host's own position.
  GeoPoint? _point;
  bool _busy = false;
  Object? _error;
  bool _needVenue = false;

  /// How many people it is for, or null while that is no number the server
  /// takes.
  int? get _places {
    final n = int.tryParse(_capacity.text.trim());
    return n != null && n >= 2 && n <= 500 ? n : null;
  }

  /// One key per draft: a retry after a lost response is the same meet-up.
  String? _createKey;

  /// Set once the form has been shown. It then stays, with what was typed:
  /// a date of birth the server still turns out to need is asked for over it.
  bool _open = false;

  static DateTime _defaultStart() {
    final t = DateTime.now().add(const Duration(days: 1));
    return DateTime(t.year, t.month, t.day, 10);
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _venue.dispose();
    _capacity.dispose();
    super.dispose();
  }

  void _edited() => setState(() {
    _createKey = null;
    _error = null;
  });

  /// The pin came to rest. The map reports the same pin again when it is
  /// scrolled away and back; that is not another venue, and a new key for it
  /// would publish a retry as a second meet-up.
  void _pinned(GeoPoint point) {
    final before = _point;
    if (before != null && metresBetween(before, point) < 1) return;
    _point = point;
    _edited();
  }

  Future<void> _pickStart() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _startsAt,
      firstDate: now,
      lastDate: now.add(const Duration(days: 90)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_startsAt),
    );
    if (time == null) return;
    setState(() {
      _startsAt = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
      _createKey = null;
    });
  }

  Future<void> _publish() async {
    final point = _point;
    if (point == null) {
      setState(() => _needVenue = true);
      return;
    }
    final places = _places;
    if (places == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final key = _createKey ??= newIdempotencyKey();
      final draft = MeetupDraft(
        title: _title.text.trim(),
        description: _description.text.trim(),
        topic: _topic,
        venueName: _venue.text.trim(),
        venue: point,
        startsAt: _startsAt,
        endsAt: _startsAt.add(Duration(hours: _hours)),
        capacity: places,
      );
      final id = await afterMeetAge(
        context,
        ref,
        () => ref
            .read(meetupRepositoryProvider)
            .createMeetup(draft, idempotencyKey: key),
      );
      if (id == null) return;
      ref
        ..invalidate(myMeetupsProvider)
        ..invalidate(nearbyMeetupsProvider);
      if (mounted) context.pushReplacement(AppRoutes.meetDetailPath(id));
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_open) {
      final access = ref.watch(meetAccessProvider);
      final state = access.value;
      _open = state == null ? access.hasError : !meetAsksAge(state);
    }
    if (!_open) {
      return MeetFrame(
        child: MeetAgePage(
          onGiven: () => setState(() => _open = true),
          onBack: () => context.leave(AppRoutes.meetEvents),
        ),
      );
    }
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final error = _error;
    final problem = _needVenue && _point == null
        ? l10n.meetFormVenueNeeded
        : error == null
        ? null
        : localizedError(l10n, error);
    final ready =
        _title.text.trim().length >= 3 &&
        _venue.text.trim().length >= 2 &&
        _places != null &&
        !_busy;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.meetCreate)),
      body: ListView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        children: <Widget>[
          STextField(
            key: const ValueKey<String>('meet.title'),
            label: l10n.meetFormTitle,
            controller: _title,
            maxLength: 80,
            onChanged: (_) => _edited(),
          ),
          const SizedBox(height: SSpacing.lg),
          STextField(
            key: const ValueKey<String>('meet.description'),
            label: l10n.meetFormDescription,
            controller: _description,
            maxLines: 4,
            maxLength: 1000,
            onChanged: (_) => _edited(),
          ),
          const SizedBox(height: SSpacing.lg),
          Text(l10n.meetFormTopic, style: theme.textTheme.labelLarge),
          const SizedBox(height: SSpacing.xs),
          Wrap(
            spacing: SSpacing.sm,
            runSpacing: SSpacing.sm,
            children: <Widget>[
              for (final topic in MeetupTopic.values)
                ChoiceChip(
                  label: Text(meetupTopicLabel(l10n, topic)),
                  selected: _topic == topic,
                  onSelected: (_) => setState(() {
                    _topic = topic;
                    _createKey = null;
                  }),
                ),
            ],
          ),
          const SizedBox(height: SSpacing.lg),
          STextField(
            key: const ValueKey<String>('meet.venue'),
            label: l10n.meetFormVenue,
            hint: l10n.meetFormVenueHint,
            controller: _venue,
            maxLength: 120,
            onChanged: (_) => _edited(),
          ),
          const SizedBox(height: SSpacing.sm),
          Text(
            l10n.meetFormVenuePublic,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SSpacing.sm),
          PickupMap(
            forVenue: true,
            showSearch: true,
            point: _point,
            onChanged: _pinned,
          ),
          const SizedBox(height: SSpacing.lg),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_outlined),
            title: Text(l10n.meetFormStart),
            subtitle: Text(meetupWhen(context, _startsAt)),
            onTap: _pickStart,
          ),
          Text(l10n.meetFormDuration, style: theme.textTheme.labelLarge),
          const SizedBox(height: SSpacing.xs),
          Wrap(
            spacing: SSpacing.sm,
            children: <Widget>[
              for (final h in const <int>[1, 2, 3, 4, 6, 8])
                ChoiceChip(
                  label: Text(l10n.meetFormHours(h)),
                  selected: _hours == h,
                  onSelected: (_) => setState(() {
                    _hours = h;
                    _createKey = null;
                  }),
                ),
            ],
          ),
          const SizedBox(height: SSpacing.lg),
          STextField(
            key: const ValueKey<String>('meet.capacity'),
            label: l10n.meetFormCapacity,
            controller: _capacity,
            keyboardType: TextInputType.number,
            errorText: _places == null ? l10n.meetFormCapacityNeeded : null,
            onChanged: (_) => _edited(),
          ),
          const SizedBox(height: SSpacing.xl),
          Text(
            l10n.meetSafetyBody,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          // Beside the button: the map may have scrolled out of sight.
          if (problem != null) ...<Widget>[
            const SizedBox(height: SSpacing.md),
            Semantics(
              liveRegion: true,
              child: Text(
                problem,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          ],
          const SizedBox(height: SSpacing.lg),
          SButton(
            key: const ValueKey<String>('meet.publish'),
            label: l10n.meetFormPublish,
            loading: _busy,
            onPressed: ready ? _publish : null,
          ),
        ],
      ),
    );
  }
}
