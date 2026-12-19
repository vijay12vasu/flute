"""Generate Flute's minimalist black-and-white icon and brand artwork."""

from __future__ import annotations

import math
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

ROOT = Path(__file__).resolve().parent
RES = ROOT / "android" / "app" / "src" / "main" / "res"
MASTER = ROOT / "assets" / "branding" / "flute_icon_1024.png"
MARK = ROOT / "assets" / "branding" / "flute_mark.png"
BACKGROUND = (0, 0, 0)
WHITE = (255, 255, 255, 255)
SUPERSAMPLE = 8

# Geometry on 108x108 logical canvas (strictly inside 66% adaptive safe zone).
ANGLE_DEG = -35.0
RAD = math.radians(ANGLE_DEG)
UX, UY = math.cos(RAD), math.sin(RAD)
NX, NY = -UY, UX

FLUTE_CX, FLUTE_CY = 47.3, 60.0
HALF_LEN = 22.0
CAPSULE_R = 5.5
HOLE_R = 2.15
HOLE_OFFSETS = (-9.5, -1.5, 6.5)

ARC_ORIGIN_X = FLUTE_CX + (HALF_LEN + 2.2) * UX
ARC_ORIGIN_Y = FLUTE_CY + (HALF_LEN + 2.2) * UY
ARC_SPECS = (
    (9.2, -76.0, 6.0, 3.3),
    (15.6, -70.0, 0.0, 3.1),
)


def _arc_points(
    cx: float,
    cy: float,
    radius: float,
    start_deg: float,
    end_deg: float,
    scale: float,
    steps: int = 48,
) -> list[tuple[float, float]]:
    pts: list[tuple[float, float]] = []
    for i in range(steps + 1):
        a = math.radians(start_deg + (end_deg - start_deg) * (i / steps))
        pts.append(((cx + radius * math.cos(a)) * scale, (cy + radius * math.sin(a)) * scale))
    return pts


def render_flute_emblem(
    size: int,
    *,
    with_background: bool = True,
    logical_size: float = 108.0,
) -> Image.Image:
    working_size = size * SUPERSAMPLE
    scale = working_size / logical_size

    bg = (*BACKGROUND, 255) if with_background else (0, 0, 0, 0)
    image = Image.new("RGBA", (working_size, working_size), bg)

    # White silhouette alpha mask for flute body minus 3 negative-space tone holes.
    flute_mask = Image.new("L", (working_size, working_size), 0)
    flute_draw = ImageDraw.Draw(flute_mask)

    p1x = (FLUTE_CX - HALF_LEN * UX) * scale
    p1y = (FLUTE_CY - HALF_LEN * UY) * scale
    p2x = (FLUTE_CX + HALF_LEN * UX) * scale
    p2y = (FLUTE_CY + HALF_LEN * UY) * scale
    cap_r = CAPSULE_R * scale

    flute_draw.line([(p1x, p1y), (p2x, p2y)], fill=255, width=round(cap_r * 2))
    flute_draw.ellipse((p1x - cap_r, p1y - cap_r, p1x + cap_r, p1y + cap_r), fill=255)
    flute_draw.ellipse((p2x - cap_r, p2y - cap_r, p2x + cap_r, p2y + cap_r), fill=255)

    hole_mask = Image.new("L", (working_size, working_size), 0)
    hole_draw = ImageDraw.Draw(hole_mask)
    hole_r = HOLE_R * scale
    for offset in HOLE_OFFSETS:
        hx = (FLUTE_CX + offset * UX) * scale
        hy = (FLUTE_CY + offset * UY) * scale
        hole_draw.ellipse((hx - hole_r, hy - hole_r, hx + hole_r, hy + hole_r), fill=255)

    flute_mask = ImageChops.subtract(flute_mask, hole_mask)

    # Add the curved soundwave / breath arcs flowing from the top end using a
    # continuous circle sweep so thick arcs have zero miter/joint artifacts.
    for radius, start_deg, end_deg, stroke_w in ARC_SPECS:
        pts = _arc_points(
            ARC_ORIGIN_X,
            ARC_ORIGIN_Y,
            radius,
            start_deg,
            end_deg,
            scale,
            steps=240,
        )
        r_cap = (stroke_w * scale) / 2.0
        arc_mask = Image.new("L", (working_size, working_size), 0)
        arc_draw = ImageDraw.Draw(arc_mask)
        for px, py in pts:
            arc_draw.ellipse(
                (px - r_cap, py - r_cap, px + r_cap, py + r_cap),
                fill=255,
            )
        flute_mask = ImageChops.lighter(flute_mask, arc_mask)

    white_layer = Image.new("RGBA", (working_size, working_size), WHITE)
    white_layer.putalpha(flute_mask)
    image = Image.alpha_composite(image, white_layer)
    return image.resize((size, size), Image.Resampling.LANCZOS)


def vector_paths_for_android() -> tuple[str, list[tuple[str, float]]]:
    p1x = FLUTE_CX - HALF_LEN * UX
    p1y = FLUTE_CY - HALF_LEN * UY
    p2x = FLUTE_CX + HALF_LEN * UX
    p2y = FLUTE_CY + HALF_LEN * UY
    r = CAPSULE_R
    # Capsule perimeter: A -> B -> arc around P2 -> C -> D -> arc around P1 -> A
    ax, ay = p1x + r * NX, p1y + r * NY
    bx, by = p2x + r * NX, p2y + r * NY
    cx, cy = p2x - r * NX, p2y - r * NY
    dx, dy = p1x - r * NX, p1y - r * NY
    capsule = (
        f"M{ax:.2f},{ay:.2f} "
        f"L{bx:.2f},{by:.2f} "
        f"A{r:.2f},{r:.2f} 0 1,0 {cx:.2f},{cy:.2f} "
        f"L{dx:.2f},{dy:.2f} "
        f"A{r:.2f},{r:.2f} 0 1,0 {ax:.2f},{ay:.2f} Z"
    )
    holes = []
    hr = HOLE_R
    for offset in HOLE_OFFSETS:
        hx = FLUTE_CX + offset * UX
        hy = FLUTE_CY + offset * UY
        holes.append(
            f"M{hx + hr:.2f},{hy:.2f} "
            f"A{hr:.2f},{hr:.2f} 0 1,0 {hx - hr:.2f},{hy:.2f} "
            f"A{hr:.2f},{hr:.2f} 0 1,0 {hx + hr:.2f},{hy:.2f} Z"
        )
    flute_with_holes = f"{capsule} {' '.join(holes)}"

    arcs: list[tuple[str, float]] = []
    for radius, start_deg, end_deg, stroke_w in ARC_SPECS:
        sr = math.radians(start_deg)
        er = math.radians(end_deg)
        sx = ARC_ORIGIN_X + radius * math.cos(sr)
        sy = ARC_ORIGIN_Y + radius * math.sin(sr)
        ex = ARC_ORIGIN_X + radius * math.cos(er)
        ey = ARC_ORIGIN_Y + radius * math.sin(er)
        arcs.append((f"M{sx:.2f},{sy:.2f} A{radius:.2f},{radius:.2f} 0 0,1 {ex:.2f},{ey:.2f}", stroke_w))
    return flute_with_holes, arcs


def write_adaptive_vector(path: Path, flute_path: str, arcs: list[tuple[str, float]]) -> None:
    arc_xml = "\n".join(
        f"""    <path
        android:fillColor="#00000000"
        android:pathData="{d}"
        android:strokeColor="#FFFFFFFF"
        android:strokeLineCap="round"
        android:strokeWidth="{w:.1f}" />"""
        for d, w in arcs
    )
    xml = f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:fillColor="#FFFFFFFF"
        android:fillType="evenOdd"
        android:pathData="{flute_path}" />
{arc_xml}
</vector>
"""
    path.write_text(xml, encoding="utf-8")


def main() -> None:
    icon = render_flute_emblem(1024, with_background=True)
    mark = render_flute_emblem(256, with_background=False)
    MASTER.parent.mkdir(parents=True, exist_ok=True)
    icon.save(MASTER, optimize=True)
    mark.save(MARK, optimize=True)

    densities = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
    for density, size in densities.items():
        folder = RES / f"mipmap-{density}"
        folder.mkdir(parents=True, exist_ok=True)
        mipmap = icon.resize((size, size), Image.Resampling.LANCZOS)
        mipmap.save(folder / "ic_launcher.png", optimize=True)
        round_icon = mipmap.copy()
        mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, size - 1, size - 1), fill=255)
        round_icon.putalpha(mask)
        round_icon.save(folder / "ic_launcher_round.png", optimize=True)

    launch_sizes = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
    for density, size in launch_sizes.items():
        folder = RES / f"drawable-{density}"
        folder.mkdir(parents=True, exist_ok=True)
        render_flute_emblem(size, with_background=True).save(folder / "launch_logo.png", optimize=True)

    flute_path, arcs = vector_paths_for_android()
    write_adaptive_vector(RES / "drawable" / "ic_launcher_foreground.xml", flute_path, arcs)
    write_adaptive_vector(RES / "drawable" / "ic_launcher_monochrome.xml", flute_path, arcs)

    for stale_foreground in RES.glob("drawable*/ic_launcher_foreground.png"):
        stale_foreground.unlink()
    print(f"Wrote Flute monochrome artwork: {MASTER}, {MARK}")


if __name__ == "__main__":
    main()
