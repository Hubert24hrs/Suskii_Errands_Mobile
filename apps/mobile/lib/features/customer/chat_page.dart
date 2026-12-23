import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/device_location.dart';
import '../../app/error_l10n.dart';
import '../../app/external_links.dart';
import '../../app/media_capture.dart';
import '../../app/providers.dart';
import '../shared/map_link.dart';
import '../shared/photo_viewer.dart';
import '../shared/report_or_block.dart';

/// Job-scoped chat (M4). Text, photo, location and system messages with read
/// receipts; typing indicators and AI moderation are server-side and arrive
/// with the realtime contract — the mock renders what the stream gives it.
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({required this.jobId, super.key});

  final String jobId;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final TextEditingController _controller = TextEditingController();
  bool _busy = false;

  /// The typed message's key (M3.14): kept on failure so a retried send
  /// replays instead of duplicating the message, and replaced once the text
  /// is edited. A photo or a location is its own intent with its own key, so
  /// it never touches this one.
  final IntentKey _sendKey = IntentKey();

  /// Sends one message under [key]. False when it failed, after saying why.
  Future<bool> _deliver({
    required String key,
    required ChatMessageType type,
    String? text,
    String? mediaPath,
    GeoPoint? location,
  }) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(chatRepositoryProvider)
          .sendMessage(
            jobId: widget.jobId,
            type: type,
            idempotencyKey: key,
            text: text,
            mediaPath: mediaPath,
            location: location,
          );
      return true;
    } on Object catch (error) {
      _showError(error);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(Object error) {
    if (!mounted) return;
    showSToast(
      context,
      localizedError(AppLocalizations.of(context), error),
      isError: true,
    );
  }

  Future<void> _sendText() async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    if (await _deliver(
      key: _sendKey.of(text),
      type: ChatMessageType.text,
      text: text,
    )) {
      _sendKey.done();
      _controller.clear();
    }
  }

  /// Picks a photo, uploads it into this job's `chat-media` folder, then
  /// sends that file. Upload first, send second: the server refuses a path
  /// with nothing behind it.
  Future<void> _sendPhoto() async {
    final media = await captureImage(context);
    if (media == null || !mounted) return;
    setState(() => _busy = true);
    String? path;
    try {
      path = await ref
          .read(mediaUploadRepositoryProvider)
          .upload(
            bucket: UploadBucket.chatMedia,
            requestId: widget.jobId,
            bytes: media.bytes,
            contentType: media.contentType,
          );
    } on Object catch (error) {
      _showError(error);
    }
    if (!mounted) return;
    if (path == null) {
      setState(() => _busy = false);
      return;
    }
    await _deliver(
      key: newIdempotencyKey(),
      type: ChatMessageType.image,
      mediaPath: path,
    );
  }

  /// Shares where the phone is now. Nothing is sent without a fresh fix: a
  /// place somebody may go to is never a guess or an old reading.
  Future<void> _shareLocation() async {
    setState(() => _busy = true);
    final reading = await ref.read(deviceLocationProvider).current();
    if (!mounted) return;
    final point = reading.point;
    if (point == null) {
      setState(() => _busy = false);
      final l10n = AppLocalizations.of(context);
      showSToast(
        context,
        reading.missingReason == 'location_denied'
            ? l10n.chatLocationDenied
            : l10n.errLocationUnavailable,
        isError: true,
      );
      return;
    }
    await _deliver(
      key: newIdempotencyKey(),
      type: ChatMessageType.location,
      location: point,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// The newest message from the other side already marked read.
  String? _markedThrough;

  /// What the other person sees as "Read": the pointer moves when a message
  /// of theirs is on this screen.
  void _markRead(List<ChatMessage> messages, String? myId) {
    final theirs = messages.where((m) => m.senderId != myId);
    if (myId == null || theirs.isEmpty) return;
    final newest = theirs.last.id;
    if (newest == _markedThrough) return;
    _markedThrough = newest;
    unawaited(
      ref
          .read(chatRepositoryProvider)
          .markMessagesRead(widget.jobId)
          .catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final messages = ref.watch(chatMessagesProvider(widget.jobId));
    final myId = ref.watch(bootstrapProvider).value?.user?.id;
    ref.listen<AsyncValue<List<ChatMessage>>>(
      chatMessagesProvider(widget.jobId),
      (_, next) {
        final data = next.value;
        if (data != null) _markRead(data, myId);
      },
    );
    final job = ref.watch(requestDetailProvider(widget.jobId)).value;
    final other = job?.otherSideOf(ref.watch(sessionUserIdProvider));
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.chatTitle),
        actions: <Widget>[
          if (job != null && other != null)
            IconButton(
              icon: const Icon(Icons.flag_outlined),
              tooltip: reportOrBlockLabel(l10n, other),
              onPressed: () =>
                  showReportOrBlockSheet(context, job: job, other: other),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Expanded(
              child: messages.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (Object error, _) => SErrorState(
                  title: l10n.stateErrorGeneric,
                  message: localizedError(l10n, error),
                  retryLabel: l10n.actionRetry,
                  onRetry: () =>
                      ref.invalidate(chatMessagesProvider(widget.jobId)),
                ),
                data: (List<ChatMessage> data) {
                  if (data.isEmpty) {
                    return SEmptyState(
                      icon: Icons.chat_bubble_outline,
                      title: l10n.chatEmpty,
                    );
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.all(SSpacing.lg),
                    itemCount: data.length,
                    itemBuilder: (BuildContext context, int index) =>
                        _MessageTile(
                          message: data[index],
                          isMine: data[index].senderId == myId,
                          readLabel: l10n.chatRead,
                        ),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(SSpacing.sm),
              child: job != null && other != null && hasBlockedOther(ref, other)
                  ? BlockedNotice(job: job, other: other)
                  : _messageBox(l10n),
            ),
          ],
        ),
      ),
    );
  }

  Widget _messageBox(AppLocalizations l10n) => Row(
    children: <Widget>[
      IconButton(
        icon: const Icon(Icons.photo_outlined),
        tooltip: l10n.chatSendPhoto,
        onPressed: _busy ? null : _sendPhoto,
      ),
      IconButton(
        icon: const Icon(Icons.place_outlined),
        tooltip: l10n.chatSendLocation,
        onPressed: _busy ? null : _shareLocation,
      ),
      Expanded(
        child: TextField(
          controller: _controller,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => _sendText(),
          decoration: InputDecoration(
            hintText: l10n.chatInputHint,
            border: InputBorder.none,
          ),
        ),
      ),
      IconButton(
        icon: const Icon(Icons.send_rounded),
        tooltip: l10n.chatSend,
        onPressed: _busy ? null : _sendText,
      ),
    ],
  );
}

class _MessageTile extends StatelessWidget {
  const _MessageTile({
    required this.message,
    required this.isMine,
    required this.readLabel,
  });

  final ChatMessage message;
  final bool isMine;
  final String readLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (message.type == ChatMessageType.system) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: SSpacing.sm),
        child: Center(
          child: Text(
            // The server leaves a missed call without words, so that each
            // app can say it in its own language (`record_missed_call`).
            message.text ?? AppLocalizations.of(context).chatMissedCall,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final scheme = theme.colorScheme;
    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: SSpacing.xs),
        padding: const EdgeInsets.symmetric(
          horizontal: SSpacing.md,
          vertical: SSpacing.sm,
        ),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.75,
        ),
        decoration: BoxDecoration(
          color: isMine
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(SRadius.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _body(AppLocalizations.of(context), theme),
            if (isMine && message.readAt != null)
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.xs),
                child: Text(readLabel, style: theme.textTheme.labelSmall),
              ),
          ],
        ),
      ),
    );
  }

  Widget _body(
    AppLocalizations l10n,
    ThemeData theme,
  ) => switch (message.type) {
    ChatMessageType.text || ChatMessageType.system => Text(
      message.text ?? '',
      style: theme.textTheme.bodyMedium,
    ),
    ChatMessageType.image => _ChatPhoto(path: message.mediaPath),
    ChatMessageType.voiceNote => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const Icon(Icons.mic_outlined, size: 18),
        const SizedBox(width: SSpacing.xs),
        Text(
          (message.mediaPath ?? '').split('/').last,
          style: theme.textTheme.bodyMedium,
        ),
      ],
    ),
    ChatMessageType.location => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const Icon(Icons.place_outlined, size: 18),
        const SizedBox(width: SSpacing.xs),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(l10n.chatLocationShared, style: theme.textTheme.bodyMedium),
              // Null when the point did not survive the wire, which once read
              // "null, null" (audit 2026-12-19b, A.17).
              if (message.location case final GeoPoint at)
                MapLink(
                  label: l10n.openInGoogleMaps,
                  url: mapDirectionsUrl(at),
                ),
            ],
          ),
        ),
      ],
    ),
    ChatMessageType.offerCard => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const Icon(Icons.handshake_outlined, size: 18),
        const SizedBox(width: SSpacing.xs),
        Text(message.offerId ?? '', style: theme.textTheme.bodyMedium),
      ],
    ),
  };
}

/// A photo in the chat, read through the `chat-media` policy. Tapping it
/// opens it full screen.
class _ChatPhoto extends ConsumerWidget {
  const _ChatPhoto({required this.path});

  final String? path;

  static const double _size = 200;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final path = this.path;
    final bytes = path == null ? null : ref.watch(chatPhotoProvider(path));
    final loaded = bytes?.value;
    Widget placeholder({required bool broken}) => ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Icon(
        broken ? Icons.broken_image_outlined : Icons.image_outlined,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final Widget picture;
    if (loaded != null) {
      picture = Image.memory(
        loaded,
        // Decoded at bubble size: a camera photo at full size is tens of MB.
        cacheWidth: (_size * MediaQuery.devicePixelRatioOf(context)).round(),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => placeholder(broken: true),
      );
    } else if (bytes != null && bytes.isLoading) {
      picture = Stack(
        fit: StackFit.expand,
        children: <Widget>[
          placeholder(broken: false),
          const Center(
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ],
      );
    } else {
      picture = placeholder(broken: bytes == null || bytes.hasError);
    }
    final open = loaded == null ? null : () => showPhotoViewer(context, loaded);
    return Semantics(
      button: loaded != null,
      label: l10n.chatPhotoOpen,
      onTap: open,
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey<String>('chat.photo'),
        borderRadius: BorderRadius.circular(SRadius.sm),
        onTap: open,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(SRadius.sm),
          child: SizedBox.square(dimension: _size, child: picture),
        ),
      ),
    );
  }
}
