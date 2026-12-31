import 'package:freezed_annotation/freezed_annotation.dart';

part 'id_type.freezed.dart';

/// The kinds of ID offered when the pack names none (an older server):
/// Nigeria's three.
const List<String> fallbackIdTypes = <String>[
  'nin',
  'passport',
  'drivers_licence',
];

/// The kinds the apps have words of their own for, as the packs write them
/// ([isKnownIdType]). Any other kind is offered only with the server's words
/// ([IdTypeDetails.canStandAlone]).
const Set<String> knownIdTypes = <String>{
  'nin',
  'bvn',
  'voters_card',
  'drivers_licence',
  'passport',
  'national_id',
  'ghana_card',
  'sa_id',
  'resident_id',
  'refugee_id',
};

/// Whether the apps have words for [idType]. Only the letters count, as on
/// the server (`private.canonical_id_type`): `votersCard` is `voters_card`.
bool isKnownIdType(String idType) {
  String letters(String kind) =>
      kind.toLowerCase().replaceAll(RegExp('[^a-z]'), '');
  return knownIdTypes.any((String kind) => letters(kind) == letters(idType));
}

/// The kinds that another country than the account's own may have issued. The
/// form says which one it was, and `submit_identity` looks at it for these
/// two only.
const Set<String> idTypesWithIssuingCountry = <String>{
  'passport',
  'drivers_licence',
};

/// The keyboard a number is typed with.
enum IdKeyboard { digits, text }

/// What the server says about one kind of ID
/// (`countries.config.client.id_type_details`), to be shown in place of the
/// app's own words. Null where it says nothing.
@freezed
abstract class IdTypeDetails with _$IdTypeDetails {
  const factory IdTypeDetails({
    String? label,
    String? numberLabel,
    String? numberHint,
    IdKeyboard? keyboard,

    /// Whether a picture belongs to this kind. Only the server's `none` takes
    /// it away, and no path is sent then.
    @Default(true) bool needsPhoto,

    /// What to photograph.
    String? photoHint,
  }) = _IdTypeDetails;

  const IdTypeDetails._();

  /// Enough to offer a kind the app has no words for.
  bool get canStandAlone => label != null && numberLabel != null;
}

/// Reads `id_type_details`, one entry for each kind. It comes with the answer
/// the app starts on, so nothing that stands in it may throw: what cannot be
/// read is left out, and the app's own words stay.
Map<String, IdTypeDetails> idTypeDetailsFromWire(Object? value) {
  if (value is! Map<Object?, Object?>) return const <String, IdTypeDetails>{};
  return <String, IdTypeDetails>{
    for (final entry in value.entries)
      if ((entry.key, entry.value) case (
        final String kind,
        final Map<Object?, Object?> said,
      ))
        kind: IdTypeDetails(
          label: _text(said['label']),
          numberLabel: _text(said['number_label']),
          numberHint: _text(said['number_hint']),
          keyboard: switch (said['keyboard']) {
            'digits' => IdKeyboard.digits,
            'text' => IdKeyboard.text,
            _ => null,
          },
          needsPhoto: said['photo'] != 'none',
          photoHint: _text(said['photo_hint']),
        ),
  };
}

/// The same back in the server's form.
Map<String, Object?> idTypeDetailsToWire(Map<String, IdTypeDetails> details) =>
    <String, Object?>{
      for (final MapEntry(key: kind, value: said) in details.entries)
        kind: <String, Object?>{
          'label': ?said.label,
          'number_label': ?said.numberLabel,
          'number_hint': ?said.numberHint,
          'keyboard': ?said.keyboard?.name,
          'photo': said.needsPhoto ? 'required' : 'none',
          'photo_hint': ?said.photoHint,
        },
    };

/// A text that says something. A blank one is no text.
String? _text(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}

/// An ID number without what is no part of it, as the server drops it
/// (`private.check_id_number`): spaces and dashes of every kind, dots,
/// slashes, and the characters that show nothing and come along with a copied
/// text.
String cleanIdNumber(String typed) => typed.replaceAll(_notPartOfANumber, '');

final RegExp _notPartOfANumber = RegExp(
  r'[\u00AD\u034F\u061C\u115F\u1160\u17B4\u17B5\u180B-\u180F\u200B-\u200F'
  r'\u202A-\u202E\u2060-\u206F\u3164\uFE00-\uFE0F\uFEFF\uFFA0'
  r'\u00A0\u1680\u2000-\u200A\u2010-\u2015\u202F\u205F\u2212\u3000'
  r'\s./-]',
);
