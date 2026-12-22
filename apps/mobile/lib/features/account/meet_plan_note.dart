import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/meet_providers.dart';

/// Where an account is deleted: that this does not end a Meet plan the store
/// goes on charging for (finding M5). Only for somebody who has one, and
/// nothing until that is known: at launch most people have never seen a plan.
class MeetPlanNote extends ConsumerWidget {
  const MeetPlanNote({super.key, this.style, this.textAlign});

  final TextStyle? style;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plan = ref.watch(meetEntitlementsProvider).value?.renewing;
    if (plan == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: SSpacing.md),
      child: Text(
        l10n.settingsDeletePlan(
          plan.store == 'app_store'
              ? l10n.meetVipStoreApple
              : l10n.meetVipStorePlay,
        ),
        key: const ValueKey<String>('account.delete.plan'),
        style: style,
        textAlign: textAlign,
      ),
    );
  }
}
