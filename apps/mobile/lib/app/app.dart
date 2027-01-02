import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'country_follow.dart';
import 'media_capture.dart';
import 'meet_providers.dart';
import 'provider_standing.dart';
import 'providers.dart';
import 'push_notifications.dart';
import 'router.dart';
import 'server_clock_scope.dart';

class SuskiiApp extends ConsumerStatefulWidget {
  const SuskiiApp({super.key});

  @override
  ConsumerState<SuskiiApp> createState() => _SuskiiAppState();
}

class _SuskiiAppState extends ConsumerState<SuskiiApp> {
  @override
  void initState() {
    super.initState();
    unawaited(discardLostPictures());
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final themeMode = ref.watch(themeModeControllerProvider);
    final locale = ref.watch(localeControllerProvider);
    final hat = ref.watch(holidayHatProvider);

    // Seed the active mode once the first bootstrap arrives.
    ref.listen(bootstrapProvider, (previous, next) {
      final user = next.value?.user;
      if (user != null) {
        ref.read(modeControllerProvider.notifier).seed(user.activeMode);
      }
    });

    return PushNotificationsScope(
      child: ProviderStandingScope(
        child: FirstCountryScope(
          child: MeetBillingScope(
            child: ServerClockScope(
              child: MaterialApp.router(
                onGenerateTitle: (context) =>
                    AppLocalizations.of(context).appName,
                theme: SAppTheme.light(doodle: true),
                darkTheme: SAppTheme.dark(doodle: true),
                themeMode: themeMode,
                // Each page carries the wallpaper in its transition; this is the
                // one behind pages that open without a transition of their own.
                // The phone's clock follows the theme on pages without a top bar.
                builder: (context, child) =>
                    AnnotatedRegion<SystemUiOverlayStyle>(
                      value: SAppTheme.statusBar(Theme.of(context).brightness),
                      child: SHolidayScope(
                        hat: hat,
                        child: SDoodleBackground(
                          child: child ?? const SizedBox.shrink(),
                        ),
                      ),
                    ),
                locale: locale,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                routerConfig: router,
                debugShowCheckedModeBanner: false,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
