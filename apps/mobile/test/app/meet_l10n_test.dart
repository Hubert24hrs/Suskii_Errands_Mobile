import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/error_l10n.dart';
import 'package:suskii_mobile/app/meet_labels.dart';

/// Meet v5 M1-PR10: every ERR_MEET_* code in the contract has its own
/// message, and every key the server or the catalogue sends has a label,
/// in English.
void main() {
  final codes =
      (jsonDecode(
            File('../../contracts/v1/error-codes/codes.json')
                .readAsStringSync(),
          ) as Map<String, dynamic>)['codes']
          as List<dynamic>;
  final meetCodes = <String>[
    for (final c in codes.cast<Map<String, dynamic>>())
      if ((c['code'] as String).startsWith('ERR_MEET_')) c['code'] as String,
  ]..sort();

  for (final locale in <String>['en']) {
    final l10n = lookupAppLocalizations(Locale(locale));

    test('$locale: every ERR_MEET_* code has a message of its own', () {
      expect(meetCodes, isNotEmpty);
      for (final code in meetCodes) {
        final message = localizedError(l10n, AppError(code));
        expect(message, isNot(l10n.errUnknown), reason: code);
        if (!code.endsWith('_REPORT_NOT_FOUND') &&
            !code.endsWith('_SUSPENSION_NOT_FOUND')) {
          // Staff-only lookups share the "not found" family; the rest are
          // things a member can act on, so each says what to do.
          expect(message, isNot(l10n.errNotFound), reason: code);
        }
      }
    });

    test('$locale: every server Meet notification key has words', () {
      const keys = <String>[
        'like',
        'super_interest',
        'wink',
        'poke',
        'match',
        'match_reminder',
        'message',
        'warning',
        'suspended',
        'lifted',
      ];
      for (final k in keys) {
        expect(
          MeetLabels.notification(l10n, 'notification.meet.$k.title'),
          isNotNull,
          reason: k,
        );
        expect(
          MeetLabels.notification(l10n, 'notification.meet.$k.body'),
          isNotNull,
          reason: k,
        );
      }
      for (final k in <String>[
        'verification.title',
        'verification.approved',
        'verification.rejected',
        'review.title',
        'review.upheld',
        'review.overturned',
      ]) {
        expect(
          MeetLabels.notification(l10n, 'notification.meet.$k'),
          isNotNull,
          reason: k,
        );
      }
    });

    test('$locale: every catalogue interest and prompt has a label', () async {
      final mine = await MockMeetProfileRepository(
        MockDatabase()..meet.v5 = true,
        MockBehavior(latency: Duration.zero),
      ).getMyProfile();
      expect(mine.catalogue.interests, hasLength(30));
      for (final key in mine.catalogue.interests) {
        expect(MeetLabels.interest(l10n, key), isNot(key), reason: key);
      }
      for (final key in mine.catalogue.prompts) {
        expect(
          MeetLabels.prompt(l10n, key),
          isNot(key.replaceAll('_', ' ')),
          reason: key,
        );
      }
    });

    test('$locale: bands, reasons and poses are all named', () {
      for (final b in DistanceBand.values) {
        expect(MeetLabels.band(l10n, b), isNotEmpty);
      }
      for (final r in MeetReportReason.values) {
        expect(MeetLabels.reportReason(l10n, r), isNotEmpty);
      }
      expect(<String>{
        for (final p in <String>[
          'two_fingers_left',
          'thumb_up',
          'hand_on_chin',
          'touch_ear',
          'wave_right',
          'point_up',
        ])
          MeetLabels.pose(l10n, p),
      }, hasLength(6));
      expect(MeetLabels.activity(l10n, null), isNull);
      expect(
        MeetLabels.blockedReason(l10n, 'contact'),
        l10n.meetBlockedReasonContact,
      );
    });
  }

  // Meet is open to everybody in Nigeria and Rwanda (owner, 2026-12-22), a
  // refusal lasts 30 days, joining asks for no phone number, and how soon a
  // report is read is promised nowhere.
  test('no text about Meet says what is no longer true', () {
    final texts = jsonDecode(
      File('../../packages/suskii_l10n/lib/l10n/app_en.arb').readAsStringSync(),
    ) as Map<String, dynamic>;
    final stale = RegExp(
      r'\b(testers?|beta|early access|in stages|one year|12 months|365)\b'
      r"|isn't on yet|isn't open|not open yet|opens soon|aren't available yet"
      r'|confirm(ed)? your phone|verif(y|ied) your phone'
      r'|within \d+ hours|\d+ hours? for',
      caseSensitive: false,
    );
    // The day to say hi is a rule of Meet, not a promise of ours.
    const rules = <String>{'notifMeetMatchBody'};
    final about = <String, String>{
      for (final MapEntry(:key, :value) in texts.entries)
        if (value is String &&
            !key.startsWith('@') &&
            (key.toLowerCase().contains('meet') || value.contains('Meet')))
          key: value,
    };
    expect(about, hasLength(greaterThan(300)));
    expect(<String>[
      for (final MapEntry(:key, :value) in about.entries)
        if (!rules.contains(key) && stale.hasMatch(value)) '$key: $value',
    ], isEmpty);
  });
}
