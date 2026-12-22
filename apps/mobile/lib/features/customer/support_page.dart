import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';

/// Help center (M5): support tickets with AI first-line triage.
class SupportPage extends ConsumerWidget {
  const SupportPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final tickets = ref.watch(supportTicketsProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.supportTitle)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showNewTicketSheet(context),
        icon: const Icon(Icons.add),
        label: Text(l10n.supportNewTicket),
      ),
      body: tickets.when(
        loading: () => ListView(
          padding: const EdgeInsets.all(SSpacing.lg),
          children: const <Widget>[SSkeletonListTile(), SSkeletonListTile()],
        ),
        error: (Object error, _) => ListView(
          padding: const EdgeInsets.all(SSpacing.lg),
          children: <Widget>[
            SErrorState(
              title: l10n.stateErrorGeneric,
              message: localizedError(l10n, error),
              retryLabel: l10n.actionRetry,
              onRetry: () => ref.invalidate(supportTicketsProvider),
            ),
          ],
        ),
        data: (List<SupportTicket> data) {
          if (data.isEmpty) {
            return ListView(
              padding: const EdgeInsets.all(SSpacing.lg),
              children: <Widget>[
                SEmptyState(
                  icon: Icons.support_agent_outlined,
                  title: l10n.supportEmpty,
                ),
              ],
            );
          }
          return ListView(
            padding: const EdgeInsets.all(SSpacing.lg),
            children: <Widget>[
              for (final SupportTicket ticket in data)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.confirmation_number_outlined),
                    title: Text(ticket.subject),
                    subtitle: Text(localDate(context, ticket.createdAt)),
                    trailing: Chip(
                      label: Text(
                        ticketStatusLabel(l10n, ticket.status),
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                    onTap: () => context.push(
                      AppRoutes.customerSupportTicketPath(ticket.id),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// A ticket that was typed and not sent yet, with its idempotency key.
class TicketDraft {
  String subject = '';
  String body = '';

  /// One key per ticket (M3.14). Kept with the words, so sending them again
  /// after a lost answer does not open a second ticket.
  final IntentKey key = IntentKey();

  void clear() {
    subject = '';
    body = '';
    key.done();
  }
}

/// Outlives the sheet, so a ticket that could not be sent is still there when
/// the person opens it again (C1), and ends with their session. One for each
/// errand help is asked about, and one for everything else (null).
final ticketDraftProvider = Provider.family<TicketDraft, String?>((ref, _) {
  ref.watch(sessionUserIdProvider);
  return TicketDraft();
});

/// New-ticket sheet: subject + body, one idempotency key per intent. Opened
/// from an errand, the ticket names it and starts with [subject].
Future<void> showNewTicketSheet(
  BuildContext context, {
  String? jobId,
  String subject = '',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (BuildContext context) =>
        NewTicketSheet(jobId: jobId, subject: subject),
  );
}

class NewTicketSheet extends ConsumerStatefulWidget {
  const NewTicketSheet({this.jobId, this.subject = '', super.key});

  final String? jobId;
  final String subject;

  @override
  ConsumerState<NewTicketSheet> createState() => _NewTicketSheetState();
}

class _NewTicketSheetState extends ConsumerState<NewTicketSheet> {
  late final TicketDraft _draft = ref.read(ticketDraftProvider(widget.jobId));
  late final TextEditingController _subject = TextEditingController(
    text: _draft.subject.isEmpty ? widget.subject : _draft.subject,
  );
  late final TextEditingController _body = TextEditingController(
    text: _draft.body,
  );
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    final subject = _subject.text.trim();
    final body = _body.text.trim();
    if (subject.isEmpty || body.isEmpty) {
      setState(() => _error = AppLocalizations.of(context).supportMissing);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(supportRepositoryProvider)
          .createTicket(
            subject: subject,
            body: body,
            idempotencyKey: _draft.key.of((subject, body)),
            jobId: widget.jobId,
          );
      _draft.clear();
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        Navigator.of(context).pop();
        showSToast(context, l10n.supportCreatedToast);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(
          () => _error = localizedError(AppLocalizations.of(context), error),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _edited(String _) {
    _draft
      ..subject = _subject.text
      ..body = _body.text;
    if (_error != null) setState(() => _error = null);
  }

  @override
  void dispose() {
    _subject.dispose();
    _body.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          left: SSpacing.lg,
          right: SSpacing.lg,
          bottom: MediaQuery.of(context).viewInsets.bottom + SSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              widget.jobId == null ? l10n.supportNewTicket : l10n.jobHelpCta,
              style: theme.textTheme.titleLarge,
            ),
            if (widget.jobId != null) ...<Widget>[
              const SizedBox(height: SSpacing.xs),
              Text(l10n.supportErrandNote, style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: SSpacing.md),
            STextField(
              label: l10n.supportSubjectHint,
              controller: _subject,
              maxLength: supportSubjectMax,
              onChanged: _edited,
            ),
            const SizedBox(height: SSpacing.md),
            STextField(
              label: l10n.supportBodyHint,
              controller: _body,
              maxLines: 4,
              maxLength: supportBodyMax,
              onChanged: _edited,
            ),
            const SizedBox(height: SSpacing.lg),
            SInlineError(message: _error),
            SButton(
              label: l10n.supportCreateCta,
              loading: _busy,
              onPressed: _busy ? null : _submit,
            ),
          ],
        ),
      ),
    );
  }
}
