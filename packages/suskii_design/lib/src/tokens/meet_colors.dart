import 'package:flutter/material.dart';

import 'colors.dart';

/// Suskii Meet colour tokens (design §6.4), mirrored by hand into
/// `packages/design-tokens/tokens.json` under `color.meet`.
///
/// Meet is a photo UI that follows the app's brightness over the doodle
/// wallpaper and is dark without it, so both sets ship. Text that sits on a
/// photo uses [onPhoto]; text on a page uses the theme's own colours, since
/// [onPhoto] is white in both sets.
///
/// The love gradient carries navy text, never white: white on #FF4D2E is
/// 3.3:1, which is fine for a glyph and not for words (WCAG AA), and is what
/// the approved mockups draw. Cowrie gold is reserved for M2 and nothing in
/// M1 may use it: M1 shows nothing that costs anything.
@immutable
class MeetColors {
  const MeetColors({
    required this.background,
    required this.surface,
    required this.love,
    required this.loveGradient,
    required this.onLove,
    required this.loveText,
    required this.badge,
    required this.onBadge,
    required this.verified,
    required this.likeStamp,
    required this.passStamp,
    required this.bubbleTheirs,
    required this.onBubbleTheirs,
    required this.photoScrim,
    required this.chipOnPhoto,
    required this.onPhoto,
    required this.onPhotoMuted,
    required this.cowrieGold,
    required this.statusBackgrounds,
    required this.placeholderGradients,
  });

  /// The page behind every Meet screen (#050B18 on dark).
  final Color background;

  /// Tab bar, sheets and list cards.
  final Color surface;

  /// The heart: on the white like disc, as the unread dot, as a ring.
  final Color love;

  /// Buttons, my chat bubbles, the send button, unseen story rings.
  final List<Color> loveGradient;

  /// Text and icons on [loveGradient] (AA at both stops).
  final Color onLove;

  /// The love colour as text on [background] ("Match!", the active tab).
  final Color loveText;

  /// Unread counts.
  final Color badge;
  final Color onBadge;

  /// The verified tick (a graphic: >= 3:1 on navy and on white).
  final Color verified;

  final Color likeStamp;
  final Color passStamp;
  final Color bubbleTheirs;
  final Color onBubbleTheirs;

  /// Bottom scrim on photo cards: transparent to navy at 95%.
  final List<Color> photoScrim;

  /// Translucent chips on a photo.
  final Color chipOnPhoto;

  /// Text on a photo, above [photoScrim].
  final Color onPhoto;
  final Color onPhotoMuted;

  /// M2 only (Cowries). Unused in M1 on purpose.
  final Color cowrieGold;

  /// The eight text-status backgrounds, `g1` … `g8` (white text, AA).
  final List<List<Color>> statusBackgrounds;

  /// Abstract illustrated stand-ins for photos (mocks, loading, data saver):
  /// never a photograph of a person.
  final List<List<Color>> placeholderGradients;

  static const MeetColors dark = MeetColors(
    background: Color(0xFF050B18),
    surface: Color(0xFF0A1222),
    love: Color(0xFFFF4D2E),
    loveGradient: <Color>[Color(0xFFFF4D2E), Color(0xFFFF7F1F)],
    onLove: Color(0xFF1A0500),
    loveText: Color(0xFFFF7A45),
    badge: Color(0xFFC41A0A),
    onBadge: Color(0xFFFFFFFF),
    verified: Color(0xFF3D8BFF),
    likeStamp: Color(0xFF4ADE9B),
    passStamp: Color(0xFFFF7C96),
    bubbleTheirs: Color(0xFF1F2B45),
    onBubbleTheirs: Color(0xFFF2F3F8),
    photoScrim: <Color>[
      Color(0x00050B18),
      Color(0x99050B18),
      Color(0xF2050B18),
    ],
    chipOnPhoto: Color(0x33FFFFFF),
    onPhoto: Color(0xFFFFFFFF),
    onPhotoMuted: Color(0xFFE3E6F0),
    cowrieGold: Color(0xFFFFD27A),
    statusBackgrounds: _statusBackgrounds,
    placeholderGradients: _placeholders,
  );

  static const MeetColors light = MeetColors(
    background: Color(0xFFFBF7F5),
    surface: Color(0xFFFFFFFF),
    love: Color(0xFFC41A0A),
    loveGradient: <Color>[Color(0xFFB81506), Color(0xFFC24400)],
    onLove: Color(0xFFFFFFFF),
    loveText: Color(0xFFC41A0A),
    badge: Color(0xFFC41A0A),
    onBadge: Color(0xFFFFFFFF),
    verified: Color(0xFF1760C4),
    likeStamp: Color(0xFF127A48),
    passStamp: Color(0xFFB0123E),
    bubbleTheirs: Color(0xFFEFE4DF),
    onBubbleTheirs: Color(0xFF0B1636),
    photoScrim: <Color>[
      Color(0x00050B18),
      Color(0x99050B18),
      Color(0xF2050B18),
    ],
    chipOnPhoto: Color(0x33FFFFFF),
    onPhoto: Color(0xFFFFFFFF),
    onPhotoMuted: Color(0xFFE3E6F0),
    cowrieGold: Color(0xFF8A5800),
    statusBackgrounds: _statusBackgrounds,
    placeholderGradients: _placeholders,
  );

  static const List<List<Color>> _statusBackgrounds = <List<Color>>[
    <Color>[Color(0xFF1D3557), Color(0xFF2F4A73)],
    <Color>[Color(0xFF2A1B4A), Color(0xFF6B2F5C)],
    <Color>[Color(0xFF5A189A), Color(0xFF3A0CA3)],
    <Color>[Color(0xFF9D0208), Color(0xFF6A040F)],
    <Color>[Color(0xFF6B4226), Color(0xFF3A2A0E)],
    <Color>[Color(0xFF1B4332), Color(0xFF2D6A4F)],
    <Color>[Color(0xFF023E8A), Color(0xFF03045E)],
    <Color>[Color(0xFF7A1F5C), Color(0xFFA4133C)],
  ];

  static const List<List<Color>> _placeholders = <List<Color>>[
    <Color>[Color(0xFF1D3557), Color(0xFF3D5A80), Color(0xFF98C1D9)],
    <Color>[Color(0xFF2A1B4A), Color(0xFF6B2F5C), Color(0xFFE8894A)],
    <Color>[Color(0xFF3A0CA3), Color(0xFF7209B7), Color(0xFFC77DFF)],
    <Color>[Color(0xFF1B4332), Color(0xFF2D6A4F), Color(0xFF52B788)],
    <Color>[Color(0xFF3A2A0E), Color(0xFF7F5539), Color(0xFFDDB892)],
    <Color>[Color(0xFF6A040F), Color(0xFF9D0208), Color(0xFFF48C06)],
    <Color>[Color(0xFF03045E), Color(0xFF0077B6), Color(0xFF90E0EF)],
    <Color>[Color(0xFF5C2A4A), Color(0xFFA4133C), Color(0xFFFF8FA3)],
  ];

  /// A status background by its key (`g1` … `g8`), the first for anything
  /// else.
  List<Color> statusBackground(String? key) {
    final i = int.tryParse((key ?? '').replaceFirst('g', '')) ?? 1;
    return statusBackgrounds[(i - 1).clamp(0, statusBackgrounds.length - 1)];
  }
}

extension MeetColorsContext on BuildContext {
  /// Meet's colours for the current brightness.
  MeetColors get meetColors => Theme.of(this).brightness == Brightness.dark
      ? MeetColors.dark
      : MeetColors.light;

  /// A Meet page's own background: see-through over the doodle wallpaper,
  /// [MeetColors.background] everywhere else.
  Color get meetPageColor =>
      Theme.of(this).extension<SuskiiColors>()?.doodleInk != null
      ? Colors.transparent
      : meetColors.background;
}
