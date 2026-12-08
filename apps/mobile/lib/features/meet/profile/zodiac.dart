/// Star-sign compatibility, for fun (owner decision 2026-12-06: Love, Fun
/// and Friendship, never anything sexual). Deterministic: the same two
/// signs always give the same three numbers, on every phone, with no
/// server call. Built from the four classical elements: two signs of one
/// element, or of complementary elements (fire with air, earth with
/// water), score high; the rest lower; a small fixed nudge per pair keeps
/// every pair from looking alike.
library;

enum _Element { fire, earth, air, water }

const List<String> _signs = <String>[
  'aries',
  'taurus',
  'gemini',
  'cancer',
  'leo',
  'virgo',
  'libra',
  'scorpio',
  'sagittarius',
  'capricorn',
  'aquarius',
  'pisces',
];

_Element _element(int i) => _Element.values[i % 4];

/// Base scores for (love, fun, friendship) by element pair.
(int, int, int) _base(_Element a, _Element b) {
  if (a == b) return (85, 80, 90);
  final pair = <_Element>{a, b};
  bool are(_Element x, _Element y) => pair.contains(x) && pair.contains(y);
  if (are(_Element.fire, _Element.air) || are(_Element.earth, _Element.water)) {
    return (80, 85, 80);
  }
  if (are(_Element.fire, _Element.earth)) return (55, 60, 60);
  if (are(_Element.fire, _Element.water)) return (45, 55, 55);
  if (are(_Element.air, _Element.water)) return (50, 60, 60);
  return (50, 50, 65); // air and earth
}

/// Love, fun and friendship, each 30 to 99, for two signs; null when
/// either is unknown.
({int love, int fun, int friendship})? zodiacCompatibility(
  String? a,
  String? b,
) {
  final i = _signs.indexOf(a ?? '');
  final j = _signs.indexOf(b ?? '');
  if (i < 0 || j < 0) return null;
  final (love, fun, friendship) = _base(_element(i), _element(j));
  // Symmetric in the two signs, so A with B is B with A.
  final nudge = ((i + j) * 7 + (i * j) % 5) % 9 - 4;
  int clamp(int v) => v.clamp(30, 99);
  return (
    love: clamp(love + nudge),
    fun: clamp(fun - nudge ~/ 2),
    friendship: clamp(friendship + nudge ~/ 3),
  );
}
