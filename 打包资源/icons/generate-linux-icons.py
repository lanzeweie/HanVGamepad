#!/usr/bin/env python3
"""Generate the 13 standard hicolor PNG icons for HanVGamepad on Linux."""

from pathlib import Path
from PIL import Image

SIZES = (16, 22, 24, 32, 36, 48, 64, 72, 96, 128, 192, 256, 512)


def main() -> None:
    icons_dir = Path(__file__).resolve().parent
    src_path = icons_dir / "app-512.png"
    hicolor_dir = icons_dir / "hicolor"

    if not src_path.is_file():
        raise FileNotFoundError(f"Source icon not found: {src_path}")

    with Image.open(src_path) as img:
        rgba = img.convert("RGBA")
        if rgba.size[0] != rgba.size[1]:
            raise ValueError(f"Source icon must be square, got {rgba.size}")

        for size in SIZES:
            out_path = hicolor_dir / f"{size}x{size}" / "apps" / "HanVGamepad.png"
            out_path.parent.mkdir(parents=True, exist_ok=True)

            if rgba.size == (size, size):
                resized = rgba.copy()
            else:
                resized = rgba.resize((size, size), Image.Resampling.LANCZOS)

            resized.save(out_path, format="PNG", optimize=True)
            print(f"generated {out_path} ({size}x{size})")

    print(f"done: {len(SIZES)} icons written under {hicolor_dir}")


if __name__ == "__main__":
    main()
