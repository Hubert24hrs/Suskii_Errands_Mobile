# ADR-0069: The new logo, its icon, and the app in its blue

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-30 |
| Deciders | Owner (2026-12-30: supplied the picture, chose the icon and the colours from two sheets; 2026-12-31: used the test app in this look on their own phone and kept it) |
| Supersedes | [ADR-0019](0019-brand-from-the-logo.md): the logo, the icon and the palette taken from it. Its rules stand: the tokens are the only place for colours, dark first, every pair at WCAG AA, one picture and one script behind every icon. The launcher half of decision 3 in [ADR-0043](0043-doodle-wallpaper-holiday-hat-and-home-buttons.md): how the hat gets onto the icon |
| Related | `apps/mobile/tool/brand/brand_icons.py`, `packages/suskii_design/lib/src/tokens/colors.dart`, `packages/design-tokens/tokens.json` |

## Context

On 30 December 2026 the owner supplied a new logo and asked for it as the platform's logo and as
the app icon: a blue tile with round corners, on it a white S made of two arrows, in the S a
worker on blue and two people with a heart on red, the name, "Errand & Meet", and a small line of
words. It says both halves of the platform, where the old cart said only one.

Two things followed from the picture itself:

- A launcher cuts its own shape, so a tile with its own round corners leaves white at the edges
  or a tile inside a tile.
- The picture is royal blue, and the app was built round the red and orange of the old logo.

## Decision

1. **One picture, one script.** `brand_icons.py` writes every icon and logo file from the owner's
   picture: the adaptive icon's two layers, the icon of Android 7, the iOS icons, the launch
   image, the in-app logo, the marks of the three websites with their icon for an iPhone's home
   screen, the picture a chat app shows under a link to the two public ones, and Google Play's
   icon and banner. It cuts the S out with its rim and spreads the blue behind it over the whole
   square, so that every launcher shape is filled. The older two scripts and the kept copies of
   the old icons are gone.
2. **Icons leave out the smallest line of words** ("Find Services | Connect & Meet"): the owner
   chose this version, because nobody can read that line at icon size. Inside the app, on the
   websites and on Google Play the whole logo is shown.
3. **The status-bar icon and the one-colour icon** (Android 13 and later) are the S with its two
   arrows, drawn as a vector for 24 dp. The cart left with the old logo.
4. **The palette follows the logo's blue.** Primary `#0B3BB5` on light, `#8FB0FF` on dark;
   gradient `#0A2A8F → #0B46C8 → #0F5ADB` on light, `#1B46C6 → #1E4FD6 → #2A62F0` on dark, both
   with white words; secondary, the lighter blue of the logo's first picture, `#0A66B0` and
   `#7CC8FF`. The light theme's greys lose their pink so that they sit beside the blue; the
   doodle paper, the navy ground, and success, warning and error stay.
5. **Suskii Meet keeps its own colours** (`MeetColors`). Its small mark, the heart with two
   people, takes the red of the logo's Meet half.
6. **The hat still comes in December.** The in-app hat follows the calendar as before. For the
   icon, `brand_icons.py --hat` puts it on the S's upper arrow; without the option it is off.

## Consequences

- Every picture test was recorded again.
- The Play listing needs the new icon and a new feature graphic in the same release (RB-15); the
  screenshots show the old colours until they are taken again.
- A rebrand is still one edit in two token files and one script run.
