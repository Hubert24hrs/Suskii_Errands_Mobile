import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'device_country.dart';
import 'error_l10n.dart';
import 'idempotency_keys.dart';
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

/// The signed-in account's country, for the calling code its numbers start
/// with; the one the app is showing when the account has none.
String accountCountryCode(WidgetRef ref) {
  final boot = ref.read(bootstrapProvider).value;
  final user = ref.read(authStateProvider).value?.user ?? boot?.user;
  final own = user?.countryCode ?? '';
  return (own.isNotEmpty
          ? own
          : boot?.countryPack.countryCode ?? fallbackCountryCode)
      .toUpperCase();
}

/// Countries not to offer the signed-in account again, so a question it has
/// answered, or a switch the server refused it, is not put on every return to
/// the app. Each entry holds for as long as the app runs, or until a time.
class CountrySwitchMemory {
  CountrySwitchMemory({DateTime Function()? now}) : _now = now ?? _clockNow;

  /// How long a refusal whose cause can end (an errand in progress, a
  /// business) keeps the question away.
  static const Duration blockedFor = Duration(hours: 6);

  static DateTime _clockNow() => clock.now();

  final DateTime Function() _now;

  /// Country code to the end of its hold; null holds while the app runs.
  final Map<String, DateTime?> _until = <String, DateTime?>{};

  /// "Not now", a country the server has not opened, or the country just
  /// left: nothing in this run of the app changes the answer.
  void holdWhileRunning(String country) => _until[country.toUpperCase()] = null;

  /// `ERR_COUNTRY_CHANGE_BLOCKED`: asked again after [blockedFor].
  void holdWhileBlocked(String country) =>
      _until[country.toUpperCase()] = _now().add(blockedFor);

  bool isHeld(String country) {
    final code = country.toUpperCase();
    if (!_until.containsKey(code)) return false;
    final until = _until[code];
    if (until == null || _now().isBefore(until)) return true;
    _until.remove(code);
    return false;
  }
}

/// The signed-in account's [CountrySwitchMemory]. A refusal is a fact about
/// one account and "Not now" one person's answer, so it starts empty when
/// somebody signs out or another account signs in.
final countrySwitchMemoryProvider = Provider<CountrySwitchMemory>((ref) {
  ref.watch(sessionUserIdProvider);
  return CountrySwitchMemory();
});

/// How [offerCountrySwitch] ended.
enum CountrySwitch {
  /// The profile is now in the new country.
  switched,

  /// The person chose "Not now".
  declined,

  /// The server refused or could not be reached, and the reason is on screen.
  failed,
}

/// Asks somebody whose phone is now in [detected] whether Suskii should move
/// with them, and moves the profile when they agree (`change_my_country`).
/// Ask only about a country Suskii is open in: the server refuses any other,
/// so the answer "yes" would end in an error.
Future<CountrySwitch> offerCountrySwitch(
  BuildContext context,
  WidgetRef ref,
  String detected,
) async {
  final l10n = AppLocalizations.of(context);
  final memory = ref.read(countrySwitchMemoryProvider);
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
    memory.holdWhileRunning(detected);
    return CountrySwitch.declined;
  }
  final from = ref.read(bootstrapProvider).value?.user?.countryCode;
  try {
    await ref
        .read(userRepositoryProvider)
        .changeCountry(detected, idempotencyKey: newIdempotencyKey());
  } on Object catch (error) {
    // Either refusal would be the answer again on the next return to the
    // app. An errand ends and a business can let somebody go, so that one is
    // asked again later; a country opens only when an admin opens it.
    // Anything else, such as no network, may pass, and is asked again.
    final code = error is AppError ? error.code : null;
    if (code == ErrorCodes.countryChangeBlocked) {
      memory.holdWhileBlocked(detected);
    } else if (code == ErrorCodes.countryDisabled) {
      memory.holdWhileRunning(detected);
    }
    if (context.mounted) {
      showSToast(context, localizedError(l10n, error), isError: true);
    }
    return CountrySwitch.failed;
  }
  // Not offered straight back: a phone whose SIM and GPS disagree would
  // otherwise bounce between the two.
  if (from != null) memory.holdWhileRunning(from);
  // Prices, currency, services and Meet all hang off the bootstrap.
  ref.invalidate(bootstrapProvider);
  if (context.mounted) showSToast(context, l10n.countryFollowDone(name));
  return CountrySwitch.switched;
}

/// Gives an account that has no country the one the app is showing.
///
/// Google and Apple name no country, so a second call straight after the sign
/// in sets it. When that one was lost nothing made it again, and without a
/// country an errand cannot be posted and Meet cannot be joined (S8). Not
/// before the person has said what they use Suskii for: until then that call
/// may still be on its way. When this one is lost too, the next start or
/// return to the app makes it again. Nothing is shown, because nobody chooses
/// a country.
class FirstCountryScope extends ConsumerStatefulWidget {
  const FirstCountryScope({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<FirstCountryScope> createState() => _FirstCountryScopeState();
}

class _FirstCountryScopeState extends ConsumerState<FirstCountryScope> {
  late final AppLifecycleListener _lifecycle;
  bool _saving = false;
  String? _savedFor;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(_save()));
    ref.listenManual(
      bootstrapProvider,
      (_, _) => unawaited(_save()),
      fireImmediately: true,
    );
  }

  Future<void> _save() async {
    final boot = ref.read(bootstrapProvider).value;
    final me = boot?.user;
    if (boot == null || me == null || _saving || me.id == _savedFor) return;
    if (me.countryCode.isNotEmpty || !me.roleSelected) return;
    _saving = true;
    // As at sign up: the country the server serves for this device.
    final country = boot.countryPack.countryCode;
    final keys = ref.read(idempotencyKeysProvider);
    final intent = 'country.first:${me.id}:$country';
    try {
      await ref
          .read(userRepositoryProvider)
          .changeCountry(country, idempotencyKey: keys.forIntent(intent));
      keys.done(intent);
      _savedFor = me.id;
      if (mounted) ref.invalidate(bootstrapProvider);
    } on Object {
      return;
    } finally {
      _saving = false;
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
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
    final boot = ref.read(bootstrapProvider).value;
    final profileCountry = boot?.user?.countryCode;
    if (boot == null || profileCountry == null || profileCountry.isEmpty) {
      return;
    }
    _checking = true;
    try {
      final detected = await detectDeviceCountry();
      if (!mounted ||
          detected == null ||
          detected == profileCountry.toUpperCase() ||
          ref.read(countrySwitchMemoryProvider).isHeld(detected)) {
        return;
      }
      // Not remembered as answered, so it is offered once Suskii opens there.
      final open = boot.openCountries;
      if (open.isNotEmpty && !open.contains(detected)) return;
      await offerCountrySwitch(context, ref, detected);
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
