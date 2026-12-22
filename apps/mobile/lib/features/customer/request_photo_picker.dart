import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/media_capture.dart';
import '../shared/photo_viewer.dart';

/// How many photos go with a request.
const int maxRequestPhotos = 3;

/// One photo on a request being written.
class RequestPhotoUpload {
  RequestPhotoUpload._(this._media)
    : preview = Uint8List.fromList(_media.bytes);

  final CapturedMedia _media;
  final Uint8List preview;
  String? _path;
  bool _failed = false;
  Completer<void> _settled = Completer<void>();

  bool get failed => _failed;
  bool get sending => _path == null && !_failed;
}

/// The photos on a request being written. Each is sent as soon as it is
/// picked, while the customer fills in the rest, and the request takes along
/// the ones that have arrived.
class RequestPhotoUploads extends ChangeNotifier {
  RequestPhotoUploads(this._store);

  final MediaUploadRepository Function() _store;
  final List<RequestPhotoUpload> _photos = <RequestPhotoUpload>[];
  bool _disposed = false;

  List<RequestPhotoUpload> get photos =>
      List<RequestPhotoUpload>.unmodifiable(_photos);
  bool get isFull => _photos.length >= maxRequestPhotos;
  bool get anySending => _photos.any((p) => p.sending);
  bool get anyFailed => _photos.any((p) => p.failed);

  /// Where the photos that have arrived are stored, in the order picked.
  List<String> get paths => <String>[for (final p in _photos) ?p._path];

  void add(CapturedMedia media) {
    if (isFull) return;
    final photo = RequestPhotoUpload._(media);
    _photos.add(photo);
    unawaited(_send(photo));
  }

  void retry(RequestPhotoUpload photo) {
    photo
      .._failed = false
      .._settled = Completer<void>();
    unawaited(_send(photo));
  }

  void remove(RequestPhotoUpload photo) {
    _photos.remove(photo);
    _settle(photo);
  }

  /// Waits for the photos on their way. False when one of them did not
  /// arrive, which the customer cannot know yet: they choose whether to post
  /// without it.
  Future<bool> settled() async {
    final waiting = _photos.where((p) => p.sending).toList();
    for (final photo in waiting) {
      await photo._settled.future;
    }
    return !waiting.any((p) => p.failed && _photos.contains(p));
  }

  Future<void> _send(RequestPhotoUpload photo) async {
    _changed();
    try {
      photo._path = await _store().upload(
        bucket: UploadBucket.requestMedia,
        bytes: photo._media.bytes,
        contentType: photo._media.contentType,
      );
    } on Object {
      photo._failed = true;
    }
    _settle(photo);
  }

  void _settle(RequestPhotoUpload photo) {
    if (!photo._settled.isCompleted) photo._settled.complete();
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The photos part of the request form: add, look at, try again, remove.
class RequestPhotoPicker extends StatelessWidget {
  const RequestPhotoPicker({
    required this.uploads,
    required this.enabled,
    super.key,
  });

  final RequestPhotoUploads uploads;

  /// False while the request is being posted. Only a photo still on its way
  /// can be removed then, so that a slow one never holds the request back.
  final bool enabled;

  Future<void> _add(BuildContext context) async {
    final media = await captureImage(context);
    if (media != null && context.mounted) uploads.add(media);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: uploads,
    builder: (BuildContext context, _) {
      final l10n = AppLocalizations.of(context);
      final theme = Theme.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(l10n.createPhotosLabel, style: theme.textTheme.titleSmall),
          const SizedBox(height: SSpacing.xs),
          Text(l10n.createPhotosHint, style: theme.textTheme.bodySmall),
          if (uploads.photos.isNotEmpty) ...<Widget>[
            const SizedBox(height: SSpacing.sm),
            Wrap(
              spacing: SSpacing.sm,
              runSpacing: SSpacing.sm,
              children: <Widget>[
                for (final (index, photo) in uploads.photos.indexed)
                  _tile(context, photo, index + 1),
              ],
            ),
          ],
          if (uploads.anyFailed || uploads.anySending) ...<Widget>[
            const SizedBox(height: SSpacing.xs),
            Semantics(
              liveRegion: true,
              child: Text(
                uploads.anyFailed
                    ? l10n.createPhotoNotSent
                    : l10n.createPhotoSending,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: uploads.anyFailed ? theme.colorScheme.error : null,
                ),
              ),
            ),
          ],
          if (!uploads.isFull) ...<Widget>[
            const SizedBox(height: SSpacing.sm),
            SButton(
              key: const ValueKey<String>('create.photo.add'),
              label: l10n.createPhotoAdd,
              variant: SButtonVariant.secondary,
              icon: Icons.add_a_photo_outlined,
              onPressed: enabled ? () => unawaited(_add(context)) : null,
            ),
          ],
        ],
      );
    },
  );

  /// Three of these fit side by side on a 360 dp phone.
  static const double _size = 104;

  Widget _tile(BuildContext context, RequestPhotoUpload photo, int number) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final VoidCallback? press = photo.failed
        ? (enabled ? () => uploads.retry(photo) : null)
        : () => showPhotoViewer(context, photo.preview);
    return SizedBox.square(
      dimension: _size,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Semantics(
            image: true,
            button: true,
            label: photo.failed
                ? l10n.createPhotoRetry(number)
                : l10n.requestPhotoOpen(number),
            onTap: press,
            excludeSemantics: true,
            child: InkWell(
              key: ValueKey<String>('create.photo.$number'),
              borderRadius: BorderRadius.circular(SRadius.sm),
              onTap: press,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(SRadius.sm),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Image.memory(
                      photo.preview,
                      cacheWidth:
                          (_size * MediaQuery.devicePixelRatioOf(context))
                              .round(),
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: scheme.surfaceContainerHighest,
                        child: Icon(
                          Icons.image_outlined,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (photo.sending || photo.failed)
                      ColoredBox(
                        color: scheme.surface.withValues(alpha: 0.7),
                        child: Center(
                          child: photo.failed
                              ? Icon(Icons.refresh, color: scheme.error)
                              : const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          PositionedDirectional(
            top: 0,
            end: 0,
            child: IconButton(
              key: ValueKey<String>('create.photo.remove.$number'),
              tooltip: l10n.createPhotoRemove(number),
              onPressed: enabled || photo.sending
                  ? () => uploads.remove(photo)
                  : null,
              icon: CircleAvatar(
                radius: 12,
                backgroundColor: scheme.surface,
                child: Icon(Icons.close, size: 16, color: scheme.onSurface),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
