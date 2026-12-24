"""Generate Flute's 5-bar symmetrical diamond soundwave icon and brand artwork."""

from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "android" / "app" / "src" / "main" / "res"
MASTER = ROOT / "assets" / "branding" / "flute_icon_1024.png"
MARK = ROOT / "assets" / "branding" / "flute_mark.png"
BACKGROUND = (0, 0, 0)
WHITE = (255, 255, 255, 255)
SUPERSAMPLE = 8

# Exact 5-bar diamond soundwave geometry on the 108x108 adaptive viewport
# (center x=54.0, y=54.0). All bars share width=7.6, gap=3.8 (pitch=11.4),
# and full semicircle caps rx=ry=3.8.
LOGICAL_SIZE = 108.0
CENTER = 54.0
BAR_WIDTH = 7.6
CAP_RADIUS = 3.8
BAR_SPECS: tuple[tuple[float, float, float, float], ...] = (
    (27.4, 35.0, 44.0, 64.0),  # Bar 1 (far left, h=20.0)
    (38.8, 46.4, 35.0, 73.0),  # Bar 2 (mid left, h=38.0)
    (50.2, 57.8, 26.0, 82.0),  # Bar 3 (center,   h=56.0)
    (61.6, 69.2, 35.0, 73.0),  # Bar 4 (mid right, h=38.0)
    (73.0, 80.6, 44.0, 64.0),  # Bar 5 (far right, h=20.0)
)

# Full-bleed PNG exports scale proportionally around center so the center bar
# fills 60% of the icon height (56.0 * (64.8 / 56.0) = 64.8 / 108.0).
FULL_BLEED_CONTENT_SCALE = (0.60 * LOGICAL_SIZE) / 56.0


def render_flute_emblem(
    size: int,
    *,
    with_background: bool = True,
    content_scale: float = 1.0,
) -> Image.Image:
    working_size = size * SUPERSAMPLE
    px_scale = working_size / LOGICAL_SIZE

    bg = (*BACKGROUND, 255) if with_background else (0, 0, 0, 0)
    image = Image.new("RGBA", (working_size, working_size), bg)

    mask = Image.new("L", (working_size, working_size), 0)
    draw = ImageDraw.Draw(mask)

    r_scaled = CAP_RADIUS * content_scale * px_scale
    for x0, x1, y0, y1 in BAR_SPECS:
        sx0 = (CENTER + (x0 - CENTER) * content_scale) * px_scale
        sx1 = (CENTER + (x1 - CENTER) * content_scale) * px_scale
        sy0 = (CENTER + (y0 - CENTER) * content_scale) * px_scale
        sy1 = (CENTER + (y1 - CENTER) * content_scale) * px_scale

        # Straight pill body between cap centers + full semicircle caps.
        draw.rectangle((sx0, sy0 + r_scaled, sx1, sy1 - r_scaled), fill=255)
        draw.ellipse((sx0, sy0, sx1, sy0 + 2.0 * r_scaled), fill=255)
        draw.ellipse((sx0, sy1 - 2.0 * r_scaled, sx1, sy1), fill=255)

    white_layer = Image.new("RGBA", (working_size, working_size), WHITE)
    white_layer.putalpha(mask)
    image = Image.alpha_composite(image, white_layer)
    return image.resize((size, size), Image.Resampling.LANCZOS)


def vector_bar_paths_for_android() -> list[str]:
    paths: list[str] = []
    r = CAP_RADIUS
    for x0, x1, y0, y1 in BAR_SPECS:
        cy_top = y0 + r
        cy_bot = y1 - r
        paths.append(
            f"M{x0:.1f},{cy_top:.1f} "
            f"A{r:.1f},{r:.1f} 0 0,1 {x1:.1f},{cy_top:.1f} "
            f"L{x1:.1f},{cy_bot:.1f} "
            f"A{r:.1f},{r:.1f} 0 0,1 {x0:.1f},{cy_bot:.1f} Z"
        )
    return paths


def write_adaptive_background(path: Path) -> None:
    xml = """<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item>
        <shape android:shape="rectangle">
            <solid android:color="#FF000000" />
        </shape>
    </item>
</layer-list>
"""
    path.write_text(xml, encoding="utf-8")


def write_adaptive_vector(path: Path, bar_paths: list[str]) -> None:
    path_nodes = "\n".join(
        f"""    <path
        android:fillColor="#FFFFFFFF"
        android:pathData="{d}" />"""
        for d in bar_paths
    )
    xml = f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
{path_nodes}
</vector>
"""
    path.write_text(xml, encoding="utf-8")


def main() -> None:
    icon = render_flute_emblem(
        1024,
        with_background=True,
        content_scale=FULL_BLEED_CONTENT_SCALE,
    )
    mark = render_flute_emblem(
        256,
        with_background=False,
        content_scale=FULL_BLEED_CONTENT_SCALE,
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
        round_icon = mipmap.copy()
        mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, size - 1, size - 1), fill=255)
        round_icon.putalpha(mask)
        round_icon.save(folder / "ic_launcher_round.png", optimize=True)

    launch_sizes = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
    for density, size in launch_sizes.items():
        folder = RES / f"drawable-{density}"
        folder.mkdir(parents=True, exist_ok=True)
        render_flute_emblem(
            size,
            with_background=True,
            content_scale=1.0,
        ).save(folder / "launch_logo.png", optimize=True)

    write_adaptive_background(RES / "drawable" / "ic_launcher_background.xml")
    bar_paths = vector_bar_paths_for_android()
    write_adaptive_vector(RES / "drawable" / "ic_launcher_foreground.xml", bar_paths)
    write_adaptive_vector(RES / "drawable" / "ic_launcher_monochrome.xml", bar_paths)

    allowed_drawables = {
        RES / "drawable" / "ic_launcher_background.xml",
        RES / "drawable" / "ic_launcher_foreground.xml",
        RES / "drawable" / "ic_launcher_monochrome.xml",
    }
    for stale in RES.glob("drawable*/ic_launcher*"):
        if stale not in allowed_drawables and stale.is_file():
            stale.unlink()

    print(f"Wrote Flute 5-bar diamond soundwave artwork: {MASTER}, {MARK}")


if __name__ == "__main__":
    main()
