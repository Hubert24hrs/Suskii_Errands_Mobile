import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/maps.dart';
import '../../app/providers.dart';
import '../../app/router.dart';

/// The home address, right after sign in and from the profile (owner briefs
/// 2026-12-01 and 2026-12-22). The page opens on the map: the pin goes where
/// the person says, by searching for the address, by their own position or by
/// moving the map, and the address there is theirs to correct before it is
/// saved. Nothing here gates the app: "Not now" leads on, to the screen the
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
  bool _saving = false;

  /// No street address was found where the pin is, so it is for the person
  /// to type.
  bool _noStreet = false;

  /// The address the last lookup put in the field, or the saved one it
  /// started from. Moving the pin replaces it while the field still says
  /// that; a typed address stays.
  String? _autoLabel;

  /// The address of the spot the pin is on, when the map has one. The field
  /// may say something else: what is typed stays.
  String? _pinAddress;

  /// The address of the spot the pin has moved to, or the place searched for,
  /// is still on its way.
  bool _waiting = false;

  /// Where the pin is, once somebody has put it anywhere: the map's opening
  /// view is not a choice, and there is nothing to save until there is one.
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
      _autoLabel = home.label;
      _pinAddress = home.label;
      _point = home.point;
    }
  }

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  /// Puts an address the map found into the field.
  void _fill(String address) => setState(() {
    _label.text = address;
    _autoLabel = address;
    _pinAddress = streetAddress(address);
    _saveKey = null;
    _noStreet = false;
  });

  /// Where the pin is while the field names another place: somebody at work
  /// types their home over it, or has moved house and changes the words
  /// alone. Every errand from home starts at the pin, so they are told, or
  /// told to check it where the map has no address for it.
  String? _pinNotice(AppLocalizations l10n, String typed) {
    if (typed.isEmpty || typed == _autoLabel || _waiting) return null;
    final at = _pinAddress;
    if (at == null) return l10n.addressPinCheck;
    return typed.contains(at.trim()) ? null : l10n.addressPinIsAt(at);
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
    final typed = _label.text.trim();
    final canSave =
        _point != null && typed.length >= 2 && !_saving && !_waiting;

    return Scaffold(
      appBar: widget.fromProfile
          ? AppBar(title: Text(l10n.profileHomeAddress))
          : null,
      body: SafeArea(
        // Not a ListView: a short form, built whole, so the map keeps its
        // place while the page scrolls.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(SSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(l10n.addressTitle, style: theme.textTheme.headlineSmall),
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.addressBody,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SSpacing.lg),
              PickupMap(
                point: _point,
                showSearch: true,
                onChanged: (GeoPoint p) => setState(() {
                  _point = p;
                  _saveKey = null;
                }),
                // Searched for by name, so it is the address now, whatever
                // the field said about the last pin.
                onFound: _fill,
                onAddress: (String found) {
                  final current = _label.text.trim();
                  if (current.isEmpty || current == _autoLabel) {
                    _fill(found);
                  } else {
                    setState(() {
                      _pinAddress = streetAddress(found);
                      _autoLabel = null;
                      _noStreet = false;
                    });
                  }
                },
                onWaiting: (bool waiting) {
                  if (mounted) setState(() => _waiting = waiting);
                },
                onNoAddress: (bool left) {
                  if (!mounted) return;
                  setState(() {
                    // Still the address of the spot before.
                    if (left) {
                      _pinAddress = null;
                      if (_label.text.trim() == _autoLabel) _label.clear();
                      _autoLabel = null;
                    }
                    _noStreet = true;
                  });
                },
              ),
              if (_point != null) ...<Widget>[
                const SizedBox(height: SSpacing.lg),
                TextField(
                  key: const ValueKey<String>('address.label'),
                  controller: _label,
                  textCapitalization: TextCapitalization.words,
                  maxLength: 200,
                  onChanged: (_) => setState(() => _saveKey = null),
                  decoration: InputDecoration(
                    labelText: l10n.addressFieldLabel,
                    hintText: l10n.addressFieldHint,
                    helperText: _noStreet && typed.isEmpty
                        ? l10n.addressNoStreet
                        : null,
                    helperMaxLines: 3,
                    prefixIcon: const Icon(Icons.place_outlined),
                    counterText: '',
                  ),
                ),
                if (_pinNotice(l10n, typed)
                    case final String notice) ...<Widget>[
                  const SizedBox(height: SSpacing.xs),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      notice,
                      key: const ValueKey<String>('address.pinNotice'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      // Always in reach: the map takes most of a small screen.
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: SSpacing.xl,
            vertical: SSpacing.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SButton(
                key: const ValueKey<String>('address.save'),
                label: l10n.addressSave,
                loading: _saving,
                onPressed: canSave ? () => unawaited(_save()) : null,
              ),
              TextButton(
                key: const ValueKey<String>('address.skip'),
                onPressed: _saving ? null : _finish,
                child: Text(l10n.addressSkip),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
