import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/gestures.dart';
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

/// The way into Meet (design §6.3 item 1, §8.1): what it is, the date of
/// birth (asked once, and it can't be changed) and Continue, with one line
/// saying that joining is agreeing to the terms and guidelines (owner,
/// 2026-12-22: a sentence, not a page of them). Somebody under 18 is told so
/// gently; any other refusal gives no reason. An account that is already in
/// but whose guidelines changed is asked in the same shape as joining.
/// Illustration only, never photos of people.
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
    } else if (state.eligibility == MeetEligibility.refused) {
      body = const _NotYet();
    } else if (state.eligibility == MeetEligibility.unavailable) {
      body = const _Unavailable();
    } else if (state.eligibility == MeetEligibility.eligible) {
      body = _Guidelines(guidelines: state.guidelines);
    } else {
      body = _CheckIn(guidelines: state.guidelines);
    }
    return Scaffold(
      backgroundColor: context.meetPageColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        leading: IconButton(
          key: const ValueKey<String>('meet.gate.close'),
          // Not "Back to Errands": somebody under 18 is here too, and errands
          // are for adults as well.
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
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
  bool _busy = false;

  /// How old somebody born on [date] is today. Shown so a wrong year is
  /// noticed before it is sent; the server decides.
  static int _ageOn(DateTime date) {
    final today = clock.now();
    final hadBirthday =
        today.month > date.month ||
        (today.month == date.month && today.day >= date.day);
    return today.year - date.year - (hadBirthday ? 0 : 1);
  }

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
      MeetIntents.checkIn(date),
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
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: SSpacing.md,
          runSpacing: SSpacing.sm,
          children: <Widget>[
            OutlinedButton.icon(
              key: const ValueKey<String>('meet.gate.dob'),
              onPressed: _pickDate,
              icon: const Icon(Icons.cake_outlined),
              label: Text(
                date == null
                    ? l10n.meetGateDob
                    : MaterialLocalizations.of(context).formatFullDate(date),
              ),
            ),
            if (date != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  l10n.meetGateAge(_ageOn(date)),
                  key: const ValueKey<String>('meet.gate.age'),
                  style: theme.textTheme.titleMedium,
                ),
              ),
          ],
        ),
        const SizedBox(height: SSpacing.md),
        Text(
          l10n.meetGateDobNote,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: SSpacing.xl),
        SButton(
          key: const ValueKey<String>('meet.gate.continue'),
          label: l10n.actionContinue,
          loading: _busy,
          onPressed: date != null ? _submit : null,
        ),
        const SizedBox(height: SSpacing.md),
        _TermsLine(
          prefix: l10n.meetGateTermsPrefix,
          url: widget.guidelines?.url,
        ),
      ],
    );
  }
}

/// "By joining you agree to the Suskii Meet terms and community
/// guidelines.", its second half a link. The page opens in the browser, as
/// every legal link in the app does, so this page keeps what was chosen.
class _TermsLine extends StatefulWidget {
  const _TermsLine({required this.prefix, required this.url});

  final String prefix;
  final String? url;

  @override
  State<_TermsLine> createState() => _TermsLineState();
}

class _TermsLineState extends State<_TermsLine> {
  late final TapGestureRecognizer _open = TapGestureRecognizer()
    ..onTap = () {
      final url = widget.url;
      if (url != null) unawaited(openExternalUrl(url));
    };

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final base = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final linked = widget.url != null;
    return Text.rich(
      key: const ValueKey<String>('meet.gate.terms'),
      TextSpan(
        style: base,
        children: <InlineSpan>[
          TextSpan(text: '${widget.prefix} '),
          TextSpan(
            text: l10n.meetGateTermsLink,
            style: !linked
                ? null
                : base?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.underline,
                  ),
            recognizer: linked ? _open : null,
          ),
          const TextSpan(text: '.'),
        ],
      ),
      textAlign: TextAlign.center,
    );
  }
}

/// Already in, but the guidelines changed: agree to the new version, asked
/// the same way as joining.
class _Guidelines extends ConsumerStatefulWidget {
  const _Guidelines({required this.guidelines});

  final MeetGuidelines? guidelines;

  @override
  ConsumerState<_Guidelines> createState() => _GuidelinesState();
}

class _GuidelinesState extends ConsumerState<_Guidelines> {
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
        const SizedBox(height: SSpacing.xxl),
        SButton(
          key: const ValueKey<String>('meet.gate.continue'),
          label: l10n.actionContinue,
          loading: _busy,
          onPressed: _submit,
        ),
        const SizedBox(height: SSpacing.md),
        _TermsLine(
          prefix: l10n.meetGuidelinesTermsPrefix,
          url: widget.guidelines?.url,
        ),
      ],
    );
  }
}

/// Under 18 (owner, 2026-12-22): a gentle note, not a punishment. The server
/// answers this for 30 days and then lets the account try again, so nothing
/// here says never, and a mistyped year has support to go to.
class _NotYet extends ConsumerWidget {
  const _NotYet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      key: const ValueKey<String>('meet.gate.refused'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(SSpacing.xl),
        child: Column(
          children: <Widget>[
            // Quiet colours: in the brand's red it would read as a ban.
            CircleAvatar(
              radius: 36,
              backgroundColor: scheme.surfaceContainerHighest,
              foregroundColor: scheme.onSurfaceVariant,
              child: const Icon(Icons.cake_outlined, size: 34),
            ),
            const SizedBox(height: SSpacing.lg),
            Text(
              l10n.meetNotYetTitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: SSpacing.sm),
            Text(
              l10n.meetNotYetBody,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SSpacing.xl),
            SButton(
              key: const ValueKey<String>('meet.gate.back'),
              label: l10n.meetNotYetBack,
              variant: SButtonVariant.secondary,
              expand: false,
              onPressed: () => context.go(meetErrandsHome(ref)),
            ),
            const SizedBox(height: SSpacing.sm),
            TextButton(
              key: const ValueKey<String>('meet.gate.support'),
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurfaceVariant,
              ),
              onPressed: () => context.push(AppRoutes.customerSupport),
              child: Text(
                l10n.meetNotYetSupport,
                textAlign: TextAlign.center,
                style: const TextStyle(decoration: TextDecoration.underline),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Every other refusal, in the same neutral words whatever the reason.
class _Unavailable extends StatelessWidget {
  const _Unavailable();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SEmptyState(
      key: const ValueKey<String>('meet.gate.unavailable'),
      icon: Icons.do_not_disturb_on_outlined,
      title: l10n.meetGateRefusedTitle,
      message: l10n.meetGateRefusedBody,
      actionLabel: l10n.meetContactSupport,
      onAction: () => context.push(AppRoutes.customerSupport),
    );
  }
}
