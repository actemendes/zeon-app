#!/usr/bin/env python3
"""
Generate app icons from assets/images/SVG/logo-icon.svg with a safe container.

Usage:
  python scripts/generate_brand_icons.py
"""

from __future__ import annotations

import re
import zipfile
from pathlib import Path
import xml.etree.ElementTree as ET

import numpy as np
from PIL import Image, ImageDraw

try:
    from svgpathtools import parse_path
except ModuleNotFoundError as exc:
    raise SystemExit(
        "Missing dependency 'svgpathtools'. Install with: python -m pip install --user svgpathtools"
    ) from exc


ROOT = Path(__file__).resolve().parents[1]

# =============================================================================
# TUNABLE PARAMETERS (можно безопасно менять)
# =============================================================================
# 1) Источник логотипа (SVG)
LOGO_SVG = ROOT / "assets/images/SVG/logo-icon.svg"
STARTUP_LOGO_LIGHT_PNG = ROOT / "assets/images/2x/big-logo-white.png"
STARTUP_LOGO_DARK_PNG = ROOT / "assets/images/2x/big-logo-dark.png"

# 2) Качество растеризации SVG -> PNG (влияет на сглаживание/скорость)
SVG_RENDER_BASE_WIDTH = 1400
SVG_OVERSAMPLE = 4
SVG_PATH_SAMPLES = 960

# 3) Базовая мастер-иконка приложения (квадрат)
MASTER_ICON_SIZE = 1024

# 4) Контейнер мастер-иконки: поля/радиус/цвета градиента
#    CONTAINER_PAD_RATIO: внутренние поля контейнера от края иконки
#    CONTAINER_RADIUS_RATIO: скругление контейнера
CONTAINER_PAD_RATIO = 0.15
CONTAINER_RADIUS_RATIO = 0.1
CONTAINER_GRADIENT_TOP = (24, 24, 24, 255)
CONTAINER_GRADIENT_BOTTOM = (0, 0, 0, 255)

# Android launchers that do not support adaptive icons normalize transparent
# bitmaps themselves. Keep the legacy fallback fully opaque, otherwise MIUI
# and similar launchers apply their own inset on top of ours.
ANDROID_LEGACY_CONTAINER_PAD_RATIO = 0.0
ANDROID_LEGACY_CONTAINER_RADIUS_RATIO = 0.0

# Adaptive icons are specified on a 108 dp canvas; the visible logo remains
# well within Android's 66 dp safe zone while the launcher owns the outer mask.
ANDROID_ADAPTIVE_FOREGROUND_LOGO_WIDTH_RATIO = 0.40
ANDROID_ADAPTIVE_FOREGROUND_SIZES = {
    "drawable-mdpi": 108,
    "drawable-hdpi": 162,
    "drawable-xhdpi": 216,
    "drawable-xxhdpi": 324,
    "drawable-xxxhdpi": 432,
}

# 5) Размер логотипа внутри контейнера (safe area)
MASTER_LOGO_WIDTH_RATIO = 0.4
APPLE_LOGO_WIDTH_RATIO = 0.52

# 6) Android notification / quick tile (монохром)
STAT_ICON_LOGO_WIDTH_RATIO = 0.50
STAT_ICON_MONO_COLOR = (255, 255, 255, 255)
ANDROID_STAT_SIZES = {
    "drawable-mdpi": 24,
    "drawable-hdpi": 36,
    "drawable-xhdpi": 48,
    "drawable-xxhdpi": 72,
    "drawable-xxxhdpi": 96,
}

# 7) Android launcher sizes
ANDROID_LAUNCHER_SIZES = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}
ANDROID_PLAYSTORE_SIZE = 512

# 8) Android TV/banner
ANDROID_BANNER_SIZE = (320, 180)
ANDROID_BANNER_TILE_SIZE = 154
ANDROID_BANNER_BG_COLOR = (240, 243, 250, 255)

# 9) Web outputs
WEB_ICON_SIZE = 1024
WEB_PWA_SIZES = [192, 512]
WEB_FAVICON_SIZES = [16, 24, 32, 48, 64]

# 10) Desktop/source outputs
SNAP_ICON_SIZE = 256
SOURCE_NOTIFY_ICON_SIZE = 2048
SOURCE_FOREGROUND_LOGO_RATIO = 0.56
WINDOWS_ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]

# 11) Tray icons
TRAY_SOURCE_SIZE = 2048
TRAY_OUTPUT_SIZE = 128
TRAY_LOGO_WIDTH_RATIO = 0.76
TRAY_LIGHT_COLOR = (242, 242, 242, 255)
TRAY_ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]

# 12) Startup splash/preloader assets
ANDROID_LEGACY_SPLASH_SIZE = 324
ANDROID_12_SPLASH_SIZE = 1152
STARTUP_SOURCE_SIZE = 1024
STARTUP_LOGO_WIDTH_RATIO = 0.88
ANDROID_12_STARTUP_LOGO_WIDTH_RATIO = 0.52
ANDROID_STARTUP_WORDMARK_SIZES = {
    "drawable-mdpi": 200,
    "drawable-hdpi": 300,
    "drawable-xhdpi": 400,
    "drawable-xxhdpi": 600,
    "drawable-xxxhdpi": 800,
}
IOS_LAUNCH_IMAGE_SIZES = {
    "LaunchImage.png": 256,
    "LaunchImage@2x.png": 512,
    "LaunchImage@3x.png": 768,
}
IOS_LAUNCH_IMAGE_DARK_SIZES = {
    "LaunchImage-dark.png": 256,
    "LaunchImage-dark@2x.png": 512,
    "LaunchImage-dark@3x.png": 768,
}
IOS_LAUNCH_BACKGROUND_LIGHT = (228, 239, 244, 255)
IOS_LAUNCH_BACKGROUND_DARK = (0, 0, 0, 255)
ANDROID12_SPLASH_XML_TARGET = ROOT / "android/app/src/main/res/drawable/android12splash.xml"


def _ensure_parent(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)


def _save_png(path: Path, image: Image.Image) -> None:
    _ensure_parent(path)
    image.save(path, format="PNG", optimize=True)
    print(f"wrote {path.relative_to(ROOT)}")


def _save_webp(path: Path, image: Image.Image) -> None:
    _ensure_parent(path)
    image.save(path, format="WEBP", method=6, quality=100, lossless=True)
    print(f"wrote {path.relative_to(ROOT)}")


def _save_ico(path: Path, image: Image.Image, sizes: list[int]) -> None:
    _ensure_parent(path)
    ico_sizes = [(s, s) for s in sizes]
    image.save(path, format="ICO", sizes=ico_sizes)
    print(f"wrote {path.relative_to(ROOT)}")


def _vertical_gradient(size: int, top: tuple[int, int, int, int], bottom: tuple[int, int, int, int]) -> Image.Image:
    line = Image.new("RGBA", (1, size))
    for y in range(size):
        t = y / (size - 1) if size > 1 else 0.0
        rgba = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(4))
        line.putpixel((0, y), rgba)
    return line.resize((size, size), Image.Resampling.BICUBIC)


def _parse_hex_color(value: str | None, default: tuple[int, int, int, int] = (0, 0, 0, 255)) -> tuple[int, int, int, int]:
    if not value:
        return default
    raw = value.strip()
    if raw.lower() == "none":
        return (0, 0, 0, 0)
    if raw.startswith("#"):
        code = raw[1:]
        if len(code) == 3:
            r = int(code[0] * 2, 16)
            g = int(code[1] * 2, 16)
            b = int(code[2] * 2, 16)
            return (r, g, b, 255)
        if len(code) == 6:
            r = int(code[0:2], 16)
            g = int(code[2:4], 16)
            b = int(code[4:6], 16)
            return (r, g, b, 255)
        if len(code) == 8:
            r = int(code[0:2], 16)
            g = int(code[2:4], 16)
            b = int(code[4:6], 16)
            a = int(code[6:8], 16)
            return (r, g, b, a)
    return default


def _parse_offset(value: str | None) -> float:
    if value is None:
        return 0.0
    raw = value.strip()
    if raw.endswith("%"):
        try:
            return max(0.0, min(1.0, float(raw[:-1]) / 100.0))
        except ValueError:
            return 0.0
    try:
        return max(0.0, min(1.0, float(raw)))
    except ValueError:
        return 0.0


def _parse_class_fills(root: ET.Element) -> dict[str, str]:
    class_fills: dict[str, str] = {}
    pattern = re.compile(r"\.([a-zA-Z0-9_-]+)\s*\{[^}]*fill\s*:\s*([^;]+);", re.IGNORECASE)
    for element in root.iter():
        if not element.tag.lower().endswith("style"):
            continue
        css = element.text or ""
        for class_name, fill_value in pattern.findall(css):
            class_fills[class_name.strip()] = fill_value.strip()
    return class_fills


def _parse_gradients(root: ET.Element) -> dict[str, dict[str, object]]:
    gradients: dict[str, dict[str, object]] = {}
    for element in root.iter():
        if not element.tag.lower().endswith("lineargradient"):
            continue
        grad_id = element.attrib.get("id")
        if not grad_id:
            continue
        x1 = float(element.attrib.get("x1", "0"))
        y1 = float(element.attrib.get("y1", "0"))
        x2 = float(element.attrib.get("x2", "1"))
        y2 = float(element.attrib.get("y2", "0"))
        stops: list[tuple[float, tuple[int, int, int, int]]] = []
        for stop in element:
            if not stop.tag.lower().endswith("stop"):
                continue
            color = _parse_hex_color(stop.attrib.get("stop-color"), default=(0, 0, 0, 255))
            offset = _parse_offset(stop.attrib.get("offset"))
            stops.append((offset, color))
        if not stops:
            continue
        stops.sort(key=lambda s: s[0])
        gradients[grad_id] = {"x1": x1, "y1": y1, "x2": x2, "y2": y2, "stops": stops}
    return gradients


def _pick_fill_value(path_element: ET.Element, class_fills: dict[str, str]) -> str | None:
    fill = path_element.attrib.get("fill")
    if fill:
        return fill.strip()
    classes = (path_element.attrib.get("class") or "").split()
    for class_name in classes:
        if class_name in class_fills:
            return class_fills[class_name]
    return None


def _resolve_gradient_id(fill_value: str | None) -> str | None:
    if not fill_value:
        return None
    m = re.match(r"url\(#([^)]+)\)", fill_value.strip())
    if not m:
        return None
    return m.group(1)


def _build_linear_gradient_image(
    width: int,
    height: int,
    grad: dict[str, object],
    min_x: float,
    min_y: float,
    scale_x: float,
    scale_y: float,
) -> Image.Image:
    x1 = (float(grad["x1"]) - min_x) * scale_x
    y1 = (float(grad["y1"]) - min_y) * scale_y
    x2 = (float(grad["x2"]) - min_x) * scale_x
    y2 = (float(grad["y2"]) - min_y) * scale_y
    stops = grad["stops"]  # type: ignore[assignment]

    dx = x2 - x1
    dy = y2 - y1
    denom = dx * dx + dy * dy
    if denom <= 1e-6:
        color = stops[-1][1]
        return Image.new("RGBA", (width, height), color)

    stops_pos = np.array([s[0] for s in stops], dtype=np.float32)
    stop_colors = np.array([s[1] for s in stops], dtype=np.float32)
    xs = np.arange(width, dtype=np.float32)
    gradient = Image.new("RGBA", (width, height))

    # A full meshgrid at the SVG oversample size uses several hundred MiB.
    # Building one row at a time keeps the same output while remaining usable
    # in constrained CI and developer environments.
    for y in range(height):
        t = ((xs - x1) * dx + (y - y1) * dy) / denom
        t = np.clip(t, 0.0, 1.0)
        rgba = np.empty((width, 4), dtype=np.uint8)
        for channel in range(4):
            rgba[:, channel] = np.interp(t, stops_pos, stop_colors[:, channel]).astype(np.uint8)
        gradient.paste(Image.fromarray(rgba.reshape((1, width, 4)), mode="RGBA"), (0, y))

    return gradient


def _sample_svg_path_points(d: str, samples: int) -> list[tuple[float, float]]:
    path = parse_path(d)
    points: list[tuple[float, float]] = []
    for i in range(samples):
        t = i / (samples - 1)
        p = path.point(t)
        points.append((float(p.real), float(p.imag)))
    return points


def _render_logo(svg_path: Path = LOGO_SVG) -> Image.Image:
    tree = ET.parse(svg_path)
    root = tree.getroot()
    view_box = root.attrib.get("viewBox")
    if not view_box:
        raise RuntimeError(f"Missing viewBox in {svg_path}")

    min_x, min_y, vb_w, vb_h = [float(v) for v in view_box.strip().split()]
    target_w = SVG_RENDER_BASE_WIDTH
    target_h = max(1, int(round(target_w * (vb_h / vb_w))))
    oversample = SVG_OVERSAMPLE
    canvas_w = target_w * oversample
    canvas_h = target_h * oversample

    scale_x = canvas_w / vb_w
    scale_y = canvas_h / vb_h

    logo = Image.new("RGBA", (canvas_w, canvas_h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(logo)
    class_fills = _parse_class_fills(root)
    gradients = _parse_gradients(root)
    gradient_cache: dict[str, Image.Image] = {}

    for element in root.iter():
        tag = element.tag.lower()
        fill_value = _pick_fill_value(element, class_fills)
        gradient_id = _resolve_gradient_id(fill_value)
        if tag.endswith("path"):
            d = element.attrib.get("d")
            if not d:
                continue

            # Number of interpolation points for bezier path rasterization.
            points = _sample_svg_path_points(d, samples=SVG_PATH_SAMPLES)
            mapped = [((x - min_x) * scale_x, (y - min_y) * scale_y) for x, y in points]

            if gradient_id and gradient_id in gradients:
                mask = Image.new("L", (canvas_w, canvas_h), 0)
                mask_draw = ImageDraw.Draw(mask)
                mask_draw.polygon(mapped, fill=255)
                if gradient_id not in gradient_cache:
                    gradient_cache[gradient_id] = _build_linear_gradient_image(
                        canvas_w,
                        canvas_h,
                        gradients[gradient_id],
                        min_x,
                        min_y,
                        scale_x,
                        scale_y,
                    )
                logo.paste(gradient_cache[gradient_id], (0, 0), mask)
                continue

            fill = _parse_hex_color(fill_value, default=(69, 77, 88, 255))
            if fill[3] == 0:
                continue
            draw.polygon(mapped, fill=fill)
            continue

        if tag.endswith("rect"):
            x = (float(element.attrib.get("x", "0")) - min_x) * scale_x
            y = (float(element.attrib.get("y", "0")) - min_y) * scale_y
            width = float(element.attrib.get("width", "0")) * scale_x
            height = float(element.attrib.get("height", "0")) * scale_y
            rx = float(element.attrib.get("rx", element.attrib.get("ry", "0"))) * scale_x
            ry = float(element.attrib.get("ry", element.attrib.get("rx", "0"))) * scale_y
            rect = (x, y, x + width, y + height)
            radius = max(rx, ry)

            if gradient_id and gradient_id in gradients:
                mask = Image.new("L", (canvas_w, canvas_h), 0)
                mask_draw = ImageDraw.Draw(mask)
                mask_draw.rounded_rectangle(rect, radius=radius, fill=255)
                if gradient_id not in gradient_cache:
                    gradient_cache[gradient_id] = _build_linear_gradient_image(
                        canvas_w,
                        canvas_h,
                        gradients[gradient_id],
                        min_x,
                        min_y,
                        scale_x,
                        scale_y,
                    )
                logo.paste(gradient_cache[gradient_id], (0, 0), mask)
                continue

            fill = _parse_hex_color(fill_value, default=(69, 77, 88, 255))
            if fill[3] == 0:
                continue
            draw.rounded_rectangle(rect, radius=radius, fill=fill)

    logo = logo.resize((target_w, target_h), Image.Resampling.LANCZOS)
    bbox = logo.getbbox()
    if not bbox:
        raise RuntimeError(f"Logo has no visible pixels after rasterization: {svg_path}")
    return logo.crop(bbox)


def _load_logo_image(path: Path) -> Image.Image:
    if path.suffix.lower() == ".svg":
        return _render_logo(path)

    with Image.open(path) as image:
        logo = image.convert("RGBA")
    bbox = logo.getbbox()
    if not bbox:
        raise RuntimeError(f"Logo has no visible pixels after loading: {path}")
    return logo.crop(bbox)


def _recolor_logo(logo: Image.Image, color: tuple[int, int, int, int]) -> Image.Image:
    alpha = logo.split()[-1]
    solid = Image.new("RGBA", logo.size, color)
    solid.putalpha(alpha)
    return solid


def _compose_container(
    size: int,
    pad_ratio: float = CONTAINER_PAD_RATIO,
    radius_ratio: float = CONTAINER_RADIUS_RATIO,
) -> Image.Image:
    layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))

    # Safe margins and corner rounding for the app icon container.
    pad = int(round(size * pad_ratio))
    radius = int(round(size * radius_ratio))
    rect = (pad, pad, size - pad, size - pad)

    mask = Image.new("L", (size, size), 0)
    mask_draw = ImageDraw.Draw(mask)
    mask_draw.rounded_rectangle(rect, radius=radius, fill=255)

    gradient = _vertical_gradient(size, CONTAINER_GRADIENT_TOP, CONTAINER_GRADIENT_BOTTOM)
    layer.paste(gradient, (0, 0), mask)
    return layer


def _fit_logo(logo: Image.Image, target_width: int) -> Image.Image:
    h = max(1, int(round(target_width * logo.height / logo.width)))
    return logo.resize((target_width, h), Image.Resampling.LANCZOS)


def _crop_visible_square(image: Image.Image, output_size: int) -> Image.Image:
    bbox = image.getchannel("A").getbbox()
    if not bbox:
        return image.resize((output_size, output_size), Image.Resampling.LANCZOS)

    visible = image.crop(bbox)
    side = max(visible.width, visible.height)
    square = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    x = (side - visible.width) // 2
    y = (side - visible.height) // 2
    square.alpha_composite(visible, (x, y))
    return square.resize((output_size, output_size), Image.Resampling.LANCZOS)


def _compose_master_icon(
    size: int,
    logo: Image.Image,
    container_pad_ratio: float = CONTAINER_PAD_RATIO,
    container_radius_ratio: float = CONTAINER_RADIUS_RATIO,
) -> Image.Image:
    icon = _compose_container(size, container_pad_ratio, container_radius_ratio)
    logo_w = int(round(size * MASTER_LOGO_WIDTH_RATIO))
    logo_img = _fit_logo(logo, logo_w)

    x = (size - logo_img.width) // 2
    y = (size - logo_img.height) // 2

    icon.alpha_composite(logo_img, (x, y))
    return icon


def _compose_apple_icon(size: int, logo: Image.Image) -> Image.Image:
    icon = Image.new("RGBA", (size, size), (0, 0, 0, 255))
    logo_w = int(round(size * APPLE_LOGO_WIDTH_RATIO))
    logo_img = _fit_logo(logo, logo_w)

    x = (size - logo_img.width) // 2
    y = (size - logo_img.height) // 2

    icon.alpha_composite(logo_img, (x, y))
    return icon.convert("RGB")


def _compose_monochrome_stat(size: int, logo_mask: Image.Image) -> Image.Image:
    icon = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    logo_w = int(round(size * STAT_ICON_LOGO_WIDTH_RATIO))
    logo_img = _fit_logo(logo_mask, logo_w)
    x = (size - logo_img.width) // 2
    y = (size - logo_img.height) // 2
    icon.alpha_composite(logo_img, (x, y))
    return icon


def _compose_banner(master_icon: Image.Image) -> Image.Image:
    canvas = Image.new("RGBA", ANDROID_BANNER_SIZE, ANDROID_BANNER_BG_COLOR)

    tile = master_icon.resize((ANDROID_BANNER_TILE_SIZE, ANDROID_BANNER_TILE_SIZE), Image.Resampling.LANCZOS)
    x = (ANDROID_BANNER_SIZE[0] - tile.width) // 2
    y = (ANDROID_BANNER_SIZE[1] - tile.height) // 2
    canvas.alpha_composite(tile, (x, y))
    return canvas


def _compose_tray_icon(size: int, logo: Image.Image) -> Image.Image:
    tray = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    logo_w = int(round(size * TRAY_LOGO_WIDTH_RATIO))
    logo_img = _fit_logo(logo, logo_w)
    x = (size - logo_img.width) // 2
    y = (size - logo_img.height) // 2
    tray.alpha_composite(logo_img, (x, y))
    return tray


def _compose_startup_canvas(size: int, logo: Image.Image, width_ratio: float) -> Image.Image:
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    logo_w = int(round(size * width_ratio))
    logo_img = _fit_logo(logo, logo_w)
    x = (size - logo_img.width) // 2
    y = (size - logo_img.height) // 2
    canvas.alpha_composite(logo_img, (x, y))
    return canvas


def _write_android_launcher(master: Image.Image) -> None:
    for bucket, px in ANDROID_LAUNCHER_SIZES.items():
        icon = master.resize((px, px), Image.Resampling.LANCZOS)
        _save_webp(ROOT / f"android/app/src/main/res/{bucket}/ic_launcher.webp", icon)
        _save_webp(ROOT / f"android/app/src/main/res/{bucket}/ic_launcher_round.webp", icon)

    playstore = master.resize((ANDROID_PLAYSTORE_SIZE, ANDROID_PLAYSTORE_SIZE), Image.Resampling.LANCZOS)
    _save_png(ROOT / "android/app/src/main/ic_launcher-playstore.png", playstore)


def _write_android_adaptive_icon(logo: Image.Image) -> None:
    for bucket, px in ANDROID_ADAPTIVE_FOREGROUND_SIZES.items():
        foreground = _compose_startup_canvas(
            px,
            logo,
            ANDROID_ADAPTIVE_FOREGROUND_LOGO_WIDTH_RATIO,
        )
        _save_png(
            ROOT / f"android/app/src/main/res/{bucket}/ic_launcher_adaptive_foreground.png",
            foreground,
        )

    adaptive_background = """<shape xmlns:android=\"http://schemas.android.com/apk/res/android\"\n    android:shape=\"rectangle\">\n    <solid android:color=\"#FF000000\" />\n</shape>\n"""
    adaptive_icon = """<adaptive-icon xmlns:android=\"http://schemas.android.com/apk/res/android\">\n    <background android:drawable=\"@drawable/ic_launcher_adaptive_background\" />\n    <foreground android:drawable=\"@drawable/ic_launcher_adaptive_foreground\" />\n</adaptive-icon>\n"""
    background_target = ROOT / "android/app/src/main/res/drawable/ic_launcher_adaptive_background.xml"
    background_target.write_text(adaptive_background, encoding="utf-8")
    print(f"wrote {background_target.relative_to(ROOT)}")

    for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
        target = ROOT / f"android/app/src/main/res/mipmap-anydpi-v26/{name}"
        target.write_text(adaptive_icon, encoding="utf-8")
        print(f"wrote {target.relative_to(ROOT)}")


def _write_android_stat_icons(logo_mono: Image.Image) -> None:
    for bucket, px in ANDROID_STAT_SIZES.items():
        icon = _compose_monochrome_stat(px, logo_mono)
        _save_png(ROOT / f"android/app/src/main/res/{bucket}/ic_stat_logo.png", icon)


def _write_ios_and_macos(ios_master: Image.Image, mac_master: Image.Image) -> None:
    ios_root = ROOT / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    for path in sorted(ios_root.rglob("*.png")):
        with Image.open(path) as current:
            size = current.size
        icon = ios_master.resize(size, Image.Resampling.LANCZOS)
        _save_png(path, icon)

    mac_root = ROOT / "macos/Runner/Assets.xcassets/AppIcon.appiconset"
    for path in sorted(mac_root.glob("*.png")):
        with Image.open(path) as current:
            size = current.size
        icon = mac_master.resize(size, Image.Resampling.LANCZOS)
        _save_png(path, icon)


def _write_web(master: Image.Image) -> None:
    web_icon = master.resize((WEB_ICON_SIZE, WEB_ICON_SIZE), Image.Resampling.LANCZOS)
    _save_png(ROOT / "web/icon.png", web_icon)
    _save_ico(ROOT / "web/favicon.ico", web_icon, WEB_FAVICON_SIZES)

    icon_192 = master.resize((WEB_PWA_SIZES[0], WEB_PWA_SIZES[0]), Image.Resampling.LANCZOS)
    icon_512 = master.resize((WEB_PWA_SIZES[1], WEB_PWA_SIZES[1]), Image.Resampling.LANCZOS)
    _save_png(ROOT / "web/icons/Icon-192.png", icon_192)
    _save_png(ROOT / "web/icons/Icon-512.png", icon_512)


def _write_windows_linux_sources(master: Image.Image, startup_light: Image.Image, startup_dark: Image.Image) -> None:
    master_1024 = master.resize((MASTER_ICON_SIZE, MASTER_ICON_SIZE), Image.Resampling.LANCZOS)
    _save_png(ROOT / "assets/images/source/ic_launcher_border.png", master_1024)
    _save_png(ROOT / "assets/images/source/ic_launcher_splash.png", startup_light)
    _save_png(ROOT / "assets/images/source/ic_launcher_splash_dark.png", startup_dark)
    _save_png(ROOT / "assets/images/source/ic_launcher_splash_android12.png", startup_light)
    _save_png(ROOT / "assets/images/source/ic_launcher_splash_android12_dark.png", startup_dark)

    foreground = Image.new("RGBA", (MASTER_ICON_SIZE, MASTER_ICON_SIZE), (0, 0, 0, 0))
    logo = _render_logo()
    logo_mark = _fit_logo(logo, int(round(MASTER_ICON_SIZE * SOURCE_FOREGROUND_LOGO_RATIO)))
    x = (MASTER_ICON_SIZE - logo_mark.width) // 2
    y = (MASTER_ICON_SIZE - logo_mark.height) // 2
    foreground.alpha_composite(logo_mark, (x, y))
    _save_png(ROOT / "assets/images/source/ic_launcher_foreground.png", foreground)

    _save_png(
        ROOT / "snap/gui/app_icon.png",
        master.resize((SNAP_ICON_SIZE, SNAP_ICON_SIZE), Image.Resampling.LANCZOS),
    )

    _save_png(
        ROOT / "assets/images/source/ic_notify.png",
        master.resize((SOURCE_NOTIFY_ICON_SIZE, SOURCE_NOTIFY_ICON_SIZE), Image.Resampling.LANCZOS),
    )

    # Windows shell often renders this icon with extra outer spacing.
    # Trim transparent padding so the visible mark stays larger in Explorer/taskbar.
    windows_icon = _crop_visible_square(master_1024, MASTER_ICON_SIZE)

    _save_ico(
        ROOT / "windows/runner/resources/app_icon.ico",
        windows_icon,
        WINDOWS_ICO_SIZES,
    )
    _save_ico(
        ROOT / "assets/images/source/zeon.ico",
        windows_icon,
        WINDOWS_ICO_SIZES,
    )


def _write_android_banner(master: Image.Image) -> None:
    try:
        from generate_android_tv_branding import build_resources
        for path, data in build_resources().items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
    except Exception:
        banner = _compose_banner(master)
        _save_png(ROOT / "android/app/src/main/res/mipmap-xhdpi/ic_banner.png", banner)


def _write_startup_splash_assets(startup_light_logo: Image.Image, startup_dark_logo: Image.Image) -> None:
    for bucket, px in ANDROID_STARTUP_WORDMARK_SIZES.items():
        light_logo = _fit_logo(startup_light_logo, px)
        dark_logo = _fit_logo(startup_dark_logo, px)
        _save_png(ROOT / f"android/app/src/main/res/{bucket}/startup_wordmark.png", light_logo)
        _save_png(ROOT / f"android/app/src/main/res/{bucket.replace('drawable', 'drawable-night')}/startup_wordmark.png", dark_logo)

    # Android legacy splash drawable used by launch_background.xml.
    android_splash_light = _compose_startup_canvas(
        ANDROID_LEGACY_SPLASH_SIZE,
        startup_light_logo,
        STARTUP_LOGO_WIDTH_RATIO,
    )
    android_splash_dark = _compose_startup_canvas(
        ANDROID_LEGACY_SPLASH_SIZE,
        startup_dark_logo,
        STARTUP_LOGO_WIDTH_RATIO,
    )
    _save_png(ROOT / "android/app/src/main/res/drawable-xxxhdpi/splash.png", android_splash_light)
    _save_png(ROOT / "android/app/src/main/res/drawable-night-xxxhdpi/splash.png", android_splash_dark)

    android12_splash_light = _compose_startup_canvas(
        ANDROID_12_SPLASH_SIZE,
        startup_light_logo,
        ANDROID_12_STARTUP_LOGO_WIDTH_RATIO,
    )
    android12_splash_dark = _compose_startup_canvas(
        ANDROID_12_SPLASH_SIZE,
        startup_dark_logo,
        ANDROID_12_STARTUP_LOGO_WIDTH_RATIO,
    )
    _save_png(ROOT / "android/app/src/main/res/drawable-xxxhdpi/splash_android12.png", android12_splash_light)
    _save_png(ROOT / "android/app/src/main/res/drawable-night-xxxhdpi/splash_android12.png", android12_splash_dark)

    # Android 12+ splash should use the full branded icon, not just the
    # foreground mark. Point the drawable to the generated splash bitmap.
    android12splash_xml = """<bitmap xmlns:android="http://schemas.android.com/apk/res/android"
    android:gravity="center"
    android:src="@drawable/splash_android12" />
"""
    ANDROID12_SPLASH_XML_TARGET.write_text(android12splash_xml, encoding="utf-8")
    print(f"wrote {ANDROID12_SPLASH_XML_TARGET.relative_to(ROOT)}")

    # iOS launch image set used by LaunchScreen.storyboard.
    launch_dir = ROOT / "ios/Runner/Assets.xcassets/LaunchImage.imageset"
    for filename, size in IOS_LAUNCH_IMAGE_SIZES.items():
        launch_img = _compose_startup_canvas(size, startup_light_logo, STARTUP_LOGO_WIDTH_RATIO)
        _save_png(launch_dir / filename, launch_img)
    for filename, size in IOS_LAUNCH_IMAGE_DARK_SIZES.items():
        launch_img = _compose_startup_canvas(size, startup_dark_logo, STARTUP_LOGO_WIDTH_RATIO)
        _save_png(launch_dir / filename, launch_img)

    launch_contents = """{
  "images" : [
    {
      "filename" : "LaunchImage.png",
      "idiom" : "universal",
      "scale" : "1x"
    },
    {
      "filename" : "LaunchImage@2x.png",
      "idiom" : "universal",
      "scale" : "2x"
    },
    {
      "filename" : "LaunchImage@3x.png",
      "idiom" : "universal",
      "scale" : "3x"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "LaunchImage-dark.png",
      "idiom" : "universal",
      "scale" : "1x"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "LaunchImage-dark@2x.png",
      "idiom" : "universal",
      "scale" : "2x"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "LaunchImage-dark@3x.png",
      "idiom" : "universal",
      "scale" : "3x"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
    (launch_dir / "Contents.json").write_text(launch_contents, encoding="utf-8")
    print(f"wrote {(launch_dir / 'Contents.json').relative_to(ROOT)}")

    launch_background_dir = ROOT / "ios/Runner/Assets.xcassets/LaunchBackground.imageset"
    _save_png(launch_background_dir / "background.png", Image.new("RGBA", (1, 1), IOS_LAUNCH_BACKGROUND_LIGHT))
    _save_png(launch_background_dir / "background-dark.png", Image.new("RGBA", (1, 1), IOS_LAUNCH_BACKGROUND_DARK))
    launch_background_contents = """{
  "images" : [
    {
      "filename" : "background.png",
      "idiom" : "universal",
      "scale" : "1x"
    },
    {
      "idiom" : "universal",
      "scale" : "2x"
    },
    {
      "idiom" : "universal",
      "scale" : "3x"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "background-dark.png",
      "idiom" : "universal",
      "scale" : "1x"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "idiom" : "universal",
      "scale" : "2x"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "idiom" : "universal",
      "scale" : "3x"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
    (launch_background_dir / "Contents.json").write_text(launch_background_contents, encoding="utf-8")
    print(f"wrote {(launch_background_dir / 'Contents.json').relative_to(ROOT)}")

    # Keep the archived imageset synced as well.
    zip_target = ROOT / "ios/Runner/Assets.xcassets/LaunchImage.imageset.zip"
    with zipfile.ZipFile(zip_target, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for src in sorted(launch_dir.iterdir()):
            if src.is_file():
                zf.write(src, arcname=f"LaunchImage.imageset/{src.name}")
    print(f"wrote {zip_target.relative_to(ROOT)}")


def _write_tray_icons(logo: Image.Image) -> None:
    colored_2048 = _compose_tray_icon(TRAY_SOURCE_SIZE, logo)
    white_logo = _recolor_logo(logo, TRAY_LIGHT_COLOR)
    white_2048 = _compose_tray_icon(TRAY_SOURCE_SIZE, white_logo)

    _save_png(ROOT / "assets/images/source/tray_icon.png", colored_2048)
    _save_png(ROOT / "assets/images/source/tray_icon_connected.png", colored_2048)
    _save_png(ROOT / "assets/images/source/tray_icon_disconnected.png", white_2048)

    colored_128 = colored_2048.resize((TRAY_OUTPUT_SIZE, TRAY_OUTPUT_SIZE), Image.Resampling.LANCZOS)
    white_128 = white_2048.resize((TRAY_OUTPUT_SIZE, TRAY_OUTPUT_SIZE), Image.Resampling.LANCZOS)
    _save_png(ROOT / "assets/images/tray_icon.png", colored_128)
    _save_png(ROOT / "assets/images/tray_icon_connected.png", colored_128)
    _save_png(ROOT / "assets/images/tray_icon_dark.png", white_128)
    _save_png(ROOT / "assets/images/tray_icon_disconnected.png", white_128)

    _save_ico(ROOT / "assets/images/tray_icon.ico", colored_2048, TRAY_ICO_SIZES)
    _save_ico(ROOT / "assets/images/tray_icon_connected.ico", colored_2048, TRAY_ICO_SIZES)
    _save_ico(ROOT / "assets/images/tray_icon_dark.ico", white_2048, TRAY_ICO_SIZES)
    _save_ico(ROOT / "assets/images/tray_icon_disconnected.ico", white_2048, TRAY_ICO_SIZES)


def main() -> None:
    logo = _render_logo()
    startup_light_logo = _load_logo_image(STARTUP_LOGO_LIGHT_PNG)
    startup_dark_logo = _load_logo_image(STARTUP_LOGO_DARK_PNG)
    logo_mono_white = _recolor_logo(logo, STAT_ICON_MONO_COLOR)
    master = _compose_master_icon(MASTER_ICON_SIZE, logo)
    apple_master = _compose_apple_icon(MASTER_ICON_SIZE, logo)
    android_master = _compose_master_icon(
        MASTER_ICON_SIZE,
        logo,
        ANDROID_LEGACY_CONTAINER_PAD_RATIO,
        ANDROID_LEGACY_CONTAINER_RADIUS_RATIO,
    )
    startup_light = _compose_startup_canvas(STARTUP_SOURCE_SIZE, startup_light_logo, STARTUP_LOGO_WIDTH_RATIO)
    startup_dark = _compose_startup_canvas(STARTUP_SOURCE_SIZE, startup_dark_logo, STARTUP_LOGO_WIDTH_RATIO)

    _write_android_launcher(android_master)
    _write_android_adaptive_icon(logo)
    _write_android_stat_icons(logo_mono_white)
    _write_android_banner(master)
    _write_ios_and_macos(apple_master, apple_master)
    _write_web(master)
    _write_windows_linux_sources(master, startup_light, startup_dark)
    _write_startup_splash_assets(startup_light_logo, startup_dark_logo)
    _write_tray_icons(logo)


if __name__ == "__main__":
    main()
