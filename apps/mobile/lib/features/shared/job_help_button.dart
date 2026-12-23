import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/labels.dart';
import '../../app/providers.dart';
import '../customer/support_page.dart';

/// Asks support for help from the errand itself, for both sides of it. The
/// ticket names the errand: support may read an errand's chat only when a
/// ticket does, and nobody has to describe which one they mean.
class JobHelpButton extends ConsumerWidget {
  const JobHelpButton({required this.request, super.key});

  final JobRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!request.hasOnIt(ref.watch(sessionUserIdProvider))) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    final service = serviceNameById(
      l10n,
      ref.watch(categoriesProvider).value ?? const <ServiceCategory>[],
      request.categoryId,
    );
    return Padding(
      padding: const EdgeInsets.only(top: SSpacing.lg),
      child: SButton(
        label: l10n.jobHelpCta,
        variant: SButtonVariant.ghost,
        icon: Icons.support_agent_outlined,
        onPressed: () => showNewTicketSheet(
          context,
          jobId: request.id,
          subject: l10n.supportSubjectErrand(service),
        ),
      ),
    );
  }
}
