import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/providers.dart';
import 'photo_viewer.dart';

/// The photos the customer put on an errand, small, each opening full screen.
/// One that cannot be loaded is a neutral box: the errand reads without it.
class RequestPhotos extends StatelessWidget {
  const RequestPhotos({required this.paths, super.key});

  final List<String> paths;

  @override
  Widget build(BuildContext context) {
    if (paths.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: SSpacing.xs, bottom: SSpacing.md),
      child: Wrap(
        spacing: SSpacing.sm,
        runSpacing: SSpacing.sm,
        children: <Widget>[
          for (final (index, path) in paths.indexed)
            _RequestPhoto(path: path, number: index + 1),
        ],
      ),
    );
  }
}

class _RequestPhoto extends ConsumerWidget {
  const _RequestPhoto({required this.path, required this.number});

  final String path;
  final int number;

  static const double _size = 96;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final loaded = ref.watch(requestPhotoProvider(path)).value;
    final placeholder = ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Icon(
        Icons.image_outlined,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final open = loaded == null ? null : () => showPhotoViewer(context, loaded);
    return Semantics(
      image: true,
      button: loaded != null,
      label: AppLocalizations.of(context).requestPhotoOpen(number),
      onTap: open,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey<String>('request.photo.$number'),
        borderRadius: BorderRadius.circular(SRadius.sm),
        onTap: open,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(SRadius.sm),
          child: SizedBox.square(
            dimension: _size,
            child: loaded == null
                ? placeholder
                : Image.memory(
                    loaded,
                    // Decoded at tile size: a camera photo at full size is
                    // tens of MB.
                    cacheWidth: (_size * MediaQuery.devicePixelRatioOf(context))
                        .round(),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => placeholder,
                  ),
          ),
        ),
      ),
    );
  }
}
