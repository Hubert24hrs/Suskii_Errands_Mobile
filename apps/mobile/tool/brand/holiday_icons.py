"""The launcher icons in a Santa hat for the Christmas season (owner, 2026-12-08), and back.

    python apps/mobile/tool/brand/holiday_icons.py hat       # put the hat on
    python apps/mobile/tool/brand/holiday_icons.py restore   # take it off, after 6 January
    python apps/mobile/tool/brand/holiday_icons.py preview OUT.png   # how launchers will crop it

The hat is the app's own, `paintSantaHat` in packages/suskii_design, rendered once to
santa_hat_1200.png (10 px a unit, the 100-unit hat with 10 units of margin), so the icon, the
in-app logo and the website wear the same one. The first run keeps today's icons in masters/;
both commands start from there, so running either twice changes nothing.

A launcher icon is baked into the build: the hat comes off with the first release after the
season, not on the day. Needs Pillow.
"""

from __future__ import annotations

import math
import shutil
import sys
from pathlib import Path

from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1]
ROOT = APP.parents[1]
MASTERS = HERE / "masters"
HAT = HERE / "santa_hat_1200.png"
LOGO = ROOT / "packages" / "suskii_design" / "assets" / "brand" / "suskii_logo.png"
RED = (0xE0, 0x14, 0x05, 255)  # res/drawable/ic_launcher_background.xml

RES = APP / "android" / "app" / "src" / "main" / "res"
DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}
IOS = APP / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"

# Where the hat sits on the logo, as SSantaHatLogo puts it: the middle of the brim at 79% across
# and 7.5% down, half the logo's width, turned 16 degrees clockwise.
SEAT = (0.79, 0.075)
HAT_WIDTH = 0.5
TILT = 16
# The brim's middle in santa_hat_1200.png: unit (50, 84) plus the margin.
HAT_SEAT_PX = (600, 940)
HAT_UNIT_PX = 10


def icon_files() -> list[Path]:
    files = sorted(RES.glob("mipmap-*/ic_launcher*.png"))
    files += sorted(IOS.glob("*.png"))
    return files


def keep_masters() -> None:
    for f in icon_files():
        kept = MASTERS / f.relative_to(APP)
        if not kept.exists():
            kept.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(f, kept)


def restore() -> None:
    for kept in MASTERS.rglob("*.png"):
        shutil.copy2(kept, APP / kept.relative_to(MASTERS))


def hatted_logo() -> tuple[Image.Image, Image.Image]:
    """The logo wearing the hat on a clear canvas, and the hat alone on the same canvas."""
    logo = Image.open(LOGO).convert("RGBA")
    lw, lh = logo.size
    hat = Image.open(HAT).convert("RGBA")
    scale = HAT_WIDTH * lw / (100 * HAT_UNIT_PX)
    # PIL turns anticlockwise for a positive angle.
    hat = hat.rotate(-TILT, resample=Image.BICUBIC, center=HAT_SEAT_PX)
    hat = hat.resize((round(hat.width * scale), round(hat.height * scale)), Image.LANCZOS)
    seat_x = SEAT[0] * lw
    seat_y = SEAT[1] * lh
    hx = round(seat_x - HAT_SEAT_PX[0] * scale)
    hy = round(seat_y - HAT_SEAT_PX[1] * scale)
    # Room on every side for the hat.
    pad = max(hat.width, hat.height)
    canvas = Image.new("RGBA", (lw + 2 * pad, lh + 2 * pad))
    canvas.alpha_composite(logo, (pad, pad))
    hat_only = Image.new("RGBA", canvas.size)
    hat_only.alpha_composite(hat, (pad + hx, pad + hy))
    canvas.alpha_composite(hat_only)
    box = canvas.getbbox()
    return canvas.crop(box), hat_only.crop(box)


def fit_in_circle(
    mark: Image.Image, hat: Image.Image, size: int, hat_radius: float, logo_radius: float
) -> Image.Image:
    """The mark on a clear square of `size`, as large as it can be with every hat pixel inside
    a circle of `hat_radius` and every logo pixel inside `logo_radius` (fractions of `size`)
    round the middle: launcher masks are circles at worst."""
    w, h = mark.size
    cx, cy = w / 2, h / 2

    def farthest(img: Image.Image) -> float:
        alpha = img.getchannel("A").load()
        far = 0.0
        for y in range(0, h, 2):
            for x in range(0, w, 2):
                if alpha[x, y] > 40:
                    far = max(far, math.hypot(x - cx, y - cy))
        return far

    logo_only = Image.composite(Image.new("RGBA", mark.size), mark, hat.getchannel("A"))
    scale = min(hat_radius * size / farthest(hat), logo_radius * size / farthest(logo_only))
    small = mark.resize((round(w * scale), round(h * scale)), Image.LANCZOS)
    out = Image.new("RGBA", (size, size))
    out.alpha_composite(small, ((size - small.width) // 2, (size - small.height) // 2))
    return out


def fit_in_box(mark: Image.Image, size: int, fraction: float, background=None) -> Image.Image:
    w, h = mark.size
    scale = fraction * size / max(w, h)
    small = mark.resize((round(w * scale), round(h * scale)), Image.LANCZOS)
    out = Image.new("RGBA", (size, size), background or (0, 0, 0, 0))
    out.alpha_composite(small, ((size - small.width) // 2, (size - small.height) // 2))
    return out


def put_on_hat() -> None:
    keep_masters()
    mark, hat = hatted_logo()
    # Adaptive foreground: 108 dp; launchers show at least the middle 72 dp, as a circle at worst.
    # The hat stays wholly inside it; the logo's corners may clip a little, as they did before.
    foreground = fit_in_circle(mark, hat, 432, hat_radius=0.325, logo_radius=0.38)
    # Legacy icon (Android 7 and older): drawn as is, so the whole mark with a small margin.
    legacy = fit_in_box(mark, 192, 0.94)
    for name, factor in DENSITIES.items():
        folder = RES / f"mipmap-{name}"
        fg_px = round(108 * factor)
        legacy_px = round(48 * factor)
        foreground.resize((fg_px, fg_px), Image.LANCZOS).save(
            folder / "ic_launcher_foreground.png", optimize=True
        )
        legacy.resize((legacy_px, legacy_px), Image.LANCZOS).save(
            folder / "ic_launcher.png", optimize=True
        )
    # iOS: opaque squares on the logo's red; the system rounds the corners.
    ios = fit_in_box(mark, 1024, 0.8, background=RED).convert("RGB")
    for f in IOS.glob("*.png"):
        with Image.open(f) as current:
            px = current.size[0]
        ios.resize((px, px), Image.LANCZOS).save(f, optimize=True)


def preview(out: Path) -> None:
    """The adaptive icon as a circle, a squircle and a rounded square, and the legacy icon."""
    bg = Image.new("RGBA", (432, 432), RED)
    fg = Image.open(RES / "mipmap-xxxhdpi" / "ic_launcher_foreground.png").convert("RGBA")
    full = Image.alpha_composite(bg, fg)
    shapes = []
    for kind in ("circle", "squircle", "rounded"):
        mask = Image.new("L", (432, 432), 0)
        d = ImageDraw.Draw(mask)
        if kind == "circle":
            d.ellipse((72, 72, 360, 360), fill=255)
        elif kind == "squircle":
            d.rounded_rectangle((72, 72, 360, 360), radius=100, fill=255)
        else:
            d.rounded_rectangle((72, 72, 360, 360), radius=40, fill=255)
        shown = Image.new("RGBA", (432, 432), (245, 245, 245, 255))
        shown.paste(full, (0, 0), mask)
        shapes.append(shown.crop((60, 60, 372, 372)))
    legacy = Image.open(RES / "mipmap-xxxhdpi" / "ic_launcher.png").convert("RGBA")
    tile = Image.new("RGBA", (312, 312), (245, 245, 245, 255))
    tile.alpha_composite(legacy.resize((288, 288), Image.LANCZOS), (12, 12))
    shapes.append(tile)
    ios = Image.open(IOS / "Icon-App-1024x1024@1x.png").convert("RGBA").resize((288, 288))
    tile = Image.new("RGBA", (312, 312), (245, 245, 245, 255))
    m = Image.new("L", (288, 288), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, 287, 287), radius=64, fill=255)
    tile.paste(ios, (12, 12), m)
    shapes.append(tile)
    sheet = Image.new("RGBA", (312 * len(shapes) + 10 * (len(shapes) - 1), 312), "white")
    for i, s in enumerate(shapes):
        sheet.paste(s, (i * 322, 0))
    sheet.save(out)


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "hat":
        put_on_hat()
    elif command == "restore":
        restore()
    elif command == "preview" and len(sys.argv) > 2:
        preview(Path(sys.argv[2]))
    else:
        sys.exit(__doc__)
