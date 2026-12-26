"""Generate Flute's violet layered-wave eighth-note icon and brand artwork."""

from __future__ import annotations

import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "android" / "app" / "src" / "main" / "res"
MASTER = ROOT / "assets" / "branding" / "flute_icon_1024.png"
MARK = ROOT / "assets" / "branding" / "flute_mark.png"
SUPERSAMPLE = 6

LOGICAL_SIZE = 108.0
CENTER = 54.0

# Slightly larger scale for full-bleed square & rounded squircle exports so the
# eighth note matches the bold framing of the reference icon.
FULL_BLEED_NOTE_SCALE = 1.32
FULL_BLEED_NOTE_DY = -2.2


def _quad_bezier(
    p0: tuple[float, float],
    p1: tuple[float, float],
    p2: tuple[float, float],
    steps: int = 40,
) -> list[tuple[float, float]]:
    pts: list[tuple[float, float]] = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        x = u * u * p0[0] + 2.0 * u * t * p1[0] + t * t * p2[0]
        y = u * u * p0[1] + 2.0 * u * t * p1[1] + t * t * p2[1]
        pts.append((x, y))
    return pts


def _cubic_bezier(
    p0: tuple[float, float],
    p1: tuple[float, float],
    p2: tuple[float, float],
    p3: tuple[float, float],
    steps: int = 40,
) -> list[tuple[float, float]]:
    pts: list[tuple[float, float]] = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        x = (
            u * u * u * p0[0]
            + 3.0 * u * u * t * p1[0]
            + 3.0 * u * t * t * p2[0]
            + t * t * t * p3[0]
        )
        y = (
            u * u * u * p0[1]
            + 3.0 * u * u * t * p1[1]
            + 3.0 * u * t * t * p2[1]
            + t * t * t * p3[1]
        )
        pts.append((x, y))
    return pts


def _rotate_point(
    x: float,
    y: float,
    cx: float,
    cy: float,
    deg: float,
) -> tuple[float, float]:
    rad = math.radians(deg)
    cos_a = math.cos(rad)
    sin_a = math.sin(rad)
    dx = x - cx
    dy = y - cy
    return (cx + dx * cos_a - dy * sin_a, cy + dx * sin_a + dy * cos_a)


def _scale_pt(
    pt: tuple[float, float],
    content_scale: float,
    px_scale: float,
    dx: float = 0.0,
    dy: float = 0.0,
) -> tuple[float, float]:
    lx = CENTER + (pt[0] + dx - CENTER) * content_scale
    ly = CENTER + (pt[1] + dy - CENTER) * content_scale
    return (lx * px_scale, ly * px_scale)


def _linear_vertical_gradient(
    width: int,
    height: int,
    stops: list[tuple[float, tuple[int, int, int, int]]],
) -> Image.Image:
    # Build 1px column then resize horizontally for speed and crispness.
    strip = Image.new("RGBA", (1, height))
    pixels = strip.load()
    for y in range(height):
        t = y / max(1, height - 1)
        color = stops[-1][1]
        for idx in range(len(stops) - 1):
            t0, c0 = stops[idx]
            t1, c1 = stops[idx + 1]
            if t0 <= t <= t1:
                local = (t - t0) / max(1e-6, t1 - t0)
                color = tuple(
                    int(round(c0[c] + (c1[c] - c0[c]) * local)) for c in range(4)
                )
                break
        pixels[0, y] = color
    return strip.resize((width, height), Image.Resampling.NEAREST)


def _draw_layered_wave_background(working_size: int) -> Image.Image:
    px_scale = working_size / LOGICAL_SIZE
    bg = _linear_vertical_gradient(
        working_size,
        working_size,
        [
            (0.0, (139, 61, 255, 255)),  # #8B3DFF
            (0.55, (126, 34, 206, 255)),  # #7E22CE
            (1.0, (91, 24, 182, 255)),  # #5B18B6
        ],
    )

    # Back wave band sweeping upward toward the right
    back_curve = _quad_bezier((0.0, 72.0), (46.0, 84.0), (108.0, 58.0), steps=64)
    back_poly = [(x * px_scale, y * px_scale) for x, y in back_curve] + [
        (working_size, working_size),
        (0.0, working_size),
    ]
    back_grad = _linear_vertical_gradient(
        working_size,
        working_size,
        [
            (0.52, (91, 24, 182, 255)),  # #5B18B6
            (1.0, (76, 29, 149, 255)),  # #4C1D95
        ],
    )
    back_mask = Image.new("L", (working_size, working_size), 0)
    ImageDraw.Draw(back_mask).polygon(back_poly, fill=255)
    back_grad.putalpha(back_mask)
    bg = Image.alpha_composite(bg, back_grad)

    stroke_layer = Image.new("RGBA", (working_size, working_size), (0, 0, 0, 0))
    stroke_draw = ImageDraw.Draw(stroke_layer)
    stroke_draw.line(
        [(x * px_scale, y * px_scale) for x, y in back_curve],
        fill=(53, 8, 98, 220),
        width=max(1, int(round(1.0 * px_scale))),
    )
    bg = Image.alpha_composite(bg, stroke_layer)

    # Front wave band sweeping downward from left across front
    front_curve = _quad_bezier((0.0, 63.0), (56.0, 82.0), (108.0, 79.0), steps=64)
    front_poly = [(x * px_scale, y * px_scale) for x, y in front_curve] + [
        (working_size, working_size),
        (0.0, working_size),
    ]
    front_grad = _linear_vertical_gradient(
        working_size,
        working_size,
        [
            (0.58, (67, 15, 122, 255)),  # #430F7A
            (1.0, (46, 5, 78, 255)),  # #2E054E
        ],
    )
    front_mask = Image.new("L", (working_size, working_size), 0)
    ImageDraw.Draw(front_mask).polygon(front_poly, fill=255)
    front_grad.putalpha(front_mask)
    bg = Image.alpha_composite(bg, front_grad)

    front_stroke = Image.new("RGBA", (working_size, working_size), (0, 0, 0, 0))
    ImageDraw.Draw(front_stroke).line(
        [(x * px_scale, y * px_scale) for x, y in front_curve],
        fill=(36, 3, 62, 235),
        width=max(1, int(round(1.1 * px_scale))),
    )
    return Image.alpha_composite(bg, front_stroke)


def _eighth_note_polygons(
    content_scale: float,
    px_scale: float,
    dx: float = 0.0,
    dy: float = 0.0,
) -> tuple[
    list[tuple[float, float]],
    list[tuple[float, float]],
    list[tuple[float, float]],
    list[tuple[float, float]],
]:
    # Stem + sweeping flag
    stem_flag_pts: list[tuple[float, float]] = [
        (48.8, 69.0),
        (43.2, 29.5),
        (50.6, 29.5),
    ]
    stem_flag_pts.extend(
        _cubic_bezier((50.6, 29.5), (63.8, 31.2), (70.6, 41.8), (68.8, 55.5), 48)[1:]
    )
    stem_flag_pts.extend(
        _cubic_bezier((68.8, 55.5), (65.4, 45.8), (59.8, 40.4), (52.4, 38.6), 48)[1:]
    )
    stem_flag_pts.append((54.7, 65.2))
    stem_flag_scaled = [
        _scale_pt(p, content_scale, px_scale, dx, dy) for p in stem_flag_pts
    ]

    # Tilted oval notehead (cx=46.8, cy=69.2, rx=9.2, ry=6.1, -22 deg)
    cx, cy, rx, ry, rot = 46.8, 69.2, 9.2, 6.1, -22.0
    notehead_pts: list[tuple[float, float]] = []
    for i in range(64):
        ang = (2.0 * math.pi * i) / 64.0
        px = cx + rx * math.cos(ang)
        py = cy + ry * math.sin(ang)
        notehead_pts.append(_rotate_point(px, py, cx, cy, rot))
    notehead_scaled = [
        _scale_pt(p, content_scale, px_scale, dx, dy) for p in notehead_pts
    ]

    # Flag upper-right clean specular highlight
    flag_hl_pts = _cubic_bezier(
        (49.6, 30.6), (61.5, 32.2), (67.4, 41.2), (67.2, 51.2), 36
    ) + _cubic_bezier(
        (67.2, 51.2), (66.0, 42.5), (59.8, 34.4), (49.2, 32.8), 36
    )[1:]
    flag_hl_scaled = [
        _scale_pt(p, content_scale, px_scale, dx, dy) for p in flag_hl_pts
    ]

    # Notehead upper-left shoulder highlight (defined in local ellipse space then rotated)
    nh_hl_outer = _cubic_bezier((38.8, 69.0), (39.6, 64.8), (43.8, 63.6), (48.0, 64.0), 28)
    nh_hl_inner = _cubic_bezier((48.0, 64.0), (44.2, 64.8), (41.0, 66.4), (38.8, 69.0), 28)
    nh_hl_pts = [
        _rotate_point(p[0], p[1], cx, cy, rot)
        for p in (nh_hl_outer + nh_hl_inner[1:])
    ]
    nh_hl_scaled = [
        _scale_pt(p, content_scale, px_scale, dx, dy) for p in nh_hl_pts
    ]

    return stem_flag_scaled, notehead_scaled, flag_hl_scaled, nh_hl_scaled


def render_flute_emblem(
    size: int,
    *,
    with_background: bool = True,
    content_scale: float = 1.0,
    note_dy: float = 0.0,
    rounded_squircle: bool = False,
    rounded_circle: bool = False,
) -> Image.Image:
    working_size = size * SUPERSAMPLE
    px_scale = working_size / LOGICAL_SIZE

    if with_background:
        image = _draw_layered_wave_background(working_size)
    else:
        image = Image.new("RGBA", (working_size, working_size), (0, 0, 0, 0))

    # Subtle drop shadow behind the eighth note
    sh_stem, sh_head, _, _ = _eighth_note_polygons(
        content_scale, px_scale, dx=1.0, dy=note_dy + 1.6
    )
    shadow_layer = Image.new("RGBA", (working_size, working_size), (0, 0, 0, 0))
    sh_draw = ImageDraw.Draw(shadow_layer)
    sh_color = (26, 4, 52, 58) if with_background else (0, 0, 0, 48)
    sh_draw.polygon(sh_stem, fill=sh_color)
    sh_draw.polygon(sh_head, fill=sh_color)
    image = Image.alpha_composite(image, shadow_layer)

    # Main soft-lavender white note body
    stem_poly, head_poly, flag_hl_poly, nh_hl_poly = _eighth_note_polygons(
        content_scale, px_scale, dy=note_dy
    )
    note_mask = Image.new("L", (working_size, working_size), 0)
    mask_draw = ImageDraw.Draw(note_mask)
    mask_draw.polygon(stem_poly, fill=255)
    mask_draw.polygon(head_poly, fill=255)

    note_grad = _linear_vertical_gradient(
        working_size,
        working_size,
        [
            (0.0, (250, 246, 255, 255)),  # #FAF6FF
            (0.6, (245, 238, 255, 255)),  # #F5EEFF
            (1.0, (233, 220, 255, 255)),  # #E9DCFF
        ],
    )
    note_grad.putalpha(note_mask)
    image = Image.alpha_composite(image, note_grad)

    # Crisp pure-white edge specular highlights
    hl_layer = Image.new("RGBA", (working_size, working_size), (0, 0, 0, 0))
    hl_draw = ImageDraw.Draw(hl_layer)
    hl_draw.polygon(flag_hl_poly, fill=(255, 255, 255, 235))
    hl_draw.polygon(nh_hl_poly, fill=(255, 255, 255, 225))
    image = Image.alpha_composite(image, hl_layer)

    if rounded_circle:
        circle_mask = Image.new("L", (working_size, working_size), 0)
        ImageDraw.Draw(circle_mask).ellipse(
            (0, 0, working_size - 1, working_size - 1),
            fill=255,
        )
        image.putalpha(circle_mask)
    elif rounded_squircle:
        squircle_mask = Image.new("L", (working_size, working_size), 0)
        radius = int(round(working_size * 0.225))
        ImageDraw.Draw(squircle_mask).rounded_rectangle(
            (0, 0, working_size - 1, working_size - 1),
            radius=radius,
            fill=255,
        )
        image.putalpha(squircle_mask)

    return image.resize((size, size), Image.Resampling.LANCZOS)


def write_adaptive_background(path: Path) -> None:
    xml = """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:pathData="M0,0 L108,0 L108,108 L0,108 Z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:endX="54"
                android:endY="108"
                android:startX="54"
                android:startY="0"
                android:type="linear">
                <item android:color="#FF8B3DFF" android:offset="0.0" />
                <item android:color="#FF7E22CE" android:offset="0.55" />
                <item android:color="#FF5B18B6" android:offset="1.0" />
            </gradient>
        </aapt:attr>
    </path>
    <path android:pathData="M0,72 Q46,84 108,58 L108,108 L0,108 Z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:endX="54"
                android:endY="108"
                android:startX="54"
                android:startY="56"
                android:type="linear">
                <item android:color="#FF5B18B6" android:offset="0.0" />
                <item android:color="#FF4C1D95" android:offset="1.0" />
            </gradient>
        </aapt:attr>
    </path>
    <path
        android:pathData="M0,72 Q46,84 108,58"
        android:strokeColor="#DC350862"
        android:strokeWidth="1.0" />
    <path android:pathData="M0,63 Q56,82 108,79 L108,108 L0,108 Z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:endX="54"
                android:endY="108"
                android:startX="54"
                android:startY="63"
                android:type="linear">
                <item android:color="#FF430F7A" android:offset="0.0" />
                <item android:color="#FF2E054E" android:offset="1.0" />
            </gradient>
        </aapt:attr>
    </path>
    <path
        android:pathData="M0,63 Q56,82 108,79"
        android:strokeColor="#EB24033E"
        android:strokeWidth="1.1" />
</vector>
"""
    path.write_text(xml, encoding="utf-8")


def write_adaptive_foreground(path: Path) -> None:
    xml = """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <group
        android:translateX="1.0"
        android:translateY="1.6">
        <path
            android:fillColor="#3A1A0434"
            android:pathData="M48.8,69.0 L43.2,29.5 L50.6,29.5 C63.8,31.2 70.6,41.8 68.8,55.5 C65.4,45.8 59.8,40.4 52.4,38.6 L54.7,65.2 Z" />
        <group
            android:pivotX="46.8"
            android:pivotY="69.2"
            android:rotation="-22">
            <path
                android:fillColor="#3A1A0434"
                android:pathData="M37.6,69.2 A9.2,6.1 0 1,0 56.0,69.2 A9.2,6.1 0 1,0 37.6,69.2 Z" />
        </group>
    </group>
    <path android:pathData="M48.8,69.0 L43.2,29.5 L50.6,29.5 C63.8,31.2 70.6,41.8 68.8,55.5 C65.4,45.8 59.8,40.4 52.4,38.6 L54.7,65.2 Z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:endX="56"
                android:endY="75"
                android:startX="46"
                android:startY="29"
                android:type="linear">
                <item android:color="#FFFAF6FF" android:offset="0.0" />
                <item android:color="#FFF5EEFF" android:offset="0.6" />
                <item android:color="#FFE9DCFF" android:offset="1.0" />
            </gradient>
        </aapt:attr>
    </path>
    <group
        android:pivotX="46.8"
        android:pivotY="69.2"
        android:rotation="-22">
        <path android:pathData="M37.6,69.2 A9.2,6.1 0 1,0 56.0,69.2 A9.2,6.1 0 1,0 37.6,69.2 Z">
            <aapt:attr name="android:fillColor">
                <gradient
                    android:endX="52"
                    android:endY="75"
                    android:startX="40"
                    android:startY="63"
                    android:type="linear">
                    <item android:color="#FFF8F3FF" android:offset="0.0" />
                    <item android:color="#FFE9DCFF" android:offset="1.0" />
                </gradient>
            </aapt:attr>
        </path>
        <path
            android:fillColor="#E6FFFFFF"
            android:pathData="M38.8,69.0 C39.6,64.8 43.8,63.6 48.0,64.0 C44.2,64.8 41.0,66.4 38.8,69.0 Z" />
    </group>
    <path
        android:fillColor="#EBFFFFFF"
        android:pathData="M49.6,30.6 C61.5,32.2 67.4,41.2 67.2,51.2 C66.0,42.5 59.8,34.4 49.2,32.8 Z" />
</vector>
"""
    path.write_text(xml, encoding="utf-8")


def write_adaptive_monochrome(path: Path) -> None:
    xml = """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:fillColor="#FFFFFFFF"
        android:pathData="M48.8,69.0 L43.2,29.5 L50.6,29.5 C63.8,31.2 70.6,41.8 68.8,55.5 C65.4,45.8 59.8,40.4 52.4,38.6 L54.7,65.2 Z" />
    <group
        android:pivotX="46.8"
        android:pivotY="69.2"
        android:rotation="-22">
        <path
            android:fillColor="#FFFFFFFF"
            android:pathData="M37.6,69.2 A9.2,6.1 0 1,0 56.0,69.2 A9.2,6.1 0 1,0 37.6,69.2 Z" />
    </group>
    <path
        android:fillColor="#00000000"
        android:pathData="M24,75.5 Q54,83.5 84,71.5"
        android:strokeColor="#FFFFFFFF"
        android:strokeLineCap="round"
        android:strokeWidth="2.4" />
</vector>
"""
    path.write_text(xml, encoding="utf-8")


def main() -> None:
    icon = render_flute_emblem(
        1024,
        with_background=True,
        content_scale=FULL_BLEED_NOTE_SCALE,
        note_dy=FULL_BLEED_NOTE_DY,
        rounded_squircle=False,
    )
    mark = render_flute_emblem(
        256,
        with_background=True,
        content_scale=FULL_BLEED_NOTE_SCALE,
        note_dy=FULL_BLEED_NOTE_DY,
        rounded_squircle=True,
    )
    MASTER.parent.mkdir(parents=True, exist_ok=True)
    icon.save(MASTER, optimize=True)
    mark.save(MARK, optimize=True)

    densities = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
    for density, size in densities.items():
        folder = RES / f"mipmap-{density}"
        folder.mkdir(parents=True, exist_ok=True)
        mipmap = icon.resize((size, size), Image.Resampling.LANCZOS)
        mipmap.save(folder / "ic_launcher.png", optimize=True)
        render_flute_emblem(
            size,
            with_background=True,
            content_scale=FULL_BLEED_NOTE_SCALE,
            note_dy=FULL_BLEED_NOTE_DY,
            rounded_circle=True,
        ).save(folder / "ic_launcher_round.png", optimize=True)

    launch_sizes = {
        "mdpi": 108,
        "hdpi": 162,
        "xhdpi": 216,
        "xxhdpi": 324,
        "xxxhdpi": 432,
    }
    for density, size in launch_sizes.items():
        folder = RES / f"drawable-{density}"
        folder.mkdir(parents=True, exist_ok=True)
        render_flute_emblem(
            size,
            with_background=False,
            content_scale=1.0,
            rounded_squircle=False,
        ).save(folder / "launch_logo.png", optimize=True)

    write_adaptive_background(RES / "drawable" / "ic_launcher_background.xml")
    write_adaptive_foreground(RES / "drawable" / "ic_launcher_foreground.xml")
    write_adaptive_monochrome(RES / "drawable" / "ic_launcher_monochrome.xml")

    allowed_drawables = {
        RES / "drawable" / "ic_launcher_background.xml",
        RES / "drawable" / "ic_launcher_foreground.xml",
        RES / "drawable" / "ic_launcher_monochrome.xml",
    }
    for stale in RES.glob("drawable*/ic_launcher*"):
        if stale not in allowed_drawables and stale.is_file():
            stale.unlink()

    # Keep native splash background matte obsidian (#0C0C0E) while launcher
    # icons keep the violet layered-wave artwork.
    colors_xml = RES / "values" / "colors.xml"
    if colors_xml.exists():
        text = colors_xml.read_text(encoding="utf-8")
        if "#7E22CE" in text:
            colors_xml.write_text(
                text.replace("#7E22CE", "#0C0C0E"),
                encoding="utf-8",
            )

    print(f"Wrote Flute violet layered-wave eighth-note artwork: {MASTER}, {MARK}")


if __name__ == "__main__":
    main()
