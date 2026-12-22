import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/address_lookup.dart';
import '../../app/device_location.dart';
import '../../app/error_l10n.dart';
import '../../app/maps.dart';
import '../../app/providers.dart';
import '../../app/router.dart';

/// The home address, right after sign in and from the profile (owner brief
/// 2026-12-01). The position comes from the device and the address from
/// Google's geocoder; the customer always sees it and can correct it before
/// it is saved. A location cannot sign anybody in, so nothing here gates the
/// app: "Not now" and a refused permission both lead on, to the screen the
/// question interrupted or home.
class AddressSetupPage extends ConsumerStatefulWidget {
  const AddressSetupPage({super.key, this.fromProfile = false, this.next});

  final bool fromProfile;

  /// The screen the question interrupted, to go on to once it is answered.
  final String? next;

  @override
  ConsumerState<AddressSetupPage> createState() => _AddressSetupPageState();
}

class _AddressSetupPageState extends ConsumerState<AddressSetupPage> {
  final TextEditingController _label = TextEditingController();

  /// Null until the person asks for their location or chooses to type.
  bool? _editing;
  bool _locating = false;
  bool _saving = false;
  bool _denied = false;
  bool _noStreet = false;

  /// The address the last lookup put in the field. Moving the pin replaces
  /// it while the field still says that; a typed address stays.
  String? _autoLabel;
  GeoPoint? _point;

  /// One key per save intent: kept on failure so a retry replays it,
  /// dropped when the address or the point changes.
  String? _saveKey;

  @override
  void initState() {
    super.initState();
    // From the profile with an address already saved: start from it.
    final home = ref.read(homePlaceProvider).value;
    if (widget.fromProfile && home != null) {
      _label.text = home.label;
      _point = home.point;
      _editing = true;
    }
  }

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _locate() async {
    setState(() {
      _locating = true;
      _denied = false;
      _noStreet = false;
    });
    final lookup = await lookUpMyAddress(
      ref.read(deviceLocationProvider),
      ref.read(placesRepositoryProvider),
      language: Localizations.localeOf(context).languageCode,
    );
    if (!mounted) return;
    setState(() {
      _locating = false;
      _editing = true;
      _saveKey = null;
      _denied = lookup.point == null;
      if (lookup.point != null) _point = lookup.point;
      if (lookup.label != null) {
        _label.text = lookup.label!;
        _autoLabel = lookup.label;
      } else if (lookup.point != null) {
        _noStreet = true;
      }
    });
  }

  void _finish() {
    ref.read(addressPromptSeenProvider.notifier).set(true);
    if (widget.fromProfile) {
      context.leave(AppRoutes.customerProfile);
    } else {
      ref.read(goOnProvider)(widget.next);
    }
  }

  Future<void> _save() async {
    final point = _point;
    final label = _label.text.trim();
    if (point == null || label.length < 2 || _saving) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _saving = true);
    _saveKey ??= newIdempotencyKey();
    try {
      await ref
          .read(placesRepositoryProvider)
          .setHomePlace(label, point, idempotencyKey: _saveKey!);
      ref.invalidate(homePlaceProvider);
      if (!mounted) return;
      showSToast(context, l10n.addressSaved);
      _finish();
    } on Object catch (error) {
      if (mounted) {
        showSToast(context, localizedError(l10n, error), isError: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final canSave =
        _point != null && _label.text.trim().length >= 2 && !_saving;

    return Scaffold(
      appBar: widget.fromProfile
          ? AppBar(title: Text(l10n.profileHomeAddress))
          : null,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(SSpacing.xl),
          children: <Widget>[
            if (!widget.fromProfile) const SizedBox(height: SSpacing.xl),
            Icon(
              Icons.home_work_outlined,
              size: 56,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: SSpacing.lg),
            Text(
              _editing == true ? l10n.addressConfirmTitle : l10n.addressTitle,
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: SSpacing.sm),
            Text(l10n.addressBody, style: muted),
            const SizedBox(height: SSpacing.xl),
            if (_editing != true) ...<Widget>[
              SButton(
                key: const ValueKey<String>('address.allow'),
                label: l10n.addressAllow,
                icon: Icons.my_location_rounded,
                loading: _locating,
                onPressed: _locating ? null : () => unawaited(_locate()),
              ),
              const SizedBox(height: SSpacing.sm),
              SButton(
                key: const ValueKey<String>('address.manual'),
                label: l10n.addressManual,
                variant: SButtonVariant.secondary,
                onPressed: _locating
                    ? null
                    : () => setState(() => _editing = true),
              ),
            ] else ...<Widget>[
              if (_denied) ...<Widget>[
                _Note(
                  key: const ValueKey<String>('address.denied'),
                  icon: Icons.location_disabled_outlined,
                  text: l10n.addressDenied,
                  action: TextButton(
                    onPressed: () => unawaited(
                      ref.read(deviceLocationProvider).openSettings(),
                    ),
                    child: Text(l10n.addressOpenSettings),
                  ),
                ),
                const SizedBox(height: SSpacing.md),
              ],
              if (_noStreet) ...<Widget>[
                _Note(
                  key: const ValueKey<String>('address.noStreet'),
                  icon: Icons.edit_location_alt_outlined,
                  text: l10n.addressNoStreet,
                ),
                const SizedBox(height: SSpacing.md),
              ],
              TextField(
                key: const ValueKey<String>('address.label'),
                controller: _label,
                textCapitalization: TextCapitalization.words,
                maxLength: 200,
                onChanged: (_) => setState(() => _saveKey = null),
                decoration: InputDecoration(
                  labelText: l10n.addressFieldLabel,
                  hintText: l10n.addressFieldHint,
                  prefixIcon: const Icon(Icons.place_outlined),
                  counterText: '',
                ),
              ),
              const SizedBox(height: SSpacing.md),
              // The pin to check or move. Without a maps key this is the
              // location card, whose button fills the point in too.
              PickupMap(
                point: _point,
                onChanged: (GeoPoint p) => setState(() {
                  _point = p;
                  _saveKey = null;
                }),
                onAddress: (String found) => setState(() {
                  final current = _label.text.trim();
                  if (current.isEmpty || current == _autoLabel) {
                    _label.text = found;
                    _autoLabel = found;
                    _saveKey = null;
                  }
                  _denied = false;
                  _noStreet = false;
                }),
              ),
              const SizedBox(height: SSpacing.xl),
              SButton(
                key: const ValueKey<String>('address.save'),
                label: l10n.addressSave,
                loading: _saving,
                onPressed: canSave ? () => unawaited(_save()) : null,
              ),
            ],
            const SizedBox(height: SSpacing.sm),
            SButton(
              key: const ValueKey<String>('address.skip'),
              label: l10n.addressSkip,
              variant: SButtonVariant.ghost,
              onPressed: _saving ? null : _finish,
            ),
          ],
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text, this.action, super.key});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SGlass(
      padding: const EdgeInsets.all(SSpacing.md),
      child: Row(
        children: <Widget>[
          Icon(icon, color: theme.colorScheme.primary),
          const SizedBox(width: SSpacing.md),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
          ?action,
        ],
      ),
    );
  }
}
