import 'meet_nfkc_ascii.dart';

/// A Dart port of `private.meet_screen_text`, the Meet contact filter
/// (design §8.2; migration `20261126120300_meet_v5_safety`, statuses rules
/// from `…120600`), so the mocks refuse what the server refuses. It is
/// tested against the same vectors as pgTAP 75
/// (`contracts/v1/fixtures/meet/contact_filter_cases.json`); where the two
/// disagree, the SQL is right and this is the bug.
///
/// It is a mock: the server screens every send whatever an app does, and
/// the app never shows a person which words matched (that teaches evasion).
class MeetContactFilter {
  MeetContactFilter({this.minDigits = 7});

  /// `meet.contact_filter.min_digits`, clamped to 6..9 as the server does.
  final int minDigits;

  /// One sender's trailing digits per conversation (§8.2 step 4).
  final Map<String, _Tail> _tails = <String, _Tail>{};

  /// How long a tail joins the next message.
  Duration tailWindow = const Duration(minutes: 10);

  static const List<String> surfaces = <String>[
    'message',
    'bio',
    'first_name',
    'prompt',
    'status',
    'game_answer',
    'reach_note',
  ];

  /// Screens [text] on [surface]. With [conversationId] and [sender] (a
  /// message), the sender's tail joins it and the new tail is kept: the
  /// trailing run when the message is delivered, nothing when it is blocked.
  MeetScreenVerdict screen(
    String text, {
    required String surface,
    String? conversationId,
    String? sender,
    DateTime? now,
  }) {
    if (!surfaces.contains(surface) ||
        (conversationId != null && sender == null) ||
        text.length > 4000) {
      throw ArgumentError('ERR_INVALID_ARGUMENT');
    }
    final at = now ?? DateTime.now();
    final min = minDigits.clamp(6, 9);
    final norm = normalise(text);
    final digits = norm
        .replaceAll(RegExp(r'(?<=[0-9])o|o(?=[0-9])'), '0')
        .replaceAll(RegExp(r'(?<=[0-9])[il|]|[il|](?=[0-9])'), '1');
    final terms = ' ${norm.replaceAll(RegExp('[^a-z0-9]+'), ' ').trim()} ';
    final marked = _marked(norm);

    final contact = <String>[];
    String? tailDigits;
    var tailShaped = false;
    final tailKey = conversationId == null ? null : '$conversationId|$sender';
    if (tailKey != null) {
      final tail = _tails[tailKey];
      if (tail != null && at.difference(tail.at) < tailWindow) {
        tailDigits = tail.digits;
        tailShaped = tail.shaped;
      }
    }
    final runs = digitRuns(digits, tail: tailDigits, tailShaped: tailShaped);
    if (runs.longest >= min) contact.add('digit_run');
    if (RegExp(r'0[789][01][0-9]{8}').hasMatch(runs.longestDigits)) {
      contact.add('ng_mobile');
    }
    if (RegExp(r'234[789][01][0-9]{8}').hasMatch(runs.longestDigits)) {
      contact.add('ng_mobile_234');
    }
    if (runs.longestDigits.length == 10 &&
        RegExp(' (account|acct) ').hasMatch(terms)) {
      contact.add('nuban');
    }

    if (RegExp(r'[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}')
            .hasMatch(norm) ||
        RegExp(
          r'[a-z0-9._%+-]+( *@ *| *\( *at *\) *| *\[ *at *\] *| +at +)[a-z0-9-]+(\.| *\( *dot *\) *| *\[ *dot *\] *| +dot +)(com|net|org|ng|me|io|co|uk|us|info|biz|edu|xyz|app|live)' +
              _wordEnd,
          unicode: true,
        ).hasMatch(norm)) {
      contact.add('email');
    }
    if (RegExp(r'(https?://|www\.)').hasMatch(norm) ||
        RegExp(
          _wordStart +
              r'[a-z0-9-]+(\.| dot )(com|net|org|ng|me|io|co|app|ly|link|ee|gg|tv)' +
              _wordEnd,
          unicode: true,
        ).hasMatch(norm)) {
      contact.add('link');
    }

    final block = <String>[];
    final blockCat = <String>[];
    final hold = <String>[];
    final holdCat = <String>[];
    var platform = false;
    for (final rule in _rules) {
      if (!rule.surfaces.contains(surface)) continue;
      final alt = rule.terms
          .map((t) => t.replaceAll(RegExp('[^a-z0-9]+'), ' ').trim())
          .join('|');
      var hit = false;
      switch (rule.kind) {
        case _Kind.term:
        case _Kind.termMoney:
          hit =
              RegExp(' ($alt) ').hasMatch(terms) &&
              (rule.kind == _Kind.term ||
                  RegExp('[0-9]').hasMatch(digits) ||
                  terms.contains(' send '));
        case _Kind.platform:
          if (RegExp(' ($alt) ([^ ]+ ){0,2}#h# ').hasMatch(marked) ||
              RegExp(' #h# ([^ ]+ ){0,2}($alt) ').hasMatch(marked)) {
            contact.add('handle');
          } else if (RegExp(' ($alt) ').hasMatch(terms)) {
            platform = true;
          }
        case _Kind.contactPhrase:
          if (RegExp(' ($alt) ([^ ]+ ){0,2}#h# ').hasMatch(marked)) {
            contact.add('handle');
          }
        case _Kind.mailProvider:
          if (RegExp(' ($alt) ([^ ]+ ){0,2}#h# ').hasMatch(marked) ||
              RegExp(' #h# ([^ ]+ ){0,2}($alt) ').hasMatch(marked)) {
            contact.add('email');
          }
      }
      if (hit && rule.block) {
        block.add(rule.key);
        blockCat.add(rule.category);
      } else if (hit) {
        hold.add(rule.key);
        holdCat.add(rule.category);
      }
    }

    final MeetScreenVerdict verdict;
    if (contact.isNotEmpty) {
      verdict = MeetScreenVerdict(
        action: 'block',
        category: 'contact',
        ruleKeys: (contact.toSet().toList()..sort()),
      );
    } else if (block.isNotEmpty) {
      verdict = MeetScreenVerdict(
        action: 'block',
        category: _order.firstWhere(blockCat.contains),
        ruleKeys: block,
      );
    } else if (hold.isNotEmpty) {
      verdict = MeetScreenVerdict(
        action: 'hold',
        category: _order.firstWhere(holdCat.contains),
        ruleKeys: hold,
      );
    } else if (platform) {
      verdict = const MeetScreenVerdict(
        action: 'allow',
        category: 'platform',
        ruleKeys: <String>['platform_mention'],
      );
    } else {
      verdict = const MeetScreenVerdict(action: 'allow');
    }

    if (tailKey != null) {
      final next = verdict.action == 'block' ? null : runs.trailingDigits;
      if (next == null || next.isEmpty) {
        _tails.remove(tailKey);
      } else {
        _tails[tailKey] = _Tail(
          next.length > 12 ? next.substring(next.length - 12) : next,
          runs.trailingShaped,
          at,
        );
      }
    }
    return verdict;
  }

  /// Forgets every tail (a test helper; the server sweeps them daily).
  void reset() => _tails.clear();

  // -------------------------------------------------------------------------
  // Normalisation (`private.meet_normalise_text`).
  // -------------------------------------------------------------------------

  static final RegExp _ignorable = RegExp(
    '[\u{AD}\u{34F}\u{61C}\u{115F}\u{1160}\u{17B4}\u{17B5}\u{180B}-\u{180F}\u{200B}-\u{200F}'
    '\u{202A}-\u{202E}\u{2060}-\u{206F}\u{3164}\u{FE00}-\u{FE0F}\u{FEFF}\u{FFA0}\u{FFF0}-\u{FFF8}'
    '\u{1BCA0}-\u{1BCA3}\u{1D173}-\u{1D17A}\u{E0000}-\u{E0FFF}\u{20DD}-\u{20E4}]',
    unicode: true,
  );

  static const String _lookalikeFrom =
      '\u{410}\u{412}\u{415}\u{41A}\u{41C}\u{41D}\u{41E}\u{420}\u{421}\u{422}\u{425}'
      '\u{405}\u{406}\u{408}\u{430}\u{435}\u{43E}\u{440}\u{441}\u{443}\u{445}\u{4BB}'
      '\u{456}\u{458}\u{455}\u{501}\u{51B}\u{51D}\u{43A}\u{43C}\u{442}\u{432}\u{43D}'
      '\u{4AF}\u{391}\u{392}\u{395}\u{396}\u{397}\u{399}\u{39A}\u{39C}\u{39D}\u{39F}'
      '\u{3A1}\u{3A4}\u{3A5}\u{3A7}\u{3B1}\u{3B5}\u{3B9}\u{3BA}\u{3BD}\u{3BF}\u{3C1}'
      '\u{3C4}\u{3C5}\u{3C7}\u{131}\u{261}';
  static const String _lookalikeTo =
      'abekmhopctxsijaeopcyxhijsdqwkmtbhyabezhikmnoptyxaeikvoptuxig';

  static final Map<int, int> _lookalikes = <int, int>{
    for (var i = 0; i < _lookalikeFrom.length; i++)
      _lookalikeFrom.codeUnitAt(i): _lookalikeTo.codeUnitAt(i),
  };

  static final RegExp _apostrophes = RegExp(
    "['\u{60}\u{B4}\u{2018}\u{2019}\u{2BC}]",
  );

  /// NFKC (to ASCII, see [kNfkcAsciiRuns]), strip the default-ignorable code
  /// points, lower-case ASCII (the server's C-locale `lower()`), fold the
  /// Cyrillic and Greek look-alikes, and drop apostrophes.
  static String normalise(String text) {
    final folded = StringBuffer();
    for (final rune in text.runes) {
      folded.write(_nfkc(rune));
    }
    final stripped = folded.toString().replaceAll(_ignorable, '');
    final out = StringBuffer();
    for (final rune in stripped.runes) {
      var r = rune;
      if (r >= 0x41 && r <= 0x5A) r += 0x20;
      out.writeCharCode(_lookalikes[r] ?? r);
    }
    return out.toString().replaceAll(_apostrophes, '');
  }

  static String _nfkc(int rune) {
    if (rune < 0x80) return String.fromCharCode(rune);
    final multi = kNfkcAsciiMulti[rune];
    if (multi != null) return multi;
    // The runs are sorted by their first code point: binary search.
    var lo = 0;
    var hi = kNfkcAsciiRuns.length ~/ 3 - 1;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      final first = kNfkcAsciiRuns[mid * 3];
      final last = kNfkcAsciiRuns[mid * 3 + 1];
      if (rune < first) {
        hi = mid - 1;
      } else if (rune > last) {
        lo = mid + 1;
      } else {
        return String.fromCharCode(kNfkcAsciiRuns[mid * 3 + 2] + rune - first);
      }
    }
    return String.fromCharCode(rune);
  }

  // Postgres's \m and \M: a word is letters, digits and underscore.
  static const String _wordStart = r'(?<![\p{L}\p{N}_])(?=[\p{L}\p{N}_])';
  static const String _wordEnd = r'(?<=[\p{L}\p{N}_])(?![\p{L}\p{N}_])';

  /// Tokens that keep @, dot and underscore, each handle-shaped one written
  /// as `#h#`.
  static String _marked(String norm) {
    final parts = <String>[];
    for (final m in RegExp(r'(@?[a-z0-9._]+)').allMatches(norm)) {
      final token = m.group(1)!;
      final at = token.startsWith('@');
      var core = _trimChar(token, '.');
      while (core.startsWith('@')) {
        core = core.substring(1);
      }
      if (core.isEmpty) continue;
      final handle =
          core.length >= 3 &&
          core.length <= 30 &&
          (RegExp('[._]').hasMatch(core) ||
              (RegExp('[a-z]').hasMatch(core) &&
                  RegExp('[0-9]').hasMatch(core)) ||
              at) &&
          !RegExp(
            r'^[0-9]+(am|pm|st|nd|rd|th|s|k|m|cm|km|kg|yrs?|yo|hrs?|mins?)$',
          ).hasMatch(core);
      parts.add(handle ? '#h#' : core);
    }
    return ' ${parts.join(' ')} ';
  }

  static String _trimChar(String s, String c) {
    var start = 0;
    var end = s.length;
    while (start < end && s[start] == c) {
      start++;
    }
    while (end > start && s[end - 1] == c) {
      end--;
    }
    return s.substring(start, end);
  }

  // -------------------------------------------------------------------------
  // The digit stream (`private.meet_digit_runs`).
  // -------------------------------------------------------------------------

  /// Number words: digit and whether the word is ambiguous (counts only
  /// beside two unambiguous digits). Every row is `[A]` (OD-50).
  static const Map<String, (String, bool)> numberWords =
      <String, (String, bool)>{
        'zero': ('0', false),
        'oh': ('0', false),
        'one': ('1', false),
        'two': ('2', false),
        'three': ('3', false),
        'four': ('4', false),
        'five': ('5', false),
        'six': ('6', false),
        'seven': ('7', false),
        'eight': ('8', false),
        'nine': ('9', false),
        'o': ('0', true),
        'won': ('1', true),
        'to': ('2', true),
        'too': ('2', true),
        'for': ('4', true),
        'ate': ('8', true),
        'tree': ('3', false),
        'odo': ('0', false),
        'ookan': ('1', false),
        'okan': ('1', false),
        'eeji': ('2', false),
        'eeta': ('3', false),
        'eerin': ('4', false),
        'aarun': ('5', false),
        'eefa': ('6', false),
        'eeje': ('7', false),
        'eejo': ('8', false),
        'eesan': ('9', false),
        'efu': ('0', false),
        'otu': ('1', false),
        'abuo': ('2', false),
        'ato': ('3', false),
        'ano': ('4', false),
        'ise': ('5', false),
        'isii': ('6', false),
        'asaa': ('7', false),
        'asato': ('8', false),
        'itoolu': ('9', false),
        'sifili': ('0', false),
        'daya': ('1', false),
        'biyu': ('2', false),
        'uku': ('3', false),
        'hudu': ('4', false),
        'biyar': ('5', false),
        'shida': ('6', false),
        'bakwai': ('7', false),
        'takwas': ('8', false),
        'tara': ('9', false),
      };

  // The tokeniser. Postgres matches an alternation leftmost-longest; a
  // backtracking engine takes the first branch that matches, so the branches
  // are ordered so the first one that can match is also the longest.
  static final RegExp _token = RegExp(
    r'((?<![0-9])[0-9]{1,2}:[0-9]{2}(?![0-9])'
    r'|[₦$£€] ?[0-9]{1,3}(?:,[0-9]{3})+(?![0-9])'
    r'|[₦$£€] ?[0-9]+'
    r'|(?<=[0-9])[a-z]{1,2}[0-9]'
    r'|[a-z]+'
    r'|[0-9]'
    r'|[-–—~])',
  );

  /// The longest run of digits, and the trailing run with whether it is a
  /// lone time or price. See the SQL for the rules this mirrors.
  static MeetDigitRuns digitRuns(
    String text, {
    String? tail,
    bool tailShaped = false,
  }) {
    // Tokens: d digit, a ambiguous word, w word, m double/triple, t time,
    // p price, q a tail that was a lone time or price.
    final kind = <String>[];
    final val = <String>[];
    final rng = <bool>[];
    var range = false;
    if (tail != null && RegExp(r'^[0-9]{1,12}$').hasMatch(tail)) {
      kind.add(tailShaped ? 'q' : 'd');
      val.add(tail);
      rng.add(false);
    }
    void push(String k, String v) {
      kind.add(k);
      val.add(v);
      rng.add(range);
      range = false;
    }

    for (final m in _token.allMatches(text)) {
      final tok = m.group(1)!;
      if (RegExp(r'^[0-9]$').hasMatch(tok)) {
        push('d', tok);
      } else if (RegExp(r'^[-–—~]$').hasMatch(tok)) {
        range = true;
      } else if (RegExp(r'^[0-9]{1,2}:[0-9]{2}$').hasMatch(tok)) {
        final parts = tok.split(':');
        if (int.parse(parts[0]) <= 23 && int.parse(parts[1]) <= 59) {
          push('t', tok.replaceAll(':', ''));
        } else {
          for (final ch in tok.replaceAll(':', '').split('')) {
            push('d', ch);
          }
        }
      } else if (RegExp(r'^[a-z]{1,2}[0-9]$').hasMatch(tok)) {
        final word = numberWords[tok.substring(0, tok.length - 1)];
        if (word != null) push(word.$2 ? 'a' : 'd', word.$1);
        push('d', tok.substring(tok.length - 1));
      } else if (RegExp(r'^[a-z]+$').hasMatch(tok)) {
        final word = numberWords[tok];
        if (tok == 'double' || tok == 'triple') {
          push('m', tok == 'double' ? '2' : '3');
        } else if (word == null) {
          push('w', '');
        } else {
          push(word.$2 ? 'a' : 'd', word.$1);
        }
      } else {
        push('p', tok.replaceAll(RegExp('[^0-9]'), ''));
      }
    }

    // "double"/"triple" before a digit repeat it; anywhere else, a word.
    final k2 = <String>[];
    final v2 = <String>[];
    final r2 = <bool>[];
    var i = 0;
    while (i < kind.length) {
      if (kind[i] == 'm') {
        if (i < kind.length - 1 && kind[i + 1] == 'd') {
          k2.add('d');
          v2.add(val[i + 1] * int.parse(val[i]));
          r2.add(rng[i]);
          i += 2;
          continue;
        }
        k2.add('w');
        v2.add('');
      } else {
        k2.add(kind[i]);
        v2.add(val[i]);
      }
      r2.add(rng[i]);
      i++;
    }

    // Ambiguous words, judged against the unambiguous digits as they were.
    final n = k2.length;
    final k3 = List<String>.of(k2);
    for (var j = 0; j < n; j++) {
      if (k2[j] != 'a') continue;
      final left = j > 0 && k2[j - 1] == 'd';
      final right = j < n - 1 && k2[j + 1] == 'd';
      k3[j] =
          (left && right) ||
              (left && j > 1 && k2[j - 2] == 'd') ||
              (right && j < n - 2 && k2[j + 2] == 'd')
          ? 'd'
          : 'w';
    }
    final endsInDigit = n > 0 && k3[n - 1] != 'w';

    // Groups (tokens with no word between), words before each, lone shapes.
    k3.add('w');
    v2.add('');
    r2.add(false);
    final gDig = <String>[];
    final gWords = <int>[];
    final gShaped = <bool>[];
    var tk = <String>[];
    var tv = <String>[];
    var tr = <bool>[];
    var gStart = 0;
    var wordsSince = 0;
    for (var j = 0; j <= n; j++) {
      if (k3[j] != 'w') {
        if (tk.isEmpty) gStart = wordsSince;
        tk.add(k3[j]);
        tv.add(v2[j]);
        tr.add(r2[j]);
      } else {
        if (tk.length == 2 &&
            (tk[0] == 't' || tk[0] == 'p') &&
            tk[1] == tk[0] &&
            tr[1]) {
          gDig
            ..add(tv[0])
            ..add(tv[1]);
          gWords
            ..add(gStart)
            ..add(1);
          gShaped
            ..add(true)
            ..add(true);
          wordsSince = 0;
        } else if (tk.isNotEmpty) {
          gDig.add(tv.join());
          gWords.add(gStart);
          gShaped.add(
            tk.length == 1 && (tk[0] == 't' || tk[0] == 'p' || tk[0] == 'q'),
          );
          wordsSince = 0;
        }
        tk = <String>[];
        tv = <String>[];
        tr = <bool>[];
        wordsSince++;
      }
    }

    // Runs: a group joins the one before across exactly one word, unless
    // either is a lone time or price.
    var longest = 0;
    var longestDigits = '';
    var chain = '';
    for (var j = 0; j < gDig.length; j++) {
      if (j > 0 && gWords[j] == 1 && !gShaped[j - 1] && !gShaped[j]) {
        chain += gDig[j];
      } else {
        chain = gDig[j];
      }
      if (chain.length > longest) {
        longest = chain.length;
        longestDigits = chain;
      }
    }
    String? trailing;
    var trailingShaped = false;
    if (endsInDigit && gDig.isNotEmpty) {
      trailing = chain.length > 12 ? chain.substring(chain.length - 12) : chain;
      trailingShaped = gShaped.last;
    }
    return MeetDigitRuns(
      longest: longest,
      longestDigits: longestDigits,
      trailingDigits: trailing,
      trailingShaped: trailingShaped,
    );
  }

  // -------------------------------------------------------------------------
  // The rules (`meet_text_rules` as seeded, with M1-PR7's underage surfaces).
  // -------------------------------------------------------------------------

  static const List<String> _order = <String>[
    'solicitation',
    'scam',
    'sexual',
    'underage',
    'harassment',
  ];

  static const List<String> _everywhere = <String>[
    'message',
    'reach_note',
    'bio',
    'first_name',
    'prompt',
    'status',
    'game_answer',
  ];

  static const List<String> _profileText = <String>['bio', 'prompt'];

  static const List<String> _underageText = <String>[
    'bio',
    'prompt',
    'status',
    'game_answer',
  ];

  static final List<_Rule> _rules = (<_Rule>[
    const _Rule(
      'asking_for_money',
      'solicitation',
      _Kind.term,
      <String>[
        'pay me',
        'send me money',
        'send money first',
        'transport fare',
        'tf first',
        'allowance',
        'send gift first',
      ],
      true,
      _everywhere,
    ),
    const _Rule(
      'bank_details',
      'scam',
      _Kind.term,
      <String>['bank details', 'account number'],
      true,
      _everywhere,
    ),
    const _Rule(
      'contact_phrases',
      'contact',
      _Kind.contactPhrase,
      <String>[
        'my number',
        'call me on',
        'text me on',
        'dm me',
        'add me on',
        'hit me up on',
        'reach me on',
        'chat me on',
        'find me on',
      ],
      true,
      _everywhere,
    ),
    const _Rule(
      'gift_card_scam',
      'scam',
      _Kind.term,
      <String>['gift card', 'itunes card', 'steam card'],
      true,
      _everywhere,
    ),
    const _Rule(
      'hookup',
      'sexual',
      _Kind.term,
      <String>['hookup'],
      false,
      _profileText,
    ),
    const _Rule(
      'investment_pitch',
      'scam',
      _Kind.term,
      <String>['investment', 'forex', 'crypto', 'usdt', 'bitcoin'],
      false,
      _profileText,
    ),
    const _Rule(
      'mail_providers',
      'contact',
      _Kind.mailProvider,
      <String>[
        'gmail',
        'yahoo',
        'ymail',
        'outlook',
        'hotmail',
        'icloud',
        'proton',
      ],
      true,
      _everywhere,
    ),
    const _Rule(
      'money_app_request',
      'scam',
      _Kind.termMoney,
      <String>['opay', 'palmpay', 'moniepoint', 'kuda'],
      true,
      _everywhere,
    ),
    const _Rule(
      'parental_curfew',
      'underage',
      _Kind.term,
      <String>[
        'my mum wont let me',
        'my mom wont let me',
        'my parents wont let me',
      ],
      false,
      _underageText,
    ),
    const _Rule(
      'platform_words',
      'platform',
      _Kind.platform,
      <String>[
        'whatsapp',
        'whats app',
        'watsapp',
        'wassap',
        'wa',
        'telegram',
        'tg',
        'instagram',
        'insta',
        'ig',
        'snapchat',
        'snap',
        'sc',
        'facebook',
        'fb',
        'messenger',
        'tiktok',
        'twitter',
        'signal',
        'imo',
        'wechat',
        'viber',
      ],
      true,
      _everywhere,
    ),
    const _Rule(
      'school_class',
      'underage',
      _Kind.term,
      <String>[
        'jss',
        'jss1',
        'jss2',
        'jss3',
        'jss 1',
        'jss 2',
        'jss 3',
        'ss1',
        'ss2',
        'ss3',
        'ss 1',
        'ss 2',
        'ss 3',
        'sss1',
        'sss2',
        'sss3',
        'waec',
        'neco',
        'secondary school',
      ],
      false,
      _underageText,
    ),
    const _Rule(
      'sponsorship',
      'solicitation',
      _Kind.term,
      <String>['sponsor', 'runs', 'aristo', 'generous', 'spoil me'],
      false,
      _profileText,
    ),
    const _Rule(
      'sugar_dating',
      'solicitation',
      _Kind.term,
      <String>[
        'sugar daddy',
        'sugar mummy',
        'sugar mommy',
        'sugar baby',
        'sugardaddy',
        'sugarmummy',
        'sugarmommy',
        'sugarbaby',
      ],
      true,
      _everywhere,
    ),
    const _Rule(
      'transactional_sex',
      'sexual',
      _Kind.term,
      <String>['sex for money', 'escort', 'price list'],
      true,
      _everywhere,
    ),
    _Rule(
      'written_minor_age',
      'underage',
      _Kind.term,
      <String>[
        for (var a = 10; a <= 17; a++) ...<String>[
          'im $a',
          '$a years old',
          '$a year old',
          '${a}yrs',
          '$a yrs',
          '${a}yo',
          'age $a',
          'aged $a',
        ],
      ],
      false,
      _underageText,
    ),
  ]..sort((a, b) => a.key.compareTo(b.key)));
}

/// `{action: allow|hold|block, category, rule_keys[]}`.
class MeetScreenVerdict {
  const MeetScreenVerdict({
    required this.action,
    this.category,
    this.ruleKeys = const <String>[],
  });

  final String action;
  final String? category;
  final List<String> ruleKeys;

  bool get blocked => action == 'block';
  bool get held => action == 'hold';

  @override
  String toString() => '$action ${category ?? 'null'}';
}

class MeetDigitRuns {
  const MeetDigitRuns({
    required this.longest,
    required this.longestDigits,
    this.trailingDigits,
    this.trailingShaped = false,
  });

  final int longest;
  final String longestDigits;
  final String? trailingDigits;
  final bool trailingShaped;
}

enum _Kind { term, termMoney, platform, contactPhrase, mailProvider }

class _Rule {
  const _Rule(
    this.key,
    this.category,
    this.kind,
    this.terms,
    this.block,
    this.surfaces,
  );

  final String key;
  final String category;
  final _Kind kind;
  final List<String> terms;
  final bool block;
  final List<String> surfaces;
}

class _Tail {
  _Tail(this.digits, this.shaped, this.at);

  final String digits;
  final bool shaped;
  final DateTime at;
}
