import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/external_links.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../shell/meet_shell.dart';

/// The way into Meet (design §6.3 item 1, §8.1): what it is, adults only
/// (the date of birth is asked once and can't be changed), and the
/// guidelines. A refusal is a calm final screen with no retry. An account
/// that is already in but whose guidelines changed sees only the
/// guidelines. Illustration only, never photos of people.
class MeetGatePage extends ConsumerWidget {
  const MeetGatePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(meetAccessProvider);
    final state = access.value;
    final Widget body;
    if (state == null) {
      body = MeetAsync<MeetState>(
        value: access,
        onRetry: () => ref.invalidate(meetAccessProvider),
        data: (_) => const SizedBox.shrink(),
      );
    } else if (state.eligibility == MeetEligibility.refused ||
        state.eligibility == MeetEligibility.unavailable) {
      body = const _Refused();
    } else if (state.eligibility == MeetEligibility.eligible) {
      body = _Guidelines(guidelines: state.guidelines);
    } else {
      body = _CheckIn(guidelines: state.guidelines);
    }
    return Scaffold(
      backgroundColor: context.meetColors.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        leading: IconButton(
          key: const ValueKey<String>('meet.gate.close'),
          tooltip: AppLocalizations.of(context).meetBackToErrands,
          icon: const Icon(Icons.close_rounded),
          onPressed: () => context.go(meetErrandsHome(ref)),
        ),
      ),
      body: SafeArea(child: body),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Center(
      child: Container(
        width: 112,
        height: 112,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(colors: m.loveGradient),
        ),
        child: Icon(icon, size: 56, color: m.onLove),
      ),
    );
  }
}

class _CheckIn extends ConsumerStatefulWidget {
  const _CheckIn({required this.guidelines});

  final MeetGuidelines? guidelines;

  @override
  ConsumerState<_CheckIn> createState() => _CheckInState();
}

class _CheckInState extends ConsumerState<_CheckIn> {
  DateTime? _birthDate;
  bool _adult = false;
  bool _accept = false;
  bool _busy = false;

  Future<void> _pickDate() async {
    final now = clock.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _birthDate ?? DateTime(now.year - 25),
      firstDate: DateTime(now.year - 100),
      lastDate: now,
      initialEntryMode: DatePickerEntryMode.calendarOnly,
      initialDatePickerMode: DatePickerMode.year,
    );
    if (picked != null && mounted) setState(() => _birthDate = picked);
  }

  Future<void> _submit() async {
    final date = _birthDate;
    final version = widget.guidelines?.requiredVersion;
    if (date == null || version == null) return;
    setState(() => _busy = true);
    final result = await runMeetIntent<MeetCheckInResult>(
      context,
      ref,
      MeetIntents.checkIn,
      (key) => ref
          .read(meetAccessRepositoryProvider)
          .checkIn(
            birthDate: date,
            guidelinesVersion: version,
            idempotencyKey: key,
          ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    // Eligible or not, the server's answer is in the state; the router
    // moves on (or this page shows the refusal).
    if (result != null) ref.invalidate(meetAccessProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final date = _birthDate;
    final url = widget.guidelines?.url;
    return ListView(
      padding: const EdgeInsets.all(SSpacing.gutter),
      children: <Widget>[
        const _Hero(icon: Icons.favorite_rounded),
        const SizedBox(height: SSpacing.xl),
        Text(
          l10n.meetGateTitle,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall,
        ),
        const SizedBox(height: SSpacing.sm),
        Text(l10n.meetGateIntro, textAlign: TextAlign.center),
        const SizedBox(height: SSpacing.xxl),
        Text(l10n.meetGateAdultsTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        OutlinedButton.icon(
          key: const ValueKey<String>('meet.gate.dob'),
          onPressed: _pickDate,
          icon: const Icon(Icons.cake_outlined),
          label: Text(
            date == null
                ? l10n.meetGateDob
                : MaterialLocalizations.of(context).formatMediumDate(date),
          ),
        ),
        const SizedBox(height: SSpacing.xs),
        Text(l10n.meetGateDobNote, style: theme.textTheme.bodySmall),
        CheckboxListTile(
          key: const ValueKey<String>('meet.gate.adult'),
          contentPadding: EdgeInsets.zero,
          value: _adult,
          onChanged: (v) => setState(() => _adult = v ?? false),
          title: Text(l10n.meetGateConfirmAge),
        ),
        const SizedBox(height: SSpacing.lg),
        Text(l10n.meetGateKind, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        Text(l10n.meetGateKindBody),
        if (url != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => openExternalUrl(url),
              child: Text(l10n.meetGuidelines),
            ),
          ),
        CheckboxListTile(
          key: const ValueKey<String>('meet.gate.accept'),
          contentPadding: EdgeInsets.zero,
          value: _accept,
          onChanged: (v) => setState(() => _accept = v ?? false),
          title: Text(l10n.meetGateAcceptGuidelines),
        ),
        const SizedBox(height: SSpacing.lg),
        SButton(
          key: const ValueKey<String>('meet.gate.continue'),
          label: l10n.actionContinue,
          loading: _busy,
          onPressed: date != null && _adult && _accept ? _submit : null,
        ),
      ],
    );
  }
}

/// Already in, but the guidelines changed: accept the new version.
class _Guidelines extends ConsumerStatefulWidget {
  const _Guidelines({required this.guidelines});

  final MeetGuidelines? guidelines;

  @override
  ConsumerState<_Guidelines> createState() => _GuidelinesState();
}

class _GuidelinesState extends ConsumerState<_Guidelines> {
  bool _accept = false;
  bool _busy = false;

  Future<void> _submit() async {
    final version = widget.guidelines?.requiredVersion;
    if (version == null) return;
    setState(() => _busy = true);
    final done = await runMeetIntent<bool>(
      context,
      ref,
      MeetIntents.acceptGuidelines,
      (key) async {
        await ref
            .read(meetAccessRepositoryProvider)
            .acceptGuidelines(version: version, idempotencyKey: key);
        return true;
      },
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (done == true) ref.invalidate(meetAccessProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final url = widget.guidelines?.url;
    return ListView(
      padding: const EdgeInsets.all(SSpacing.gutter),
      children: <Widget>[
        const _Hero(icon: Icons.handshake_outlined),
        const SizedBox(height: SSpacing.xl),
        Text(
          l10n.meetGuidelinesUpdated,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall,
        ),
        const SizedBox(height: SSpacing.md),
        Text(l10n.meetGateKindBody),
        if (url != null)
          TextButton(
            onPressed: () => openExternalUrl(url),
            child: Text(l10n.meetGuidelines),
          ),
        CheckboxListTile(
          key: const ValueKey<String>('meet.gate.accept'),
          contentPadding: EdgeInsets.zero,
          value: _accept,
          onChanged: (v) => setState(() => _accept = v ?? false),
          title: Text(l10n.meetGateAcceptGuidelines),
        ),
        SButton(
          key: const ValueKey<String>('meet.gate.continue'),
          label: l10n.actionContinue,
          loading: _busy,
          onPressed: _accept ? _submit : null,
        ),
      ],
    );
  }
}

class _Refused extends ConsumerWidget {
  const _Refused();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return SEmptyState(
      key: const ValueKey<String>('meet.gate.refused'),
      icon: Icons.do_not_disturb_on_outlined,
      title: l10n.meetGateRefusedTitle,
      message: l10n.meetGateRefusedBody,
      actionLabel: l10n.meetContactSupport,
      onAction: () => context.go(AppRoutes.customerSupport),
    );
  }
}
