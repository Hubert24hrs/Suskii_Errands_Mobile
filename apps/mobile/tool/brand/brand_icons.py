"""Every icon and logo file, from the owner's picture of 30 December 2026 (ADR-0069).

    python apps/mobile/tool/brand/brand_icons.py                   # write all of them
    python apps/mobile/tool/brand/brand_icons.py --hat             # the launcher icons in the Santa hat
    python apps/mobile/tool/brand/brand_icons.py --preview OUT.png # how launchers crop the icon
    python apps/mobile/tool/brand/brand_icons.py --store DIR       # Google Play's icon and banner

The picture is a blue tile with round corners on white, and on it a white S that carries the
drawing and the words. A launcher cuts its own shape, so the tile cannot be used there as it is:
the S is cut out together with its rim, and the blue behind it is spread smoothly over a whole
square. Where the logo stands on its own (in the app, on the websites) it is the tile, with
clear corners. An iPhone's home screen cuts its own shape too, so the websites' apple-icon.png is
the square.

At icon size nobody can read the smallest line of words, so icons use a second picture without
it, source/suskii_logo_icon.webp (the owner chose it on 30 December 2026). Google Play shows the
whole logo.

The status-bar icon and the one-colour icon are drawn by hand, as vectors: res/drawable/
ic_stat_suskii.xml and ic_launcher_monochrome.xml. Needs Pillow, numpy and scipy.
"""

from __future__ import annotations

import argparse
import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont
from scipy import ndimage

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1]
ROOT = APP.parents[1]
LOGO = HERE / "source" / "suskii_logo.webp"
ICON = HERE / "source" / "suskii_logo_icon.webp"
HAT = HERE / "santa_hat_1200.png"

RES = APP / "android" / "app" / "src" / "main" / "res"
DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}
IOS = APP / "ios" / "Runner" / "Assets.xcassets"
DESIGN = ROOT / "packages" / "suskii_design" / "assets" / "brand"
FONTS = ROOT / "packages" / "suskii_design" / "assets" / "fonts"
WEB = [ROOT / "apps" / name for name in ("web-customer", "web-marketing", "web-admin")]

N = 1080
# The tile's corners are quarter circles of this radius; it is cut 1.5 px inside the picture's
# own edge, so that no white fringe is left.
TILE_RADIUS, TILE_INSET = 239, 1.5
# The S's rim, a light line and a dark one, is this wide; then it fades into the blue.
RIM, FADE = 9.0, 5.0

# How wide the S is on a full square. An adaptive icon is 108 dp of which a round launcher shows
# the middle 72: at 0.565 the S lies wholly inside that circle.
ADAPTIVE, SQUARE = 0.565, 0.845

# The hat sits on the S's upper arrow; the brim's middle in santa_hat_1200.png is (600, 940).
HAT_SEAT, HAT_WIDTH, HAT_TILT, HAT_BRIM = (0.80, 0.075), 0.42, 16, (600, 940)


def rounded(size: int, radius: float, inset: float = 0) -> Image.Image:
    k = 4
    mask = Image.new("L", (size * k, size * k), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (inset * k, inset * k, (size - inset) * k - 1, (size - inset) * k - 1),
        radius=radius * k,
        fill=255,
    )
    return mask.resize((size, size), Image.LANCZOS)


class Artwork:
    def __init__(self, source: Path) -> None:
        picture = Image.open(source).convert("RGB")
        assert picture.size == (N, N)
        rgb = np.asarray(picture).astype(np.float64)

        self.tile = picture.convert("RGBA")
        self.tile.putalpha(rounded(N, TILE_RADIUS, TILE_INSET))

        s = self._white_s(rgb)
        distance = ndimage.distance_transform_edt(~s)
        alpha = np.clip((RIM + FADE - distance) / FADE, 0, 1)
        mark = picture.convert("RGBA")
        mark.putalpha(Image.fromarray((alpha * 255).round().astype(np.uint8)))
        self.mark = mark.crop(mark.getchannel("A").getbbox())
        self.ground = Image.fromarray(self._ground(rgb, distance), "RGB")

    @staticmethod
    def _white_s(rgb: np.ndarray) -> np.ndarray:
        """The S with everything printed on it: the largest light area that is not a corner."""
        labels, _ = ndimage.label(rgb.min(axis=2) > 185)
        corners = {labels[0, 0], labels[0, -1], labels[-1, 0], labels[-1, -1]}
        sizes = np.bincount(labels.ravel())
        sizes[[0, *corners]] = 0
        return ndimage.binary_fill_holes(labels == sizes.argmax())

    @staticmethod
    def _ground(rgb: np.ndarray, distance: np.ndarray) -> np.ndarray:
        """The blue alone: each pixel is the mean of the blue near it, weighted by nearness."""
        inside = np.asarray(rounded(N, 205, 40)) > 252
        known = (inside & (distance > 26)).astype(np.float64)

        def blur(plane: np.ndarray) -> np.ndarray:
            return ndimage.gaussian_filter(plane, 95, mode="nearest", truncate=6)

        weight = np.maximum(blur(known), 1e-12)
        planes = [blur(rgb[..., c] * known) / weight for c in range(3)]
        return np.dstack(planes).clip(0, 255).astype(np.uint8)

    def hatted(self) -> Image.Image:
        """The S wearing the hat, on a canvas as large as both."""
        mark, hat = self.mark, Image.open(HAT).convert("RGBA")
        scale = HAT_WIDTH * mark.width / 1000
        hat = hat.rotate(-HAT_TILT, resample=Image.BICUBIC, center=HAT_BRIM)
        hat = hat.resize((round(hat.width * scale), round(hat.height * scale)), Image.LANCZOS)
        pad = max(hat.size)
        canvas = Image.new("RGBA", (mark.width + 2 * pad, mark.height + 2 * pad))
        canvas.alpha_composite(mark, (pad, pad))
        at = [
            round(pad + HAT_SEAT[i] * mark.size[i] - HAT_BRIM[i] * scale) for i in range(2)
        ]
        canvas.alpha_composite(hat, tuple(at))
        return canvas.crop(canvas.getbbox())


def centred(mark: Image.Image, size: int, width: float) -> Image.Image:
    """The mark on a clear square, `width` of it wide."""
    w = round(size * width)
    h = round(mark.height * w / mark.width)
    out = Image.new("RGBA", (size, size))
    out.alpha_composite(mark.resize((w, h), Image.LANCZOS), ((size - w) // 2, (size - h) // 2))
    return out


def width_in_circle(mark: Image.Image, radius: float) -> float:
    """How wide the mark may be so that all of it lies in a circle of `radius` (of the square)."""
    alpha = np.asarray(mark.getchannel("A")) > 40
    ys, xs = np.nonzero(alpha)
    far = np.hypot(xs - mark.width / 2, ys - mark.height / 2).max()
    return radius * mark.width / far


def square(art: Artwork, size: int, mark: Image.Image, width: float) -> Image.Image:
    out = art.ground.convert("RGBA")
    out.alpha_composite(centred(mark, N, width))
    return out.convert("RGB").resize((size, size), Image.LANCZOS)


def banner(art: Artwork, width: int, height: int) -> Image.Image:
    """The logo beside the app's name, on the logo's own blue. Drawn at twice the size."""
    k = 2 * width / 1024
    size = (2 * width, 2 * height)
    top = (size[1] - 500 * k) / 2

    def at(x: float, y: float) -> tuple[int, int]:
        return round(x * k), round(top + y * k)

    ys, xs = np.mgrid[0 : size[1], 0 : size[0]]
    along = xs / size[0] * 0.62 + ys / size[1] * 0.38
    blues = [(11, 86, 205), (10, 58, 178), (8, 34, 128), (9, 40, 146)]
    planes = [np.interp(along, (0, 0.38, 0.78, 1), channel) for channel in zip(*blues)]
    out = Image.fromarray(np.dstack(planes).astype(np.uint8)).convert("RGBA")

    # A soft light behind the tile, or its blue would run into the blue around it.
    tile = art.tile.resize((round(372 * k),) * 2, Image.LANCZOS)
    light = Image.new("L", size)
    ImageDraw.Draw(light).rounded_rectangle((*at(60, 64), *at(432, 436)), round(82 * k), fill=130)
    glow = Image.new("RGBA", size)
    glow.paste((90, 160, 255, 255), (0, 0), light.filter(ImageFilter.GaussianBlur(20 * k)))
    out.alpha_composite(glow)
    out.alpha_composite(tile, at(60, 64))

    draw = ImageDraw.Draw(out)
    for y, text, name, px, weight, colour in (
        (128, "Suskii", "Sora", 76, 700, (255, 255, 255)),
        (222, "Errands & Meet", "Sora", 50, 700, (255, 255, 255)),
        (308, "Get errands done near you.", "Manrope", 29, 500, (224, 234, 255)),
        (350, "Meet new people.", "Manrope", 29, 500, (224, 234, 255)),
    ):
        font = ImageFont.truetype(FONTS / f"{name}-Variable.ttf", round(px * k))
        font.set_variation_by_axes([weight])
        draw.text(at(484, y), text, font=font, fill=colour)
    return out.convert("RGB").resize((width, height), Image.LANCZOS)


def launcher(art: Artwork, hat: bool) -> tuple[Image.Image, Image.Image]:
    """The adaptive icon's two layers at 432 px (108 dp, four pixels a dp)."""
    mark = art.hatted() if hat else art.mark
    width = min(ADAPTIVE, width_in_circle(mark, 36 / 108)) if hat else ADAPTIVE
    return (
        centred(mark, N, width).resize((432, 432), Image.LANCZOS),
        art.ground.resize((432, 432), Image.LANCZOS),
    )


def write_launcher(art: Artwork, hat: bool) -> None:
    foreground, ground = launcher(art, hat)
    legacy = square(art, 1024, art.hatted(), 0.8) if hat else art.tile
    if hat:
        legacy = legacy.convert("RGBA")
        legacy.putalpha(rounded(1024, 226))
    ios = square(art, 1024, art.hatted() if hat else art.mark, 0.8 if hat else SQUARE)
    for name, factor in DENSITIES.items():
        folder = RES / f"mipmap-{name}"
        for old in folder.glob("ic_launcher*.png"):
            old.unlink()
        whole, part = round(108 * factor), round(48 * factor)
        foreground.resize((whole, whole), Image.LANCZOS).save(
            folder / "ic_launcher_foreground.webp", quality=95, method=6
        )
        ground.resize((whole, whole), Image.LANCZOS).save(
            folder / "ic_launcher_background.webp", quality=95, method=6
        )
        legacy.resize((part, part), Image.LANCZOS).save(
            folder / "ic_launcher.webp", quality=95, method=6
        )
    for f in (IOS / "AppIcon.appiconset").glob("*.png"):
        with Image.open(f) as current:
            px = current.width
        ios.resize((px, px), Image.LANCZOS).save(f, optimize=True)


def write_logos(logo: Artwork, icon: Artwork) -> None:
    logo.tile.resize((768, 768), Image.LANCZOS).save(
        DESIGN / "suskii_logo.webp", quality=95, method=6
    )
    for app in WEB:
        logo.tile.resize((256, 256), Image.LANCZOS).save(
            app / "public" / "brand" / "suskii_logo.webp", quality=95, method=6
        )
        icon.tile.resize((256, 256), Image.LANCZOS).save(
            app / "src" / "app" / "icon.png", optimize=True
        )
        square(icon, 180, icon.mark, SQUARE).save(
            app / "src" / "app" / "apple-icon.png", optimize=True
        )
    # What a chat app shows under a link. A JPEG, because WhatsApp leaves out a heavy picture.
    shared = banner(logo, 1200, 630)
    for name in ("web-customer", "web-marketing"):
        shared.save(
            ROOT / "apps" / name / "src" / "app" / "opengraph-image.jpg",
            quality=88,
            optimize=True,
        )
    # The emails' picture: many mail programs cannot draw a WebP, and no email carries a file.
    logo.tile.resize((144, 144), Image.LANCZOS).save(
        ROOT / "apps" / "web-marketing" / "public" / "brand" / "suskii_email.png", optimize=True
    )
    for scale, name in ((1, "LaunchImage"), (2, "LaunchImage@2x"), (3, "LaunchImage@3x")):
        icon.tile.resize((96 * scale, 96 * scale), Image.LANCZOS).save(
            IOS / "LaunchImage.imageset" / f"{name}.png", optimize=True
        )


def preview(art: Artwork, hat: bool, out: Path) -> None:
    """The adaptive icon as a circle, a squircle and a rounded square, at three sizes."""
    foreground, ground = launcher(art, hat)
    icon = Image.alpha_composite(ground.convert("RGBA"), foreground).crop((72, 72, 360, 360))
    sheet = Image.new("RGB", (3 * 520, 320), (232, 236, 243))
    for column, radius in enumerate((0.5, 0.36, 0.2)):
        x = column * 520 + 16
        for size in (288, 96, 48):
            small = icon.resize((size, size), Image.LANCZOS)
            sheet.paste(small, (x, 16), rounded(size, size * radius))
            x += size + 16
    sheet.save(out)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--hat", action="store_true")
    parser.add_argument("--preview", type=Path)
    parser.add_argument("--store", type=Path)
    args = parser.parse_args()
    icon = Artwork(ICON)
    if args.preview:
        preview(icon, args.hat, args.preview)
        return
    logo = Artwork(LOGO)
    if args.store:
        args.store.mkdir(parents=True, exist_ok=True)
        square(logo, 512, logo.mark, SQUARE).save(args.store / "play-icon-512.png", optimize=True)
        banner(logo, 1024, 500).save(args.store / "feature-graphic-1024x500.png", optimize=True)
        return
    write_launcher(icon, args.hat)
    if not args.hat:
        write_logos(logo, icon)


if __name__ == "__main__":
    main()
