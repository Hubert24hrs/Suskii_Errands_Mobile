import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/external_links.dart';
import '../../app/idempotency_keys.dart';
import '../../app/providers.dart';

/// Bootstrap failed (offline, disabled country, force update…). Shows the
/// localized cause and re-runs bootstrap on retry. Somebody whose own country
/// was closed gets no further than this page, however often they try, so it
/// lets them sign out and write to support. A version the server no longer
/// takes leads to Google Play first: trying again helps nobody there.
class StartupErrorPage extends ConsumerWidget {
  const StartupErrorPage({super.key});

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    // Keys belong to a session: the next person on this handset must not
    // inherit one.
    ref.read(idempotencyKeysProvider).clear();
    try {
      await ref.read(authRepositoryProvider).signOut();
    } on Object catch (error) {
      if (context.mounted) {
        showSToast(
          context,
          localizedError(AppLocalizations.of(context), error),
          isError: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final boot = ref.watch(bootstrapProvider);
    final message = boot.maybeWhen(
      error: (Object error, _) => localizedError(l10n, error),
      orElse: () => l10n.errUnknown,
    );
    final ownCountryClosed =
        ref.watch(sessionUserIdProvider) != null &&
        switch (boot.error) {
          AppError(code: ErrorCodes.countryDisabled) => true,
          _ => false,
        };
    final tooOld = switch (boot.error) {
      AppError(code: ErrorCodes.forceUpdateRequired) => true,
      _ => false,
    };
    void retry() => ref.invalidate(bootstrapProvider);
    final support = ref.watch(appConfigProvider).supportEmail;
    return Scaffold(
      body: SafeArea(
        child: Center(
          // Scrolls only where the words do not fit: large text on a small
          // phone.
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SErrorState(
                  title: tooOld ? l10n.updateTitle : l10n.stateErrorGeneric,
                  message: message,
                  retryLabel: tooOld ? l10n.updateCta : l10n.actionRetry,
                  onRetry: tooOld
                      ? () => unawaited(
                          ref.read(externalUrlProvider)(playStoreUrl),
                        )
                      : retry,
                ),
                if (tooOld)
                  TextButton(onPressed: retry, child: Text(l10n.actionRetry)),
                if (ownCountryClosed) ...<Widget>[
                  TextButton(
                    key: const ValueKey<String>('startup.signOut'),
                    onPressed: () => unawaited(_signOut(context, ref)),
                    child: Text(l10n.profileSignOut),
                  ),
                  if (support.isNotEmpty)
                    TextButton(
                      onPressed: () => unawaited(openEmail(support)),
                      child: Text(support),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
