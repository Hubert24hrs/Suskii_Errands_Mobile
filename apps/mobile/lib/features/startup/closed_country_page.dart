import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/country_follow.dart';
import '../../app/device_country.dart';
import '../../app/providers.dart';

/// The first page on a phone in a country where Suskii is not open yet, for
/// somebody signed out (owner, 2026-12-22): before it, they signed up without
/// being told, with another country's money and emergency numbers. It goes
/// away by itself once the server lists the country as open.
class ClosedCountryPage extends ConsumerWidget {
  const ClosedCountryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final boot = ref.watch(bootstrapProvider).value;
    final openCode = boot?.countryPack.countryCode ?? fallbackCountryCode;
    final open = countryDisplayName(l10n, openCode);
    final here = countryDisplayName(l10n, boot?.closedCountry ?? '');
    return Scaffold(
      body: SAuroraBackground(
        intensity: 0.7,
        child: SafeArea(
          child: Center(
            // Scrolls only where the words do not fit: large text on a small
            // phone.
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: SSpacing.gutter,
                vertical: SSpacing.xl,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const Center(child: SBrandMark(size: 96)),
                  const SizedBox(height: SSpacing.xl),
                  Semantics(
                    header: true,
                    child: Text(
                      l10n.closedCountryTitle(here),
                      style: theme.textTheme.displaySmall,
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: SSpacing.sm),
                  Text(
                    l10n.closedCountryBody(open),
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: SSpacing.xxl),
                  SButton(
                    key: const ValueKey<String>('country.closed.goOn'),
                    label: l10n.closedCountryGoOn(open),
                    // The router then leaves for the sign in page.
                    onPressed: () => ref
                        .read(selectedCountryProvider.notifier)
                        .set(openCode),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
