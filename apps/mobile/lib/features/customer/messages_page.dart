import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';

/// Conversation list (M4): one job-scoped chat per active job, from the
/// moment a provider is on it. Tapping opens the job chat, which can still be
/// read once it has closed.
class MessagesPage extends ConsumerWidget {
  const MessagesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final jobs = ref.watch(activeJobsProvider);
    final categories = ref.watch(categoriesProvider).value ?? const [];
    return Scaffold(
      appBar: AppBar(title: Text(l10n.navMessages)),
      // Read again each time the tab comes into view: what is on screen stays
      // when that fails.
      body: jobs.when(
        skipLoadingOnReload: true,
        skipError: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (Object error, _) => SErrorState(
          title: l10n.stateErrorGeneric,
          message: localizedError(l10n, error),
          retryLabel: l10n.actionRetry,
          onRetry: () => ref.invalidate(activeJobsProvider),
        ),
        data: (List<JobRequest> data) {
          final chatJobs = data
              .where((JobRequest j) => j.hasConversation)
              .toList();
          if (chatJobs.isEmpty) {
            return SEmptyState(
              icon: Icons.chat_bubble_outline,
              title: l10n.messagesEmptyTitle,
              message: l10n.messagesEmptyBody,
            );
          }
          return ListView.builder(
            itemCount: chatJobs.length,
            itemBuilder: (BuildContext context, int index) {
              final job = chatJobs[index];
              return ListTile(
                leading: const Icon(Icons.chat_bubble_outline),
                title: Text(
                  serviceNameById(l10n, categories, job.categoryId),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  job.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: SStatusChip(
                  status: job.status,
                  label: customerJobStatusLabel(l10n, job.status),
                ),
                onTap: () => unawaited(
                  context.push(AppRoutes.customerRequestChatPath(job.id)),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
