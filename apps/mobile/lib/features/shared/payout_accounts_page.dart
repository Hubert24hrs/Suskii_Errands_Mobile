import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/providers.dart';
import '../../app/secure_screen.dart';

/// The country payouts are made in: the profile's, else the pack's.
String payoutCountryCode(WidgetRef ref) {
  final boot = ref.watch(bootstrapProvider).value;
  return (boot?.user?.countryCode ?? boot?.countryPack.countryCode ?? 'NG')
      .toUpperCase();
}

/// Where the signed-in person is paid (`/earnings/payout-accounts`, either
/// mode: providers are paid earnings, anybody can withdraw referral money).
/// Verification is the gateway's and arrives asynchronously, so while an
/// account is still being checked the list refreshes itself.
class PayoutAccountsPage extends ConsumerStatefulWidget {
  const PayoutAccountsPage({super.key});

  @override
  ConsumerState<PayoutAccountsPage> createState() => _PayoutAccountsPageState();
}

class _PayoutAccountsPageState extends ConsumerState<PayoutAccountsPage> {
  Timer? _poll;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual(payoutAccountsProvider, (
      _,
      AsyncValue<List<PayoutAccount>> next,
    ) {
      final list = next.value;
      if (list != null) _pollWhileChecking(list);
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _pollWhileChecking(List<PayoutAccount> accounts) {
    final checking = accounts.any(
      (PayoutAccount a) => a.status == PayoutAccountStatus.checking,
    );
    if (checking && _poll == null) {
      _poll = Timer.periodic(const Duration(seconds: 10), (_) {
        if (mounted) ref.invalidate(payoutAccountsProvider);
      });
    } else if (!checking) {
      _poll?.cancel();
      _poll = null;
    }
  }

  Future<void> _run(
    Future<void> Function() action, {
    required String done,
  }) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(payoutAccountsProvider);
      if (mounted) showSToast(context, done);
    } on Object catch (error) {
      if (mounted) {
        showSToast(
          context,
          localizedError(AppLocalizations.of(context), error),
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(PayoutAccount account) async {
    final l10n = AppLocalizations.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(l10n.payoutRemoveTitle),
        content: Text(l10n.payoutRemoveBody),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            key: const Key('payout-remove-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.payoutRemove),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _run(
      () =>
          ref.read(payoutAccountRepositoryProvider).archiveAccount(account.id),
      done: l10n.payoutRemoved,
    );
  }

  Future<void> _add() async {
    final added = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext context) => SecureScreen(
        child: AddPayoutAccountSheet(countryCode: payoutCountryCode(ref)),
      ),
    );
    if (added == true) ref.invalidate(payoutAccountsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final accounts = ref.watch(payoutAccountsProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.payoutAccountsTitle)),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(payoutAccountsProvider);
          await ref.read(payoutAccountsProvider.future);
        },
        child: accounts.when(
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
                onRetry: () => ref.invalidate(payoutAccountsProvider),
              ),
            ],
          ),
          data: (List<PayoutAccount> data) => ListView(
            padding: const EdgeInsets.all(SSpacing.lg),
            children: <Widget>[
              Text(
                l10n.payoutAccountsSubtitle,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: SSpacing.md),
              if (data.isEmpty)
                SEmptyState(
                  icon: Icons.account_balance_outlined,
                  title: l10n.payoutAccountsEmpty,
                  message: l10n.payoutAccountsEmptyBody,
                )
              else
                for (final PayoutAccount account in data)
                  _AccountCard(
                    account: account,
                    busy: _busy,
                    onMakeDefault: () => _run(
                      () => ref
                          .read(payoutAccountRepositoryProvider)
                          .setDefaultAccount(account.id),
                      done: l10n.payoutDefaultSet,
                    ),
                    onRemove: () => _remove(account),
                  ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(SSpacing.lg),
          child: SButton(
            key: const Key('payout-add'),
            label: l10n.payoutAccountsAdd,
            icon: Icons.add,
            onPressed: _busy ? null : _add,
          ),
        ),
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.account,
    required this.busy,
    required this.onMakeDefault,
    required this.onRemove,
  });

  final PayoutAccount account;
  final bool busy;
  final VoidCallback onMakeDefault;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = account.status;
    final (String label, Color bg, Color fg) = switch (status) {
      PayoutAccountStatus.checking => (
        l10n.payoutStatusChecking,
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
      PayoutAccountStatus.verified => (
        l10n.payoutStatusVerified,
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      PayoutAccountStatus.verifiedNameUnchecked => (
        l10n.payoutStatusNameUnchecked,
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
      ),
      PayoutAccountStatus.failed => (
        l10n.payoutStatusFailed,
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
    };
    final hint = switch (status) {
      PayoutAccountStatus.checking => l10n.payoutCheckingHint,
      PayoutAccountStatus.verifiedNameUnchecked => l10n.payoutNameUncheckedHint,
      PayoutAccountStatus.failed => l10n.payoutFailedHint,
      PayoutAccountStatus.verified => null,
    };

    Widget chip(String text, Color background, Color foreground) => Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SSpacing.sm,
        vertical: SSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(SSpacing.md),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(color: foreground),
      ),
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              account.rail == PayoutRail.mobileMoney
                  ? Icons.phone_android_outlined
                  : Icons.account_balance_outlined,
              color: scheme.primary,
            ),
            const SizedBox(width: SSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    account.institutionName ?? account.institutionCode,
                    style: theme.textTheme.titleSmall,
                  ),
                  if (account.accountMasked != null)
                    Text(
                      account.accountMasked!,
                      style: theme.textTheme.bodyMedium,
                    ),
                  Text(account.holderName, style: theme.textTheme.bodySmall),
                  const SizedBox(height: SSpacing.xs),
                  Wrap(
                    spacing: SSpacing.xs,
                    runSpacing: SSpacing.xs,
                    children: <Widget>[
                      if (account.isDefault)
                        chip(
                          l10n.payoutAccountDefault,
                          scheme.secondaryContainer,
                          scheme.onSecondaryContainer,
                        ),
                      chip(label, bg, fg),
                    ],
                  ),
                  if (hint != null) ...<Widget>[
                    const SizedBox(height: SSpacing.xs),
                    Text(hint, style: theme.textTheme.bodySmall),
                  ],
                ],
              ),
            ),
            PopupMenuButton<String>(
              key: Key('payout-menu-${account.id}'),
              enabled: !busy,
              onSelected: (String action) =>
                  action == 'default' ? onMakeDefault() : onRemove(),
              itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                if (!account.isDefault)
                  PopupMenuItem<String>(
                    value: 'default',
                    child: Text(l10n.payoutSetDefault),
                  ),
                PopupMenuItem<String>(
                  value: 'remove',
                  child: Text(l10n.payoutRemove),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The add-account form. Validation mirrors `add_payout_account` to spare a
/// round trip; the server stays authoritative and verifies the account with
/// the gateway after it is saved. Pops `true` once saved.
class AddPayoutAccountSheet extends ConsumerStatefulWidget {
  const AddPayoutAccountSheet({required this.countryCode, super.key});

  final String countryCode;

  @override
  ConsumerState<AddPayoutAccountSheet> createState() =>
      _AddPayoutAccountSheetState();
}

class _AddPayoutAccountSheetState extends ConsumerState<AddPayoutAccountSheet> {
  final TextEditingController _number = TextEditingController();
  final TextEditingController _holder = TextEditingController();
  PayoutRail? _rail;
  String? _institutionCode;
  bool _busy = false;
  String? _error;
  bool _submitted = false;

  /// One key per account being added. Any edit is a different intent, so it
  /// drops the key; a retry of the same details replays the first attempt.
  String? _addKey;

  @override
  void dispose() {
    _number.dispose();
    _holder.dispose();
    super.dispose();
  }

  void _changed() => setState(() {
    _addKey = null;
    _error = null;
  });

  Future<void> _submit(PayoutRail rail, PayoutInstitution? institution) async {
    setState(() => _submitted = true);
    final number = canonicalPayoutAccountNumber(
      countryCode: widget.countryCode,
      rail: rail,
      input: _number.text,
    );
    if (institution == null ||
        number == null ||
        !isValidPayoutHolderName(_holder.text)) {
      return;
    }
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _addKey ??= newIdempotencyKey();
      await ref
          .read(payoutAccountRepositoryProvider)
          .addAccount(
            NewPayoutAccount(
              rail: rail,
              institutionCode: institution.code,
              institutionName: institution.name,
              accountNumber: _number.text,
              holderName: _holder.text.trim(),
            ),
            idempotencyKey: _addKey!,
          );
      _addKey = null;
      if (mounted) {
        Navigator.of(context).pop(true);
        showSToast(context, l10n.payoutAdded);
      }
    } on Object catch (error) {
      if (mounted) {
        final code = error is AppError ? error.code : null;
        setState(
          () => _error = switch (code) {
            ErrorCodes.invalidArgument => l10n.payoutAddRejected,
            ErrorCodes.rateLimited => l10n.payoutAddLimit,
            _ => localizedError(l10n, error),
          },
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final institutions = ref.watch(
      payoutInstitutionsProvider(widget.countryCode),
    );

    Widget body(List<PayoutInstitution> all) {
      if (all.isEmpty) {
        return SEmptyState(
          icon: Icons.account_balance_outlined,
          title: l10n.payoutInstitutionsEmpty,
        );
      }
      final rails = <PayoutRail>{for (final i in all) i.rail};
      final rail = _rail != null && rails.contains(_rail)
          ? _rail!
          : all.first.rail;
      final options = all
          .where((PayoutInstitution i) => i.rail == rail)
          .toList();
      // Nobody's bank is guessed: the first in the list was saved for whoever
      // overlooked the box, and their money would have gone there. One choice
      // only is no guess.
      final institution =
          options.where((i) => i.code == _institutionCode).firstOrNull ??
          options.singleOrNull;
      final mobile = rail == PayoutRail.mobileMoney;
      final choose = mobile ? l10n.payoutChooseOperator : l10n.payoutChooseBank;
      final numberOk =
          canonicalPayoutAccountNumber(
            countryCode: widget.countryCode,
            rail: rail,
            input: _number.text,
          ) !=
          null;
      final holderOk = isValidPayoutHolderName(_holder.text);
      final numberHint = switch ((widget.countryCode, mobile)) {
        ('NG', false) => l10n.payoutAccountNumberHintNg,
        ('RW', true) => l10n.payoutMobileNumberHintRw,
        ('KE', true) => l10n.payoutMobileNumberHintKe,
        _ => null,
      };

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (rails.length > 1) ...<Widget>[
            Text(l10n.payoutRailLabel, style: theme.textTheme.labelLarge),
            const SizedBox(height: SSpacing.xs),
            SegmentedButton<PayoutRail>(
              segments: <ButtonSegment<PayoutRail>>[
                if (rails.contains(PayoutRail.mobileMoney))
                  ButtonSegment<PayoutRail>(
                    value: PayoutRail.mobileMoney,
                    label: Text(l10n.payoutRailMobileMoney),
                  ),
                if (rails.contains(PayoutRail.bank))
                  ButtonSegment<PayoutRail>(
                    value: PayoutRail.bank,
                    label: Text(l10n.payoutRailBank),
                  ),
              ],
              selected: <PayoutRail>{rail},
              onSelectionChanged: _busy
                  ? null
                  : (Set<PayoutRail> s) {
                      _rail = s.first;
                      _institutionCode = null;
                      _changed();
                    },
            ),
            const SizedBox(height: SSpacing.md),
          ],
          InputDecorator(
            decoration: InputDecoration(
              labelText: mobile
                  ? l10n.payoutInstitutionOperator
                  : l10n.payoutInstitutionBank,
              border: const OutlineInputBorder(),
              errorText: _submitted && institution == null ? choose : null,
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const Key('payout-institution'),
                value: institution?.code,
                hint: Text(choose, overflow: TextOverflow.ellipsis),
                isDense: true,
                isExpanded: true,
                items: <DropdownMenuItem<String>>[
                  for (final PayoutInstitution i in options)
                    DropdownMenuItem<String>(
                      value: i.code,
                      child: Text(i.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (String? code) {
                        _institutionCode = code;
                        _changed();
                      },
              ),
            ),
          ),
          const SizedBox(height: SSpacing.md),
          STextField(
            label: mobile
                ? l10n.payoutMobileNumberLabel
                : l10n.payoutAccountNumberLabel,
            hint: numberHint,
            controller: _number,
            keyboardType: TextInputType.phone,
            errorText: _submitted && !numberOk
                ? l10n.payoutAccountNumberInvalid
                : null,
            onChanged: (_) => _changed(),
          ),
          const SizedBox(height: SSpacing.md),
          STextField(
            label: l10n.payoutHolderNameLabel,
            controller: _holder,
            textInputAction: TextInputAction.done,
            errorText: _submitted && !holderOk
                ? l10n.payoutHolderNameInvalid
                : null,
            onChanged: (_) => _changed(),
          ),
          const SizedBox(height: SSpacing.lg),
          SInlineError(message: _error),
          SButton(
            key: const Key('payout-save'),
            label: l10n.payoutAddCta,
            loading: _busy,
            onPressed: _busy ? null : () => _submit(rail, institution),
          ),
        ],
      );
    }

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: SSpacing.lg,
          right: SSpacing.lg,
          bottom: MediaQuery.of(context).viewInsets.bottom + SSpacing.lg,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(l10n.payoutAddTitle, style: theme.textTheme.titleLarge),
              const SizedBox(height: SSpacing.md),
              institutions.when(
                loading: () => const SSkeletonListTile(),
                error: (Object error, _) => SErrorState(
                  title: l10n.stateErrorGeneric,
                  message: localizedError(l10n, error),
                  retryLabel: l10n.actionRetry,
                  onRetry: () => ref.invalidate(
                    payoutInstitutionsProvider(widget.countryCode),
                  ),
                ),
                data: body,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
