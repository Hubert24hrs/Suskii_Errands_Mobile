import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/dialler.dart';
import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/maps.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../shared/rest_while.dart';
import 'concierge_pages.dart';
import 'posted_errand.dart';

final _messagesProvider = StreamProvider.family<List<ConciergeMessage>, String>(
  (ref, conversationId) =>
      ref.watch(conciergeRepositoryProvider).watchMessages(conversationId),
);

/// Ask Suskii (text). The assistant only structures the request and proposes
/// actions; it never publishes, accepts or pays (A.1). Each action is a card
/// the customer taps: post the errand it gathered (as the form does, through
/// one [PostedErrand] for the whole conversation), open the form with it, open
/// one of their requests, the requests list, support or settings, or the SOS
/// card. "Use the form instead" is always there (A.3).
class ConciergePage extends ConsumerStatefulWidget {
  const ConciergePage({super.key});

  @override
  ConsumerState<ConciergePage> createState() => _ConciergePageState();
}

class _ConciergePageState extends ConsumerState<ConciergePage> {
  final _composer = TextEditingController();

  /// Follows the conversation down: a reply taller than the space left on
  /// screen landed below the fold, and nothing said it had arrived (phone
  /// run, 2026-12-09).
  final _scroll = ScrollController();
  String? _followed;
  String? _conversationId;
  String? _startKey;
  Object? _startError;
  bool _sending = false;
  String _streaming = '';

  /// A tap on a card's Post request is on its way. Ask Suskii may bring the
  /// next card meanwhile, and that one waits for it too.
  bool _publishing = false;

  /// The errand the cards post. When the customer has Ask Suskii correct it,
  /// that comes with a new card, which must not leave behind what the last one
  /// wrote.
  late final PostedErrand _errand = PostedErrand(
    ref.read(requestRepositoryProvider),
  );

  /// For [_postWritten].
  final IdempotencyKeys _publishKeys = IdempotencyKeys();

  /// Per assistant message: the pin the customer set, and the request it
  /// became once posted. A second tap after posting only opens it.
  final Map<String, GeoPoint> _pins = <String, GeoPoint>{};

  /// The address found where each card's pin is, shown under the map so the
  /// customer can see when it is not the pickup they named.
  final Map<String, String> _pinAddresses = <String, String>{};

  /// The cards whose pin is still on its way somewhere: a tap would post the
  /// errand from the spot before.
  final Set<String> _pinsWaiting = <String>{};
  final Map<String, String> _postedIds = <String, String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls to the newest message once, each time the list gains one, a
  /// reply streams in, or the action cards change; reading back up is left
  /// alone until something new arrives.
  void _followLatest(String signature) {
    if (signature == _followed) return;
    _followed = signature;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      unawaited(
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  Future<void> _start() async {
    setState(() => _startError = null);
    try {
      // One key for the whole conversation intent; a retry after a network
      // failure replays the same conversation instead of opening a new one.
      _startKey ??= newIdempotencyKey();
      final conversation = await ref
          .read(conciergeRepositoryProvider)
          .startConversation(idempotencyKey: _startKey!);
      if (mounted) setState(() => _conversationId = conversation.id);
    } on Object catch (error) {
      if (mounted) setState(() => _startError = error);
    }
  }

  Future<void> _send() async {
    final id = _conversationId;
    final text = _composer.text.trim();
    if (id == null || text.isEmpty || _sending) return;
    _composer.clear();
    setState(() {
      _sending = true;
      _streaming = '';
    });
    try {
      // A fresh key per message intent (a tap), held until the turn ends.
      final key = newIdempotencyKey();
      await for (final String chunk
          in ref
              .read(conciergeRepositoryProvider)
              .sendMessage(id, text, idempotencyKey: key)) {
        if (mounted) setState(() => _streaming += chunk);
      }
    } on Object catch (error) {
      if (mounted) {
        showSToast(
          context,
          localizedError(AppLocalizations.of(context), error),
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _streaming = '';
        });
        // The server counted (or released) that message: show what is left.
        ref.invalidate(_aiUsageProvider);
      }
    }
  }

  /// The customer's tap on the publish card: the same create and publish
  /// the form makes, so the same server checks apply (verification, the
  /// country, the pin). Never called by anything but that tap.
  Future<void> _post(ConciergeMessage message) async {
    final draft = message.structuredDraft;
    if (draft == null || _publishing) return;
    final posted = _postedIds[message.id];
    if (posted != null) {
      _openErrand(posted);
      return;
    }
    final l10n = AppLocalizations.of(context);
    // The pin the card shows: one the customer set (or the phone's
    // position), or the saved home address the card started on, which
    // counts without touching the map. Never the map's default centre.
    final point =
        _pins[message.id] ?? _homeStart(ref.read(homePlaceProvider).value);
    final written = draft.requestId;
    if (written == null && point == null) {
      showSToast(context, l10n.conciergePinNeeded, isError: true);
      return;
    }
    final input = written == null ? _inputFor(draft, point!) : null;
    if (input != null && !_errand.has(input)) {
      final problem = _timeProblem(l10n, input.scheduledAt);
      if (problem != null) {
        showSToast(context, problem, isError: true);
        return;
      }
    }
    setState(() => _publishing = true);
    try {
      final id = input == null
          ? await _postWritten(written!)
          : (await _errand.post(input)).id;
      _postedIds[message.id] = id;
      if (mounted) {
        showSToast(context, l10n.conciergePosted);
        _openErrand(id);
      }
    } on Object catch (error) {
      if (mounted) {
        showSToast(context, localizedError(l10n, error), isError: true);
        if (error is AppError &&
            error.code == ErrorCodes.verificationRequired) {
          unawaited(context.push(AppRoutes.verifyCustomer));
        }
      }
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  /// Opens an errand's own page, and the conversation stays underneath. The
  /// only way there from here, because [_errand] has to hear of it: one that is
  /// seen live there is not taken back for the next card's.
  void _openErrand(String id) {
    _errand.opened(id);
    unawaited(context.push(AppRoutes.customerRequestDetailPath(id)));
  }

  /// Posts a request that is written already ([ConciergeDraft.requestId]).
  Future<String> _postWritten(String id) async {
    await ref
        .read(requestRepositoryProvider)
        .publishRequest(id, idempotencyKey: _publishKeys.forIntent(id));
    return id;
  }

  /// What is wrong with the time the errand is wanted at, or null. It was
  /// ahead when Ask Suskii took it down, and may have passed on the open card.
  /// The server refuses it too, but by then the errand before this one is
  /// cancelled: with a time the old one goes first.
  String? _timeProblem(AppLocalizations l10n, DateTime? at) {
    if (at == null) return null;
    final ahead = at.difference(ref.read(serverClockProvider).now());
    if (ahead <= Duration.zero) return l10n.createSchedulePast;
    return ahead > const Duration(days: 92) ? l10n.errInvalidInput : null;
  }

  /// What the publish card posts. Every field read here is shown on
  /// [ConciergeDraftSummaryCard]: add to both or to neither.
  CreateRequestInput _inputFor(ConciergeDraft draft, GeoPoint point) {
    final pickup = draft.pickup;
    return CreateRequestInput(
      categoryId: draft.isCustomCategory ? 'custom' : draft.categoryId!,
      isCustomCategory: draft.isCustomCategory,
      customCategoryLabel: draft.isCustomCategory
          ? draft.customCategoryLabel
          : null,
      description: draft.description ?? '',
      pickup: PlaceRef(
        label: pickup?.label ?? '',
        point: point,
        landmarkNote: pickup?.landmarkNote,
      ),
      destination: draft.destination,
      urgency: draft.urgency ?? Urgency.standard,
      scheduledAt: draft.scheduledAt,
      viaAskSuskii: true,
    );
  }

  /// Where the card's pin starts: the saved home address, whatever the
  /// pickup is called. It used to start there only when the pickup label
  /// matched the home label, and otherwise on the map's default centre,
  /// which the map then reported as the pin: "Eke Awka Market" was posted
  /// in Lagos. Without a home the map starts from the phone's position
  /// (when location is already allowed) or waits for the customer.
  static GeoPoint? _homeStart(HomePlace? home) => home?.point;

  void _setPin(String messageId, GeoPoint point) {
    final before = _pins[messageId];
    if (before == point) return;
    setState(() => _pins[messageId] = point);
  }

  void _handoffToForm(ConciergeDraft? draft) {
    final params = <String, String>{
      if (draft?.categoryId != null)
        'categoryId': draft!.isCustomCategory ? 'custom' : draft.categoryId!,
      if (draft?.customCategoryLabel != null && draft!.isCustomCategory)
        'customLabel': draft.customCategoryLabel!,
      if (draft?.description != null) 'description': draft!.description!,
      if (draft?.pickup != null) 'pickup': draft!.pickup!.label,
      if (draft?.pickup?.landmarkNote != null)
        'landmark': draft!.pickup!.landmarkNote!,
      if (draft?.destination != null) 'destination': draft!.destination!.label,
      if (draft?.urgency != null) 'urgency': draft!.urgency!.name,
      if (draft?.scheduledAt != null)
        'scheduledAt': draft!.scheduledAt!.toUtc().toIso8601String(),
      if (draft?.preferredPrice != null)
        'priceMinor': draft!.preferredPrice!.minorUnits.toString(),
    };
    unawaited(
      context.push(
        Uri(
          path: AppRoutes.customerRequestsNew,
          queryParameters: params.isEmpty ? null : params,
        ).toString(),
      ),
    );
  }

  /// The card for what the latest reply proposes. Nothing happens until the
  /// customer taps it.
  List<Widget> _actionCards(
    AppLocalizations l10n,
    ConciergeMessage message,
    ConciergeDraft? draft,
    List<EmergencyNumber> emergencyNumbers,
  ) {
    Widget go(String key, IconData icon, String label, VoidCallback onTap) =>
        _ActionCard(
          key: ValueKey<String>('concierge.action.$key'),
          icon: icon,
          label: label,
          onTap: onTap,
        );
    final target = message.actionTarget;
    final home = ref.watch(homePlaceProvider);
    return switch (message.proposedAction) {
      ConciergeProposedAction.showSosCard => <Widget>[
        ConciergeSosCard(numbers: emergencyNumbers),
      ],
      ConciergeProposedAction.showPublishCard
          when draft != null &&
              (draft.requestId != null || draft.missingSlots.isEmpty) =>
        <Widget>[
          _PublishCard(
            key: ValueKey<String>('concierge.post.${message.id}'),
            draft: draft,
            needsPin: draft.requestId == null,
            point: _pins[message.id] ?? _homeStart(home.value),
            // The home address names itself until the pin moves.
            pinAddress:
                _pinAddresses[message.id] ??
                (_pins.containsKey(message.id) ? null : home.value?.label),
            startFromLastKnown: home.hasValue && home.value == null,
            posted: _postedIds.containsKey(message.id),
            publishing: _publishing,
            onPin: (GeoPoint p) => _setPin(message.id, p),
            onPinAddress: (String address) {
              if (_pinAddresses[message.id] == address) return;
              setState(() => _pinAddresses[message.id] = address);
            },
            pinWaiting: _pinsWaiting.contains(message.id),
            onPinWaiting: (bool waiting) {
              if (!mounted) return;
              setState(
                () => waiting
                    ? _pinsWaiting.add(message.id)
                    : _pinsWaiting.remove(message.id),
              );
            },
            onNoPinAddress: (bool left) {
              if (!mounted || !left) return;
              setState(() => _pinAddresses.remove(message.id));
            },
            onPublish: () => unawaited(_post(message)),
            onUseForm: () => _handoffToForm(draft),
          ),
        ],
      ConciergeProposedAction.handoffToForm => <Widget>[
        go(
          'form',
          Icons.edit_note_rounded,
          l10n.conciergeOpenForm,
          () => _handoffToForm(draft),
        ),
      ],
      ConciergeProposedAction.openRequest when target != null => <Widget>[
        go(
          'request',
          Icons.receipt_long_rounded,
          l10n.conciergeOpenRequest,
          () => _openErrand(target),
        ),
      ],
      ConciergeProposedAction.openRequests ||
      ConciergeProposedAction.openRequest => <Widget>[
        go(
          'requests',
          Icons.list_alt_rounded,
          l10n.conciergeOpenRequests,
          () => context.go(AppRoutes.customerRequests),
        ),
      ],
      ConciergeProposedAction.openSupport => <Widget>[
        go(
          'support',
          Icons.support_agent_rounded,
          l10n.conciergeOpenSupport,
          () => unawaited(context.push(AppRoutes.customerSupport)),
        ),
      ],
      ConciergeProposedAction.openPage
          when target != null && conciergePages.containsKey(target) =>
        <Widget>[
          go(
            'page.$target',
            Icons.open_in_new_rounded,
            l10n.conciergeOpenPage(conciergePages[target]!.title),
            () {
              final page = conciergePages[target]!;
              if (page.tab) {
                context.go(page.route);
              } else {
                unawaited(context.push(page.route));
              }
            },
          ),
        ],
      ConciergeProposedAction.openSettings => <Widget>[
        go(
          'settings',
          Icons.settings_outlined,
          l10n.conciergeOpenSettings,
          () => unawaited(context.push(AppRoutes.customerSettings)),
        ),
      ],
      ConciergeProposedAction.showOfferComparison
          when draft?.requestId != null =>
        <Widget>[
          go(
            'offers',
            Icons.compare_arrows_rounded,
            l10n.conciergeViewOffers,
            () => _openErrand(draft!.requestId!),
          ),
        ],
      _ => const <Widget>[],
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final id = _conversationId;
    final boot = ref.watch(bootstrapProvider).value;
    // Voice is a demo: the only adapter is the mock (providers.dart), so it is
    // offered on the mock backend alone, whatever a real backend's
    // `voice_languages` says (owner, 2026-12-15: no voice demo in the app).
    final voiceEnabled =
        ref.watch(appConfigProvider).usesMockBackend &&
        boot?.voiceLanguages[Localizations.localeOf(context).languageCode] ==
            true;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.conciergeTitle),
        actions: <Widget>[
          if (voiceEnabled && id != null)
            IconButton(
              icon: const Icon(Icons.mic_outlined),
              tooltip: l10n.conciergeVoice,
              onPressed: () => unawaited(
                context.push(
                  '${AppRoutes.customerConciergeVoice}?conversationId=$id',
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: id == null
            ? _startError != null
                  ? SErrorState(
                      title: l10n.stateErrorGeneric,
                      message: localizedError(l10n, _startError!),
                      retryLabel: l10n.actionRetry,
                      onRetry: _start,
                    )
                  : const Center(child: CircularProgressIndicator())
            : _buildConversation(l10n, id),
      ),
    );
  }

  Widget _buildConversation(AppLocalizations l10n, String id) {
    final messages = ref.watch(_messagesProvider(id));
    final emergencyNumbers =
        ref.watch(bootstrapProvider).value?.countryPack.emergencyNumbers ??
        const <EmergencyNumber>[];
    return Column(
      children: <Widget>[
        Expanded(
          child: messages.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(SSpacing.lg),
              child: SSkeletonListTile(),
            ),
            error: (Object error, _) => SErrorState(
              title: l10n.stateErrorGeneric,
              message: localizedError(l10n, error),
              retryLabel: l10n.actionRetry,
              onRetry: () => ref.invalidate(_messagesProvider(id)),
            ),
            data: (List<ConciergeMessage> data) {
              final draft = _latestDraft(data);
              final last = data.isEmpty ? null : data.last;
              _followLatest(
                '${data.length}|${last?.id}|$_sending|${_streaming.length}',
              );
              return ListView(
                controller: _scroll,
                padding: const EdgeInsets.all(SSpacing.lg),
                children: <Widget>[
                  for (final ConciergeMessage m in data) _Bubble(message: m),
                  if (_sending || _streaming.isNotEmpty)
                    _Bubble(text: _streaming, streaming: true),
                  if (draft != null && draft.categoryId != null)
                    ConciergeDraftSummaryCard(draft: draft),
                  if (last != null &&
                      last.role == ConciergeRole.assistant &&
                      !_sending)
                    ..._actionCards(l10n, last, draft, emergencyNumbers),
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SSpacing.lg,
            SSpacing.sm,
            SSpacing.lg,
            SSpacing.sm,
          ),
          child: Column(
            children: <Widget>[
              const _UsageLine(),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _composer,
                      enabled: !_sending,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => unawaited(_send()),
                      decoration: InputDecoration(hintText: l10n.conciergeHint),
                    ),
                  ),
                  const SizedBox(width: SSpacing.sm),
                  IconButton(
                    icon: const Icon(Icons.send),
                    tooltip: l10n.conciergeSend,
                    onPressed: _sending ? null : () => unawaited(_send()),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _publishing
                      ? null
                      : () => _handoffToForm(
                          _latestDraft(
                            messages.value ?? const <ConciergeMessage>[],
                          ),
                        ),
                  child: Text(l10n.conciergeUseForm),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  ConciergeDraft? _latestDraft(List<ConciergeMessage> messages) {
    for (final m in messages.reversed) {
      if (m.structuredDraft != null) return m.structuredDraft;
    }
    return null;
  }
}

class _Bubble extends StatelessWidget {
  _Bubble({ConciergeMessage? message, this.text, this.streaming = false})
    : isUser = message?.role == ConciergeRole.user,
      _message = message;

  final ConciergeMessage? _message;
  final String? text;
  final bool isUser;
  final bool streaming;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = text ?? _message?.text ?? '';
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: SSpacing.sm),
        padding: const EdgeInsets.all(SSpacing.md),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.8,
        ),
        decoration: BoxDecoration(
          color: isUser
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: SRadius.borderMd,
        ),
        child: Text(
          body.isEmpty && streaming ? '…' : body,
          style: theme.textTheme.bodyMedium,
        ),
      ),
    );
  }
}

/// What Ask Suskii has gathered, as it will be posted: every field the
/// publish card's tap sends (see `_inputFor`) is on this card, landmark
/// notes, urgency and time included, so nothing goes out unseen.
class ConciergeDraftSummaryCard extends ConsumerWidget {
  const ConciergeDraftSummaryCard({required this.draft, super.key});

  final ConciergeDraft draft;

  static bool _has(String? text) => text != null && text.trim().isNotEmpty;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cats = ref.watch(categoriesProvider).value ?? const [];
    var category = draft.isCustomCategory
        ? (draft.customCategoryLabel ?? l10n.catCustom)
        : l10n.catCustom;
    for (final c in cats) {
      if (!draft.isCustomCategory && c.id == draft.categoryId) {
        category = serviceName(l10n, c);
      }
    }
    final pickup = draft.pickup;
    final destination = draft.destination;
    final scheduledAt = draft.scheduledAt;
    Widget line(String label, String value) =>
        Text('$label: $value', style: theme.textTheme.bodySmall);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(l10n.conciergeDraftTitle, style: theme.textTheme.titleSmall),
            const SizedBox(height: SSpacing.xs),
            Text(category, style: theme.textTheme.bodyMedium),
            if (draft.description != null)
              Text(draft.description!, style: theme.textTheme.bodySmall),
            if (pickup != null && pickup.label.isNotEmpty)
              line(l10n.detailPickupLabel, pickup.label),
            if (_has(pickup?.landmarkNote))
              line(l10n.detailLandmarkLabel, pickup!.landmarkNote!.trim()),
            if (destination != null && destination.label.isNotEmpty)
              line(l10n.detailDestinationLabel, destination.label),
            if (_has(destination?.landmarkNote))
              line(l10n.detailLandmarkLabel, destination!.landmarkNote!.trim()),
            line(
              l10n.detailUrgencyLabel,
              urgencyLabel(l10n, draft.urgency ?? Urgency.standard),
            ),
            if (scheduledAt != null)
              line(
                l10n.detailScheduledLabel,
                localDateTime(context, scheduledAt),
              ),
            if (draft.preferredPrice != null)
              line(l10n.detailPriceLabel, draft.preferredPrice!.format()),
          ],
        ),
      ),
    );
  }
}

/// The errand Ask Suskii gathered, ready to post: the pin to set (the same
/// map as the form, "Use my location" included), then the customer's own
/// tap on Post request. Opening the form instead keeps everything gathered.
class _PublishCard extends StatelessWidget {
  const _PublishCard({
    required this.draft,
    required this.needsPin,
    required this.point,
    required this.pinAddress,
    required this.startFromLastKnown,
    required this.posted,
    required this.publishing,
    required this.onPin,
    required this.onPinAddress,
    required this.onNoPinAddress,
    required this.pinWaiting,
    required this.onPinWaiting,
    required this.onPublish,
    required this.onUseForm,
    super.key,
  });

  final ConciergeDraft draft;
  final bool needsPin;

  /// The pin: the customer's (or the phone's position), or the saved home
  /// address. What Post request sends. Null while the map is still on its
  /// default centre, which is nobody's pickup: Post request waits.
  final GeoPoint? point;
  final String? pinAddress;
  final bool startFromLastKnown;
  final bool posted;
  final bool publishing;
  final ValueChanged<GeoPoint> onPin;
  final ValueChanged<String> onPinAddress;
  final ValueChanged<bool> onNoPinAddress;
  final bool pinWaiting;
  final ValueChanged<bool> onPinWaiting;
  final VoidCallback onPublish;
  final VoidCallback onUseForm;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final address = pinAddress;
    // A custom service is only posted with its label (the server refuses one
    // without); the form asks for it. The function already sends these to the
    // form, so this is a second guard.
    final canPost =
        posted ||
        !needsPin ||
        !draft.isCustomCategory ||
        (draft.customCategoryLabel?.trim().isNotEmpty ?? false);
    final pinMissing = needsPin && !posted && point == null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              l10n.conciergePublishCardTitle,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: SSpacing.xs),
            Text(l10n.conciergePublishCardBody),
            if (needsPin && !posted) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              RestWhile(
                resting: publishing,
                child: PickupMap(
                  key: const ValueKey<String>('concierge.pin'),
                  point: point,
                  height: 200,
                  showSearch: true,
                  onChanged: onPin,
                  onAddress: onPinAddress,
                  onNoAddress: onNoPinAddress,
                  onWaiting: onPinWaiting,
                  startFromLastKnown: startFromLastKnown,
                ),
              ),
              if (address != null) ...<Widget>[
                const SizedBox(height: SSpacing.xs),
                Text(
                  l10n.conciergePinAt(address),
                  key: const ValueKey<String>('concierge.pinAddress'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
            if (canPost && pinMissing) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.conciergePinChoose,
                key: const ValueKey<String>('concierge.pinChoose'),
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.primary),
              ),
            ],
            const SizedBox(height: SSpacing.sm),
            if (canPost)
              SButton(
                key: const ValueKey<String>('concierge.publish'),
                label: posted
                    ? l10n.conciergeViewRequest
                    : l10n.conciergePublish,
                loading: publishing,
                onPressed: publishing || pinMissing || pinWaiting
                    ? null
                    : onPublish,
              ),
            if (!posted)
              TextButton(
                key: const ValueKey<String>('concierge.openForm'),
                onPressed: publishing ? null : onUseForm,
                child: Text(l10n.conciergeOpenForm),
              ),
          ],
        ),
      ),
    );
  }
}

/// A card that takes the customer to a page Ask Suskii proposed.
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.label,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: SSpacing.sm),
      child: SButton(
        label: label,
        icon: icon,
        variant: SButtonVariant.secondary,
        onPressed: onTap,
      ),
    );
  }
}

/// SOS card (A.4): emergency numbers on screen first, errand flow paused.
/// Each row opens the dialler with its number, as its "Call" label says.
class ConciergeSosCard extends ConsumerWidget {
  const ConciergeSosCard({required this.numbers, super.key});

  final List<EmergencyNumber> numbers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              l10n.conciergeSosTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
            const SizedBox(height: SSpacing.xs),
            Text(l10n.conciergeSosBody),
            const SizedBox(height: SSpacing.sm),
            for (final EmergencyNumber n in numbers)
              ListTile(
                dense: true,
                leading: const Icon(Icons.emergency_outlined),
                title: Text(emergencyNumberLabel(l10n, n.labelKey)),
                subtitle: Text(n.number),
                trailing: Text(l10n.conciergeSosCall(n.number)),
                onTap: () => unawaited(dialWithToast(context, ref, n.number)),
              ),
          ],
        ),
      ),
    );
  }
}

/// The caller's Ask Suskii allowance (`my_ai_usage`). Shown, never enforced
/// here: the server counts and refuses, and a refused message still gets a
/// reply that says why.
final _aiUsageProvider = FutureProvider.autoDispose<AiUsage>(
  (ref) => ref.watch(conciergeRepositoryProvider).getUsage(),
);

class _UsageLine extends ConsumerWidget {
  const _UsageLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usage = ref.watch(_aiUsageProvider).value;
    if (usage == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final material = MaterialLocalizations.of(context);
    final exhausted = usage.remainingToday <= 0 && usage.credits <= 0;
    final String text;
    if (!usage.available) {
      text = l10n.conciergeUsageUnavailable;
    } else if (exhausted && usage.remainingThisMonth <= 0) {
      text = l10n.conciergeUsageNoneMonth(
        material.formatMediumDate(usage.monthResetsAt.toLocal()),
      );
    } else if (exhausted) {
      text = l10n.conciergeUsageNoneToday(
        localDateTime(context, usage.dayResetsAt),
      );
    } else {
      text = l10n.conciergeUsageLeft(usage.remainingToday, usage.dailyLimit);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: SSpacing.xs),
      child: Row(
        children: <Widget>[
          Icon(
            exhausted || !usage.available
                ? Icons.hourglass_empty
                : Icons.auto_awesome_outlined,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: SSpacing.xs),
          Expanded(
            child: Text(
              text,
              key: const Key('concierge-usage'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (usage.credits > 0 && usage.available)
            Text(
              l10n.conciergeUsageCredits(usage.credits),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
        ],
      ),
    );
  }
}
