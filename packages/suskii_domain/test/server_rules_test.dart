@TestOn('vm')
library;

import 'dart:io';

import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The newest definition of a server function, from the migrations: a later
/// one replaces it, and the app has to follow that one.
String _definitionOf(String function) {
  final files =
      Directory('../../supabase/migrations')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.sql'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  final begin = RegExp(
    r'CREATE\s+(OR\s+REPLACE\s+)?FUNCTION\s+'
    '${RegExp.escape(function)}'
    r'\s*\(',
  );
  for (final file in files.reversed) {
    final sql = file.readAsStringSync();
    final found = begin.allMatches(sql).lastOrNull;
    if (found == null) continue;
    final body = sql.indexOf(r'AS $$', found.start);
    return sql.substring(body, sql.indexOf(r'$$;', body));
  }
  fail('no migration defines $function');
}

/// Every quoted text of an SQL text, in order. Two that follow each other on
/// new lines are one to PostgreSQL.
Iterable<String> _quoted(String sql) =>
    RegExp("'([^']*)'").allMatches(sql).map((match) => match.group(1)!);

/// The characters a bracket expression such as `[\u00A0\u2000-\u200A]` names.
Iterable<String> _charactersOf(String brackets) sync* {
  final parts = RegExp(r'\\u([0-9A-F]{4})(?:-\\u([0-9A-F]{4}))?')
      .allMatches(brackets);
  for (final part in parts) {
    final first = int.parse(part.group(1)!, radix: 16);
    final last = int.parse(part.group(2) ?? part.group(1)!, radix: 16);
    for (var code = first; code <= last; code++) {
      yield String.fromCharCode(code);
    }
  }
}

/// Two rules stand on the server and in the app. The app reads them from no
/// answer of the server, so this is where they are held together.
void main() {
  test('"Issued by" lists exactly the countries the server takes', () {
    final codes = _quoted(_definitionOf('private.iso_country_code'))
        .expand((text) => text.trim().split(RegExp(' +')))
        .where((word) => word.isNotEmpty)
        .toList();
    // Not one word of the list may escape the reading above.
    expect(codes, everyElement(matches(r'^[A-Z]{2}$')));
    expect(codes, hasLength(greaterThan(200)));
    expect(codes.toSet(), hasLength(codes.length));

    expect(
      issuingCountries.map((country) => country.code).toSet(),
      codes.toSet(),
    );
    expect(issuingCountries, hasLength(codes.length));
  });

  test('a number loses in the app what it loses on the server', () {
    final dropped = <String>[
      ..._charactersOf(_definitionOf('private.without_invisible')),
      ..._charactersOf(_definitionOf('private.check_id_number')),
    ];
    // The invisible characters and the spaces and dashes of other scripts.
    expect(dropped, containsAll(<String>['\u200B', '\uFEFF', '\u00A0', '–']));
    expect(dropped.length, greaterThan(50));
    for (final character in <String>[...dropped, ' ', '\t', '\n', '.', '/']) {
      expect(
        cleanIdNumber('12${character}34'),
        '1234',
        reason: 'U+${character.codeUnitAt(0).toRadixString(16)}',
      );
    }
    expect(cleanIdNumber('12-34'), '1234');
    expect(_definitionOf('private.normalise_identifier'), contains('./-'));
  });
}
