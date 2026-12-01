@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:suskii_data/src/mock/meet_contact_filter.dart';
import 'package:test/test.dart';

/// The shared vectors (design §8.2 "Tests"): pgTAP 75 runs the same file
/// against `private.meet_screen_text`, so the mock and the server agree.
void main() {
  final fixture = jsonDecode(
    File('../../contracts/v1/fixtures/meet/contact_filter_cases.json')
        .readAsStringSync(),
  ) as Map<String, dynamic>;
  final cases = (fixture['cases'] as List<dynamic>)
      .cast<Map<String, dynamic>>();
  final sequences = (fixture['sequences'] as List<dynamic>)
      .cast<Map<String, dynamic>>();

  String expected(Map<String, dynamic> step) {
    final expect = step['expect'] as Map<String, dynamic>;
    return '${expect['action']} ${expect['category'] ?? 'null'}';
  }

  test('the fixture is the one pgTAP reads (>= 200 vectors)', () {
    expect(cases.length, greaterThanOrEqualTo(200));
    expect(sequences, isNotEmpty);
  });

  group('vectors', () {
    for (final c in cases) {
      test(c['id'] as String, () {
        final verdict = MeetContactFilter().screen(
          c['text'] as String,
          surface: c['surface'] as String,
        );
        expect(verdict.toString(), expected(c), reason: c['text'] as String);
      });
    }
  });

  group('sequences', () {
    for (final s in sequences) {
      test(s['id'] as String, () {
        final filter = MeetContactFilter();
        var now = DateTime.utc(2026, 12, 3, 12);
        final steps = (s['steps'] as List<dynamic>)
            .cast<Map<String, dynamic>>();
        for (var i = 0; i < steps.length; i++) {
          final step = steps[i];
          now = now.add(
            Duration(minutes: (step['after_minutes'] as num).toInt()),
          );
          final verdict = filter.screen(
            step['text'] as String,
            surface: s['surface'] as String? ?? 'message',
            conversationId: s['id'] as String,
            sender: step['sender'] as String,
            now: now,
          );
          expect(
            verdict.toString(),
            expected(step),
            reason: '${s['id']} step ${i + 1}: ${step['text']}',
          );
        }
      });
    }
  });

  test('the verdict carries rule keys, never a span of the text', () {
    final verdict = MeetContactFilter().screen(
      'call me on 0803 123 4567',
      surface: 'message',
    );
    expect(verdict.blocked, isTrue);
    for (final key in verdict.ruleKeys) {
      expect('call me on 0803 123 4567'.contains(key), isFalse);
    }
  });
}
