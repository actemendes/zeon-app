#!/usr/bin/env python3
"""Generate Android TV banner and launcher icon assets from approved brand assets.

Run with Python 3:
  python scripts/generate_android_tv_branding.py
  python scripts/generate_android_tv_branding.py --check

Android TV / Google TV launchers require raster bitmap banners (16:9) in
drawable folders (320x180 px for xhdpi baseline). System launchers cannot
natively inflate VectorDrawable XMLs as application banners from external APKs,
which triggers Google Play rejection TV-LB / TV-BN.

This script generates:
  - 16:9 raster PNG TV banners for all densities (mdpi through xxxhdpi)
  - Baseline 320x180 xhdpi banner and 512x512 xhdpi icon as required by Google Play TV review
  - Cleanup of stale vector banners and adaptive banner aliases
"""

from __future__ import annotations

import argparse
import io
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "android/app/src/main/res"
WORDMARK_PNG = ROOT / "assets/images/2x/big-logo-dark.png"
PLAYSTORE_ICON_PNG = ROOT / "android/app/src/main/ic_launcher-playstore.png"

BANNER_SIZES: dict[str, tuple[int, int]] = {
    "drawable-mdpi": (160, 90),
    "drawable-hdpi": (240, 135),
    "drawable-xhdpi": (320, 180),
    "drawable-xxhdpi": (480, 270),
    "drawable-xxxhdpi": (640, 360),
    "drawable": (320, 180),
}

STALE_FILES = [
    RES / "drawable/ic_tv_banner.xml",
    RES / "mipmap-anydpi-v26/ic_banner.xml",
    RES / "drawable/ic_banner_foreground.xml",
    RES / "values/ic_banner_background.xml",
]


def create_tv_banner(width: int, height: int, wordmark: Image.Image) -> Image.Image:
    """Compose the 16:9 banner with a dark brand gradient and centered wordmark."""
    inv_w = 0.5 / max(width - 1, 1)
    inv_h = 0.5 / max(height - 1, 1)
    x_terms = [x * inv_w for x in range(width)]
    buf = bytearray(width * height * 4)
    idx = 0
    # Stops: 0.0 -> #252730, 0.55 -> #121316, 1.0 -> #000000
    for y in range(height):
        y_term = y * inv_h
        for x_term in x_terms:
            t = x_term + y_term
            if t <= 0.55:
                factor = t * (1.0 / 0.55)
                buf[idx] = int(37 - 19 * factor)
                buf[idx + 1] = int(39 - 20 * factor)
                buf[idx + 2] = int(48 - 26 * factor)
            else:
                factor = (t - 0.55) * (1.0 / 0.45)
                buf[idx] = int(18 - 18 * factor)
                buf[idx + 1] = int(19 - 19 * factor)
                buf[idx + 2] = int(22 - 22 * factor)
            buf[idx + 3] = 255
            idx += 4

    canvas = Image.frombytes("RGBA", (width, height), bytes(buf))

    # Center the wordmark at 75% canvas width
    wm_w = int(round(width * 0.75))
    wm_h = int(round(wm_w * wordmark.height / wordmark.width))
    wm_resized = wordmark.resize((wm_w, wm_h), Image.Resampling.LANCZOS)
    pos_x = (width - wm_w) // 2
    pos_y = (height - wm_h) // 2
    canvas.alpha_composite(wm_resized, (pos_x, pos_y))
    return canvas


def build_resources() -> dict[Path, bytes]:
    """Generate all required TV branding raster images as bytes."""
    if not WORDMARK_PNG.is_file():
        raise FileNotFoundError(f"Missing wordmark source: {WORDMARK_PNG}")
    if not PLAYSTORE_ICON_PNG.is_file():
        raise FileNotFoundError(f"Missing icon source: {PLAYSTORE_ICON_PNG}")

    wm = Image.open(WORDMARK_PNG).convert("RGBA")
    store_icon = Image.open(PLAYSTORE_ICON_PNG).convert("RGBA")

    results: dict[Path, bytes] = {}

    def to_png_bytes(im: Image.Image) -> bytes:
        out = io.BytesIO()
        im.save(out, format="PNG", optimize=True)
        return out.getvalue()

    # 1. Banners across all density folders
    for folder, (w, h) in BANNER_SIZES.items():
        banner = create_tv_banner(w, h, wm)
        results[RES / folder / "ic_tv_banner.png"] = to_png_bytes(banner)

    # 2. Baseline aliases for TV launch compatibility
    xhdpi_banner = results[RES / "drawable-xhdpi/ic_tv_banner.png"]
    results[RES / "drawable-xhdpi/banner.png"] = xhdpi_banner
    results[RES / "drawable/banner.png"] = xhdpi_banner
    results[RES / "mipmap-xhdpi/ic_banner.png"] = xhdpi_banner

    # 3. Full-size 512x512 icon in drawable-xhdpi as requested by Google Play review
    icon_512 = store_icon.resize((512, 512), Image.Resampling.LANCZOS)
    icon_512_bytes = to_png_bytes(icon_512)
    results[RES / "drawable-xhdpi/ic_launcher.png"] = icon_512_bytes
    results[RES / "drawable-xhdpi/ic_tv_icon.png"] = icon_512_bytes

    return results


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify checked-in resources without writing")
    args = parser.parse_args()

    targets = build_resources()
    mismatches = []

    # Check or delete stale files
    for stale in STALE_FILES:
        if stale.is_file():
            if args.check:
                mismatches.append(f"Stale file still present: {stale.relative_to(ROOT)}")
            else:
                stale.unlink()
                print(f"deleted stale {stale.relative_to(ROOT)}")

    # Check or write resources
    for path, expected_bytes in targets.items():
        if args.check:
            if not path.is_file() or path.read_bytes() != expected_bytes:
                mismatches.append(str(path.relative_to(ROOT)))
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(expected_bytes)
            print(f"wrote {path.relative_to(ROOT)}")

    if mismatches:
        raise SystemExit("Stale or missing TV resources: " + ", ".join(mismatches))

    print("All Android TV branding assets verified successfully.")


if __name__ == "__main__":
    main()
