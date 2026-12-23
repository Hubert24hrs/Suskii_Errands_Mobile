import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../meet_page.dart';

/// `/meet`. While `meet_get_state` is on its way this is a spinner; with
/// Meet v5 off for the account (or the answer unavailable) it is today's
/// meet-ups page, unchanged. With Meet on, the router has already moved on
/// to the gate, onboarding or Discover, so this is never built.
class MeetEntryPage extends ConsumerWidget {
  const MeetEntryPage({this.from, super.key});

  /// A Meet address held while `meet_get_state` answered (see
  /// meetRedirect), followed once Meet is confirmed rather than lost.
  final String? from;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(meetAccessProvider);
    final state = access.value;
    if (state != null && state.v5) {
      // Pushed from the errands home before the answer came: go (not push)
      // into Meet, so the shell replaces this page. A chat or a match held
      // in [from] has no tabs, and opens over them.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        ref.read(goOnProvider)(
          meetRedirect(AppRoutes.meet, state, from: from) ?? meetLanding(state),
        );
      });
    }
    if ((state == null && access.isLoading) || (state?.v5 ?? false)) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return const MeetPage();
  }
}
