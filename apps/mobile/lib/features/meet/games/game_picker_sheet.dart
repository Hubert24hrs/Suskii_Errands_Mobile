import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../common/meet_common.dart';

/// Picks an icebreaker and starts a round in the conversation. Returns the
/// round's id. In M1 every game is free; one that is not available says
/// why in its row and cannot be started.
Future<String?> showMeetGamePicker(
  BuildContext context, {
  required String conversationId,
}) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  builder: (_) => MeetFrame(child: _Picker(conversationId: conversationId)),
);

class _Picker extends ConsumerStatefulWidget {
  const _Picker({required this.conversationId});

  final String conversationId;

  @override
  ConsumerState<_Picker> createState() => _PickerState();
}

class _PickerState extends ConsumerState<_Picker> {
  /// A second round of the same game in the same chat is a new intent.
  final String _nonce = newMeetDraftId();
  String? _starting;

  Future<void> _start(MeetGame game) async {
    setState(() => _starting = game.key);
    final round = await runMeetIntent<GameRoundStart>(
      context,
      ref,
      MeetIntents.startGame(widget.conversationId, game.key, _nonce),
      (key) => ref
          .read(meetGameRepositoryProvider)
          .start(
            conversationId: widget.conversationId,
            gameKey: game.key,
            idempotencyKey: key,
          ),
    );
    if (!mounted) return;
    setState(() => _starting = null);
    if (round != null) Navigator.of(context).pop(round.roundId);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final games = ref.watch(meetGameCatalogueProvider);
    return SafeArea(
      child: SizedBox(
        height: 360,
        child: MeetAsync<List<MeetGame>>(
          value: games,
          onRetry: () => ref.invalidate(meetGameCatalogueProvider),
          data: (list) => ListView(
            children: <Widget>[
              for (final g in list)
                if (g.key != 'daily_question')
                  ListTile(
                    key: ValueKey<String>('meet.game.${g.key}'),
                    leading: const Icon(Icons.casino_outlined),
                    title: Text(MeetLabels.gameTitle(l10n, g.key)),
                    subtitle: g.available
                        ? null
                        : Text(
                            g.lockedReason == 'daily_limit'
                                ? l10n.errMeetDailyLimit
                                : l10n.meetGameLocked,
                          ),
                    enabled: g.available && _starting == null,
                    trailing: _starting == g.key
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : null,
                    onTap: () => _start(g),
                  ),
              const SizedBox(height: SSpacing.lg),
            ],
          ),
        ),
      ),
    );
  }
}
