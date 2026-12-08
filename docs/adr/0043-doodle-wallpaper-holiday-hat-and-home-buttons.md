# ADR-0043: The doodle wallpaper, the holiday hat, the Meet banner and the lens buttons

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-08 |
| Deciders | Owner, for the client, in writing (2026-12-08), with reference images and two supplied components |
| Supersedes | The plain page background; the home screen's three rectangular buttons |
| Related | `packages/suskii_design` (`doodle.dart`, `holiday_hat.dart`, `sticker_flood.dart`, `meet/meet_banner.dart`, `lens.dart`, `particle_text.dart`), `apps/mobile/tool/brand/holiday_icons.py`, the websites' `HolidayHat.tsx`, `packages/design-tokens/tokens.json` `color.doodle` |

## Context

On 2026-12-08 the owner asked for five changes to how the app looks:

1. A doodle wallpaper behind Suskii Errands and Suskii Meet, from a WhatsApp-style reference
   image.
2. A Christmas hat on the app icon and on the logo in the app and on the websites, from a
   supplied React component (`SantaHatLogo`).
3. A new Suskii Meet entry on the home screen: a lavender card with a faint crowd, the name and
   "Everything new & naughty", and stickers that pour in round the words, from a combined
   reference image and a supplied React component (`StickerFlood`).
4. The Suskii AI and New request buttons in a long lens shape, from a hand sketch. The Meet card
   between them stays rectangular.
5. On the Suskii AI button, four lines in turn ("Suskii AI", "Ask Suskii for errands & other
   services", "Ask Suskii for Suskii Meet related questions", "What can Suskii help you with
   today?"), each dissolving into dust that gathers into the next, from a supplied React
   component (`ParticleTitle`).

The supplied components are React and canvas or WebGL. The app is Flutter.

## Decision

1. **Ported, not embedded.** Each component's behaviour is re-implemented in Dart in
   `suskii_design`: its timings, physics and curves are the component's own, and its drawing
   uses Flutter's painter. There is no web view and no new dependency. The StickerFlood's
   sticker artwork, which the owner supplied as path data, is drawn from that data. The rest of
   the stickers, the doodles and the crowd are drawn here as original line art, so nothing is
   copied from WhatsApp or from any person's likeness. No asset is fetched from the component
   site's CDN.
2. **The wallpaper is a theme switch.** `SAppTheme.light/dark(doodle: true)` makes pages
   see-through over `SDoodleBackground`. Its two colours per theme are tokens (`color.doodle`,
   mirrored and tested), and the ink sits deliberately below any text contrast.
3. **The hat is seasonal, from 1 December to 6 January**, by the device's or the visitor's own
   calendar:
   - **In the app**, `SBrandMark` wears `SSantaHatLogo` inside an `SHolidayScope`. The hat drops
     once, onto the first logo shown. Every later logo already wears it.
   - **The launcher icons** carry the hat baked in (`holiday_icons.py hat`; the originals are
     kept in `tool/brand/masters`). An icon cannot change by date, so the hat comes off with the
     first release after 6 January (`holiday_icons.py restore`).
   - **The websites** use a light CSS hat with the same shape (`/brand/santa-hat.svg`), not the
     full React component. `web-admin` is left alone: it is staff-only, and it was being edited
     at the time.
4. **The Meet banner** is `SMeetBanner` over `SStickerFlood`. The stickers pour in from the top
   corners and flow round the words, which are a shape they cannot enter. A finger pushes
   through them, and holding it down pours more. A tap still opens Meet: the stickers never
   take a pointer. The banner keeps its own colours in light and dark, as a picture does.
5. **The lens buttons** are `SLensButton` on `SLensBorder`. The outline is two cubic arches that
   meet at a fixed angle, so the points look the same on every screen. The Suskii AI button's
   lines are `SParticleText`:
   - Each line holds about 3.6 s. Its dissolve and the next line's gathering take 2.2 s each.
   - It draws nothing between travels and asks for no frames, while the component ran its loop
     continuously.
   - The glow behind the words is turned down until white text on the light gradient keeps
     4.5:1 contrast (measured 4.78:1 at the worst point).
   - A screen reader hears "Suskii AI" and a hint, not the changing lines.
6. **All of it is still when it should be.** With the platform's reduce-motion setting, or in
   tests, the hat is simply on, the stickers rest in a fixed layout, and the AI button shows
   "Ask Suskii for errands & other services". Tests pin all of this through two providers,
   `holidayHatProvider` and `decorativeMotionProvider`, so no screenshot depends on the date
   it was taken or on a physics step.

## Consequences

- The screenshot goldens for the home, Meet welcome and provider screens change. They are
  re-recorded on Linux through the `goldens-record` workflow, as before.
- **The assistant does not answer Suskii Meet questions yet.** Its prompt
  (`supabase/functions/concierge/prompt.ts`) covers errands only. The button's third line
  promises more than that, until the prompt gains a Meet section with its own eval cases
  (RB-11).
- The icon hat needs a release to come off. If the January release slips, the hat stays on the
  launcher after the in-app hat has gone.
- These are the owner's direct instructions on Kimi's surfaces (`apps/`, `packages/`). Each is
  listed in `HANDOFF.md` for Kimi.
