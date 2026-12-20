import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'device_country.dart';
import 'error_l10n.dart';
import 'providers.dart';

/// The country's name, for the countries the app can place somebody in.
String countryDisplayName(AppLocalizations l10n, String code) =>
    switch (code.toUpperCase()) {
      'NG' => l10n.countryNg,
      'KE' => l10n.countryKe,
      'GH' => l10n.countryGh,
      'ZA' => l10n.countryZa,
      'UG' => l10n.countryUg,
      'RW' => l10n.countryRw,
      'CI' => l10n.countryCi,
      _ => code.toUpperCase(),
    };

/// Countries the person said "Not now" to in this run of the app, so a
/// traveller who wants to stay on their home country is asked once, not on
/// every resume.
final _declinedCountriesProvider = Provider<Set<String>>((ref) => <String>{});

/// Asks somebody whose phone is now in [detected] whether Suskii should move
/// with them, and moves the profile when they agree (`change_my_country`).
/// True when the country was changed.
Future<bool> offerCountrySwitch(
  BuildContext context,
  WidgetRef ref,
  String detected,
) async {
  final l10n = AppLocalizations.of(context);
  final name = countryDisplayName(l10n, detected);
  final go = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(l10n.countryFollowTitle(name)),
      content: Text(l10n.countryFollowBody(name)),
      actions: <Widget>[
        TextButton(
          key: const ValueKey<String>('country.follow.notNow'),
          onPressed: () => Navigator.of(d).pop(false),
          child: Text(l10n.countryFollowNotNow),
        ),
        FilledButton(
          key: const ValueKey<String>('country.follow.switch'),
          onPressed: () => Navigator.of(d).pop(true),
          child: Text(l10n.countryFollowSwitch(name)),
        ),
      ],
    ),
  );
  if (go != true) {
    ref.read(_declinedCountriesProvider).add(detected);
    return false;
  }
  final from = ref.read(bootstrapProvider).value?.user?.countryCode;
  try {
    await ref
        .read(userRepositoryProvider)
        .changeCountry(detected, idempotencyKey: newIdempotencyKey());
  } on Object catch (error) {
    final blocked =
        error is AppError && error.code == ErrorCodes.countryChangeBlocked;
    // The refusal stands until an errand ends or the person is out of their
    // business, so the question is not put again on every return to the app
    // in this run.
    if (blocked) ref.read(_declinedCountriesProvider).add(detected);
    if (context.mounted) {
      showSToast(
        context,
        blocked ? l10n.errCountryChangeBlocked : localizedError(l10n, error),
        isError: true,
      );
    }
    return false;
  }
  // Not offered straight back: a phone whose SIM and GPS disagree would
  // otherwise bounce between the two.
  if (from != null)
    ref.read(_declinedCountriesProvider).add(from.toUpperCase());
  // Prices, currency, services and Meet all hang off the bootstrap.
  ref.invalidate(bootstrapProvider);
  if (context.mounted) showSToast(context, l10n.countryFollowDone(name));
  return true;
}

/// Watches for the phone arriving in another country the app serves: when
/// the signed-in home first shows and whenever the app comes back to the
/// foreground, the device's country (network, SIM, time zone) is compared
/// with the profile's.
///
/// It sits inside the tab shell rather than around the app: a dialog raised
/// during start-up sat on the splash page, went with it when the router moved
/// on to home, and its future never completed, so no check ever ran again
/// (found on a phone, build 33).
class CountryFollower extends ConsumerStatefulWidget {
  const CountryFollower({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<CountryFollower> createState() => _CountryFollowerState();
}

class _CountryFollowerState extends ConsumerState<CountryFollower>
    with WidgetsBindingObserver {
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(bootstrapProvider, (previous, next) {
      final before = previous?.value?.user?.countryCode;
      final now = next.value?.user?.countryCode;
      if (now != null && before != null && now != before) unawaited(_check());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_check());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check());
  }

  Future<void> _check() async {
    if (_checking) return;
    final profileCountry = ref.read(bootstrapProvider).value?.user?.countryCode;
    if (profileCountry == null || profileCountry.isEmpty) return;
    _checking = true;
    try {
      final detected = await detectDeviceCountry();
      if (detected == null ||
          detected == profileCountry.toUpperCase() ||
          ref.read(_declinedCountriesProvider).contains(detected)) {
        return;
      }
      if (!mounted) return;
      await offerCountrySwitch(context, ref, detected);
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
