import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/external_links.dart';

/// Opens a place in Google Maps. A phone that cannot says so under the link:
/// a toast would be drawn under the sheets this stands on.
class MapLink extends ConsumerStatefulWidget {
  const MapLink({
    required this.label,
    required this.url,
    super.key,
    this.place,
  });

  final String label;
  final String url;

  /// Which place it is, read out before the label where a page has several.
  final String? place;

  @override
  ConsumerState<MapLink> createState() => _MapLinkState();
}

class _MapLinkState extends ConsumerState<MapLink> {
  bool _failed = false;

  Future<void> _open() async {
    var opened = false;
    try {
      opened = await ref.read(externalUrlProvider)(widget.url);
    } on Object {
      // Nothing on the phone takes the link.
    }
    if (mounted) setState(() => _failed = !opened);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final place = widget.place;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        TextButton.icon(
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            alignment: AlignmentDirectional.centerStart,
          ),
          icon: const Icon(Icons.map_outlined, size: 18),
          label: Text(
            widget.label,
            semanticsLabel: place == null ? null : '$place: ${widget.label}',
          ),
          onPressed: _open,
        ),
        if (_failed)
          Text(
            AppLocalizations.of(context).mapOpenFailed,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
      ],
    );
  }
}
