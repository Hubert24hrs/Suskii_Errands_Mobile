import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/country_follow.dart';
import '../../app/device_country.dart';
import '../../app/error_l10n.dart';
import '../../app/feature_switches.dart';
import '../../app/idempotency_keys.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../account/friend_code.dart';

/// The account's own phone number (OD-79, owner 2026-12-21), typed by the
/// person and required of every account. Only Suskii's safety and support
/// team uses it; nobody signs in with it, and confirming it by a texted code
/// comes later.
///
/// After sign up, and at the next launch of an account without one, the
/// router holds every screen behind this page, so signing out is the only
/// other way on. The code of whoever invited them can be added here too; it
/// is optional, and the number is saved whatever becomes of it. From Settings
/// it changes the number.
class ContactPhonePage extends ConsumerStatefulWidget {
  const ContactPhonePage({super.key, this.fromSettings = false, this.next});

  final bool fromSettings;

  /// The screen the question interrupted, to go on to once it is answered.
  final String? next;

  @override
  ConsumerState<ContactPhonePage> createState() => _ContactPhonePageState();
}

class _ContactPhonePageState extends ConsumerState<ContactPhonePage> {
  final TextEditingController _number = TextEditingController();
  late final List<SDialCode> _codes;
  late SDialCode _code;
  String? _error;
  bool _saving = false;

  /// One key per number, held here rather than app-wide: kept on failure so
  /// a retry of the same number replays it, replaced when the number
  /// changes, and dropped once saved. A key left behind for a number whose
  /// answer was lost would otherwise come back with that number later, and
  /// the server would replay its old answer instead of saving anything.
  String? _saveKey;
  String? _saveKeyFor;

  final TextEditingController _friendCode = TextEditingController();
  String? _friendCodeError;

  /// The number already saved here, so another try with a friend's code does
  /// not save it a second time.
  String? _saved;

  @override
  void initState() {
    super.initState();
    _codes = <SDialCode>[
      for (final MapEntry(:key, :value) in countryDialCodes.entries)
        SDialCode(countryCode: key, dialCode: '+$value'),
    ];
    // Somebody whose country is not open signs up in one that is, with the
    // number they have.
    final here = ref.read(deviceCountryProvider);
    final open = ref.read(bootstrapProvider).value?.openCountries;
    final country =
        widget.fromSettings ||
            here == null ||
            open == null ||
            open.contains(here)
        ? accountCountryCode(ref)
        : here;
    _code = _codes.firstWhere(
      (SDialCode c) => c.countryCode == country,
      orElse: () => _codes.first,
    );
  }

  @override
  void dispose() {
    _number.dispose();
    _friendCode.dispose();
    super.dispose();
  }

  /// The signed-in user as the router reads it.
  AppUser? _signedInUser() =>
      ref.read(authStateProvider).value?.user ??
      ref.read(bootstrapProvider).value?.user;

  Future<void> _save({bool withoutCode = false}) async {
    if (_saving) return;
    final l10n = AppLocalizations.of(context);
    final e164 = mobileNumberToE164(_number.text, dialCode: _code.dialCode);
    if (e164 == null) {
      setState(() => _error = l10n.contactPhoneInvalid);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
      _friendCodeError = null;
    });
    try {
      if (_saved != e164) {
        if (_saveKey == null || _saveKeyFor != e164) {
          _saveKey = newIdempotencyKey();
          _saveKeyFor = e164;
        }
        await ref
            .read(userRepositoryProvider)
            .setContactPhone(e164, idempotencyKey: _saveKey!);
        _saveKey = null;
        _saveKeyFor = null;
        _saved = e164;
        ref.invalidate(contactPhoneProvider);
        if (!mounted) return;
      }
      if (widget.fromSettings) showSToast(context, l10n.settingsSaved);
      // A changed number: only the masked read above is out of date. Telling
      // the router anything here would make it read the location again, and
      // a read that lands before the pop is reported puts this page back.
      if (widget.fromSettings && (_signedInUser()?.hasContactPhone ?? false)) {
        context.leave(AppRoutes.customerSettings);
        return;
      }
      if (!withoutCode && _friendCode.text.trim().isNotEmpty) {
        final problem = await claimFriendCode(ref, l10n, _friendCode.text);
        if (!mounted) return;
        if (problem != null) {
          setState(() => _friendCodeError = problem);
          return;
        }
      }
      ref.read(contactPhoneAnsweredProvider.notifier).set(true);
      ref
        ..invalidate(authStateProvider)
        ..invalidate(bootstrapProvider);
      ref.read(goOnProvider)(
        widget.fromSettings ? AppRoutes.customerSettings : widget.next,
      );
    } on Object catch (error) {
      if (!mounted) return;
      if (error is AppError && error.code == ErrorCodes.invalidArgument) {
        setState(() => _error = l10n.contactPhoneInvalid);
      } else {
        showSToast(context, localizedError(l10n, error), isError: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _signOut() async {
    // Keys belong to a session: the next person on this handset must not
    // inherit one.
    ref.read(idempotencyKeysProvider).clear();
    try {
      await ref.read(authRepositoryProvider).signOut();
    } on Object catch (error) {
      if (mounted) {
        showSToast(
          context,
          localizedError(AppLocalizations.of(context), error),
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final asksFriendCode =
        !widget.fromSettings &&
        (ref.watch(bootstrapProvider).value?.referralsOn ?? false);
    return Scaffold(
      appBar: widget.fromSettings
          ? AppBar(title: Text(l10n.settingsPhoneNumber))
          : null,
      body: SafeArea(
        // Not a ListView: a short form, built whole, so the button is there
        // to scroll to at any text size.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(SSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (!widget.fromSettings) const SizedBox(height: SSpacing.xl),
              Icon(
                Icons.phone_iphone_rounded,
                size: 56,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: SSpacing.lg),
              Text(
                l10n.contactPhoneTitle,
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: SSpacing.sm),
              Text(l10n.contactPhoneBody, style: muted),
              const SizedBox(height: SSpacing.sm),
              Text(l10n.contactPhoneSignInNote, style: muted),
              const SizedBox(height: SSpacing.xl),
              SPhoneField(
                fieldKey: const ValueKey<String>('phone.number'),
                label: l10n.contactPhoneFieldLabel,
                codes: _codes,
                selectedCode: _code,
                onCodeChanged: (SDialCode code) => setState(() {
                  _code = code;
                  _error = null;
                }),
                controller: _number,
                errorText: _error,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                onSubmitted: (_) => unawaited(_save()),
              ),
              if (asksFriendCode) ...<Widget>[
                const SizedBox(height: SSpacing.lg),
                FriendCodeField(
                  fieldKey: const ValueKey<String>('phone.friendCode'),
                  controller: _friendCode,
                  label: l10n.referralCodeOptional,
                  helper: l10n.referralCodeHelper,
                  error: _friendCodeError,
                  enabled: !_saving,
                  onChanged: () {
                    if (_friendCodeError != null) {
                      setState(() => _friendCodeError = null);
                    }
                  },
                  onSubmitted: () => unawaited(_save()),
                ),
              ],
              const SizedBox(height: SSpacing.xl),
              SButton(
                key: const ValueKey<String>('phone.save'),
                label: widget.fromSettings
                    ? l10n.actionSave
                    : l10n.contactPhoneSaveAndContinue,
                loading: _saving,
                onPressed: _saving ? null : () => unawaited(_save()),
              ),
              if (_friendCodeError != null) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                SButton(
                  key: const ValueKey<String>('phone.noFriendCode'),
                  label: l10n.referralCodeGoOn,
                  variant: SButtonVariant.secondary,
                  onPressed: _saving
                      ? null
                      : () => unawaited(_save(withoutCode: true)),
                ),
              ],
              if (!widget.fromSettings) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                SButton(
                  key: const ValueKey<String>('phone.signOut'),
                  label: l10n.profileSignOut,
                  variant: SButtonVariant.ghost,
                  onPressed: _saving ? null : () => unawaited(_signOut()),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
