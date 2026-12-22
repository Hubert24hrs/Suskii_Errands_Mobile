import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `semantics_tap_test.dart` of the design package, for the errand pages: a
/// Semantics with excludeSemantics drops the tap of what it holds, so it must
/// carry the tap itself. A screen reader otherwise reads out a button that
/// cannot be pressed, which every photo here was.
void main() {
  test('no errand page hides a tap behind excludeSemantics', () {
    final offenders = <String>[];
    for (final area in <String>[
      'customer',
      'provider',
      'shared',
      'verification',
    ]) {
      final files = Directory('lib/features/$area')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'));
      for (final file in files) {
        final source = file.readAsStringSync();
        for (final match in RegExp(r'Semantics\(').allMatches(source)) {
          var depth = 1;
          var end = match.end;
          while (depth > 0 && end < source.length) {
            if (source[end] == '(') depth++;
            if (source[end] == ')') depth--;
            end++;
          }
          final args = source.substring(match.end, end);
          final split = args.indexOf('child:');
          if (split < 0) continue;
          final head = args.substring(0, split);
          if (head.contains('excludeSemantics: true') &&
              !head.contains('onTap:') &&
              RegExp(r'\b(onTap|onPressed|onLongPress)\s*:')
                  .hasMatch(args.substring(split))) {
            final line = '\n'
                .allMatches(source.substring(0, match.start))
                .length;
            offenders.add('${file.path}:${line + 1}');
          }
        }
      }
    }
    expect(offenders, isEmpty);
  });
}
