import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

/// WCAG 2.x contrast ratio between two opaque colors.
double contrast(Color a, Color b) {
  double channel(double c) =>
      c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  double lum(Color c) =>
      0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
  final la = lum(a);
  final lb = lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

Color hex(String value) =>
    Color(int.parse('FF${value.replaceFirst('#', '')}', radix: 16));

void main() {
  for (final (String name, ThemeData theme) in <(String, ThemeData)>[
    ('dark', SAppTheme.dark()),
    ('light', SAppTheme.light()),
  ]) {
    group('$name theme contrast (WCAG AA)', () {
      final s = theme.colorScheme;
      final x = theme.extension<SuskiiColors>()!;
      final text = <String, (Color, Color)>{
        'onSurface/surface': (s.onSurface, s.surface),
        'onSurface/background': (s.onSurface, x.background),
        'onSurface/raised': (s.onSurface, x.surfaceRaised),
        'onSurface/high': (s.onSurface, s.surfaceContainerHighest),
        'secondary text/surface': (s.onSurfaceVariant, s.surface),
        'secondary text/raised': (s.onSurfaceVariant, x.surfaceRaised),
        'secondary text/background': (s.onSurfaceVariant, x.background),
        'secondary text/high': (s.onSurfaceVariant, s.surfaceContainerHighest),
        'onPrimary/primary': (s.onPrimary, s.primary),
        'onSecondary/secondary': (s.onSecondary, s.secondary),
        'primary/surface': (s.primary, s.surface),
        'error/surface': (s.error, s.surface),
        'error/raised': (s.error, x.surfaceRaised),
        'error/background': (s.error, x.background),
        'onError/error': (s.onError, s.error),
        'onPrimaryContainer': (s.onPrimaryContainer, s.primaryContainer),
        'onSecondaryContainer': (s.onSecondaryContainer, s.secondaryContainer),
        'onTertiaryContainer': (s.onTertiaryContainer, s.tertiaryContainer),
        'onErrorContainer': (s.onErrorContainer, s.errorContainer),
        'success/surface': (x.success, s.surface),
        // The "Verified" badge.
        'success/raised': (x.success, x.surfaceRaised),
        'warning/surface': (x.warning, s.surface),
        'info/surface': (x.info, s.surface),
        'inverse': (s.onInverseSurface, s.inverseSurface),
      };
      for (final entry in text.entries) {
        test('${entry.key} >= 4.5', () {
          final (fg, bg) = entry.value;
          expect(contrast(fg, bg), greaterThanOrEqualTo(4.5));
        });
      }
      test('component boundary (outline) >= 3 on surfaces', () {
        expect(contrast(s.outline, s.surface), greaterThanOrEqualTo(3));
        expect(contrast(s.outline, x.surfaceRaised), greaterThanOrEqualTo(3));
      });
      test('text on the brand gradient >= 4.5 at every stop', () {
        for (final stop in x.gradient) {
          expect(contrast(x.onGradient, stop), greaterThanOrEqualTo(4.5));
        }
      });
    });
  }

  group('tokens.json mirrors the Dart tokens', () {
    final json = jsonDecode(
      File('../design-tokens/tokens.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final color = json['color'] as Map<String, dynamic>;
    final brand = color['brand'] as Map<String, dynamic>;
    final surface = color['surface'] as Map<String, dynamic>;
    final semantic = color['semantic'] as Map<String, dynamic>;

    void same(String path, String value, Color dart) =>
        expect(hex(value), dart, reason: path);

    test('brand', () {
      same('brand.primary', brand['primary'] as String, SColors.primaryLight);
      same(
        'brand.dark.primary',
        (brand['dark'] as Map<String, dynamic>)['primary'] as String,
        SColors.primaryDark,
      );
      same(
        'brand.secondary',
        brand['secondary'] as String,
        SColors.secondaryLight,
      );
      final gradient =
          (brand['gradient'] as Map<String, dynamic>)['dark'] as List<dynamic>;
      expect(
        gradient.map((dynamic v) => hex(v as String)).toList(),
        SuskiiColors.dark.gradient,
      );
    });

    test('surfaces and text', () {
      final dark = surface['dark'] as Map<String, dynamic>;
      final light = surface['light'] as Map<String, dynamic>;
      same(
        'surface.dark.background',
        dark['background'] as String,
        SColors.backgroundDark,
      );
      same(
        'surface.dark.surface',
        dark['surface'] as String,
        SColors.surfaceDark,
      );
      same(
        'surface.dark.textPrimary',
        dark['textPrimary'] as String,
        SColors.textPrimaryDark,
      );
      same(
        'surface.dark.outline',
        dark['outline'] as String,
        SColors.outlineDark,
      );
      same(
        'surface.light.surface',
        light['surface'] as String,
        SColors.surfaceLight,
      );
      same(
        'surface.light.textSecondary',
        light['textSecondary'] as String,
        SColors.textSecondaryLight,
      );
      same(
        'surface.light.outline',
        light['outline'] as String,
        SColors.outlineLight,
      );
    });

    test('semantic', () {
      final dark = semantic['dark'] as Map<String, dynamic>;
      final light = semantic['light'] as Map<String, dynamic>;
      same('semantic.dark.error', dark['error'] as String, SColors.errorDark);
      same(
        'semantic.light.success',
        light['success'] as String,
        SColors.successLight,
      );
    });

    test('doodle wallpaper', () {
      final doodle = color['doodle'] as Map<String, dynamic>;
      for (final (String theme, Color paper, Color ink)
          in <(String, Color, Color)>[
            ('light', SColors.doodleBackgroundLight, SColors.doodleInkLight),
            ('dark', SColors.doodleBackgroundDark, SColors.doodleInkDark),
          ]) {
        final j = doodle[theme] as Map<String, dynamic>;
        same('doodle.$theme.background', j['background'] as String, paper);
        same('doodle.$theme.ink', j['ink'] as String, ink);
      }
    });

    test('a theme switch never blends the doodle ink', () {
      // Every ink is a cached full-screen tile: only the two tokens may
      // ever reach it, whatever frame of the switch is being drawn.
      for (final t in <double>[0, 0.1, 0.49, 0.5, 0.9, 1]) {
        final ink = SuskiiColors.lightDoodle
            .lerp(SuskiiColors.darkDoodle, t)
            .doodleInk;
        expect(ink, t < 0.5 ? SColors.doodleInkLight : SColors.doodleInkDark);
      }
    });

    test('spacing and radius', () {
      final spacing = json['spacing'] as Map<String, dynamic>;
      final radius = json['radius'] as Map<String, dynamic>;
      expect(spacing['gutter'], SSpacing.gutter);
      expect(spacing['minTouchTarget'], SSpacing.minTouchTarget);
      expect(radius['lg'], SRadius.lg);
      expect(radius['xl'], SRadius.xl);
    });
  });

  // Suskii Meet (design 6.4). Text pairs need 4.5:1; graphics (the heart on
  // the white disc, the verified tick) need 3:1 (WCAG 1.4.11).
  for (final (String name, MeetColors m) in <(String, MeetColors)>[
    ('dark', MeetColors.dark),
    ('light', MeetColors.light),
  ]) {
    group('Meet $name contrast (WCAG AA)', () {
      test('text on the love gradient >= 4.5 at every stop', () {
        for (final stop in m.loveGradient) {
          expect(contrast(m.onLove, stop), greaterThanOrEqualTo(4.5));
        }
      });
      test('text pairs >= 4.5', () {
        expect(contrast(m.onBadge, m.badge), greaterThanOrEqualTo(4.5));
        expect(
          contrast(m.onBubbleTheirs, m.bubbleTheirs),
          greaterThanOrEqualTo(4.5),
        );
        expect(contrast(m.loveText, m.background), greaterThanOrEqualTo(4.5));
        expect(
          contrast(m.onBubbleTheirs, m.background),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrast(m.onBubbleTheirs, m.surface),
          greaterThanOrEqualTo(4.5),
        );
      });
      test('graphics >= 3', () {
        expect(contrast(m.love, Colors.white), greaterThanOrEqualTo(3));
        expect(contrast(m.verified, m.background), greaterThanOrEqualTo(3));
        expect(contrast(m.verified, Colors.white), greaterThanOrEqualTo(3));
      });
    });
  }

  test('Meet photo text sits on the scrim at AA', () {
    // The darkest third of the scrim is where names are drawn; composite it
    // over white, the worst photo there is.
    final scrim = MeetColors.dark.photoScrim.last;
    final over = Color.alphaBlend(scrim, Colors.white);
    expect(contrast(MeetColors.dark.onPhoto, over), greaterThanOrEqualTo(4.5));
    expect(
      contrast(MeetColors.dark.onPhotoMuted, over),
      greaterThanOrEqualTo(4.5),
    );
  });

  for (final (String name, ThemeData theme) in <(String, ThemeData)>[
    ('dark', SAppTheme.dark()),
    ('light', SAppTheme.light()),
  ]) {
    testWidgets('the words in place of the message box can be read, $name', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: SQuickReplyBar(
              hintText: 'Say hi',
              sendLabel: 'Send',
              onSend: (_) {},
              enabled: false,
              disabledText: 'This chat has ended.',
            ),
          ),
        ),
      );
      final words = find.text('This chat has ended.');
      final box = tester.widget<Container>(
        find.ancestor(of: words, matching: find.byType(Container)).first,
      );
      expect(
        contrast(
          tester.widget<Text>(words).style!.color!,
          (box.decoration! as BoxDecoration).color!,
        ),
        greaterThanOrEqualTo(4.5),
      );
    });

    testWidgets('small print in Meet can be read, $name', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: ListView(
              children: const <Widget>[
                SChatTile(
                  photoPath: 'p/1.jpg',
                  name: 'Kofi',
                  preview: 'Say hi within 24 hours',
                  timeLabel: '14:20',
                ),
                SChatBubble(mine: true, text: 'Hello', seenLabel: 'Seen'),
                SGameCard(
                  title: 'This or that',
                  prompt: 'Tea or coffee?',
                  statusLine: 'Waiting for Kofi',
                ),
                SSafetyTipCard(title: 'Stay safe', body: 'Never send money.'),
                Row(
                  children: <Widget>[
                    SVisibleToggle(
                      visible: false,
                      visibleLabel: 'Visible',
                      hiddenLabel: 'Hidden',
                    ),
                  ],
                ),
                STicketCard(
                  day: '24',
                  month: 'Dec',
                  title: 'Book club',
                  when: 'Thu, 10:00 AM',
                  where: 'Victoria Island',
                  goingLabel: '6 going',
                ),
              ],
            ),
          ),
        ),
      );
      final m = tester.element(find.byType(STicketCard)).meetColors;
      for (final (String words, Color under) in <(String, Color)>[
        ('Say hi within 24 hours', m.background),
        ('14:20', m.background),
        ('Seen', m.background),
        ('Waiting for Kofi', m.surface),
        ('Never send money.', m.surface),
        ('Hidden', m.bubbleTheirs),
        ('Thu, 10:00 AM', m.surface),
        ('Victoria Island', m.surface),
      ]) {
        expect(
          contrast(tester.widget<Text>(find.text(words)).style!.color!, under),
          greaterThanOrEqualTo(4.5),
          reason: words,
        );
      }
    });
  }

  test('every text-status background carries white text at AA', () {
    for (final pair in MeetColors.dark.statusBackgrounds) {
      for (final stop in pair) {
        expect(contrast(Colors.white, stop), greaterThanOrEqualTo(4.5));
      }
    }
    expect(MeetColors.dark.statusBackgrounds, hasLength(8));
  });

  test('tokens.json color.meet mirrors MeetColors', () {
    final json = jsonDecode(
      File('../design-tokens/tokens.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final meet =
        (json['color'] as Map<String, dynamic>)['meet'] as Map<String, dynamic>;
    for (final (String name, MeetColors m) in <(String, MeetColors)>[
      ('dark', MeetColors.dark),
      ('light', MeetColors.light),
    ]) {
      final j = meet[name] as Map<String, dynamic>;
      final pairs = <String, Color>{
        'background': m.background,
        'surface': m.surface,
        'love': m.love,
        'onLove': m.onLove,
        'loveText': m.loveText,
        'badge': m.badge,
        'onBadge': m.onBadge,
        'verified': m.verified,
        'likeStamp': m.likeStamp,
        'passStamp': m.passStamp,
        'bubbleTheirs': m.bubbleTheirs,
        'onBubbleTheirs': m.onBubbleTheirs,
        'cowrieGold': m.cowrieGold,
      };
      for (final e in pairs.entries) {
        expect(hex(j[e.key] as String), e.value, reason: 'meet.$name.${e.key}');
      }
      expect(
        (j['loveGradient'] as List<dynamic>).map((v) => hex(v as String)),
        m.loveGradient,
        reason: 'meet.$name.loveGradient',
      );
    }
    final backgrounds = meet['statusBackgrounds'] as List<dynamic>;
    for (var i = 0; i < backgrounds.length; i++) {
      expect(
        (backgrounds[i] as List<dynamic>).map((v) => hex(v as String)),
        MeetColors.dark.statusBackgrounds[i],
        reason: 'meet.statusBackgrounds[$i]',
      );
    }
  });
}
