#!/usr/bin/env python3
"""用 macOS 自带的 sips 和 iconutil 从 Resources/AppIcon.png 生成应用图标。"""

import argparse
from pathlib import Path
import shutil
import subprocess


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", type=Path, default=Path.cwd(), help="项目根目录（默认当前目录）")
    ap.add_argument("--preview", action="store_true", help="输出 1024 PNG 并同步 README 图标")
    args = ap.parse_args()

    root = args.root.resolve()
    master = root / "Resources/AppIcon.png"
    iconset = root / "build/AppIcon.iconset"
    out_icns = root / "Resources/AppIcon.icns"
    iconset.mkdir(parents=True, exist_ok=True)

    for points in (16, 32, 128, 256, 512):
        for scale, suffix in ((1, ""), (2, "@2x")):
            target = iconset / f"icon_{points}x{points}{suffix}.png"
            pixels = points * scale
            if pixels == 1024:
                shutil.copyfile(master, target)
            else:
                subprocess.run(["sips", "-Z", str(pixels), master, "--out", target],
                               check=True, stdout=subprocess.DEVNULL)

    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out_icns], check=True)
    print(f"已生成 {out_icns}")

    if args.preview:
        shutil.copyfile(master, root / "build/AppIcon-preview.png")
        shutil.copyfile(iconset / "icon_256x256.png", root / "assets/readme/app-icon.png")


if __name__ == "__main__":
    main()
