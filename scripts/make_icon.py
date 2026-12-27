#!/usr/bin/env python3
"""为 HopBar 生成 AppIcon.icns。

产出
----
    <root>/build/AppIcon.iconset/     —— 10 个规定切片
    <root>/Resources/AppIcon.icns     —— 交给 build 脚本嵌入 .app

依赖
----
    Pillow（pip install pillow）与系统自带的 iconutil。

主体图形
--------
    「两个节点 + 中间链路」：左为前置中转节点、右为家庭带宽出口节点，
    中间粗连杆表示承压的 socket 链路 —— 与工具语义（监控链式代理某一段）一致。

几何依据（Big Sur 之后的图标网格，务必遵守）
------------------------------------------
    1024 画布 / 内容区 824 居中 / 圆角半径 185.4 = 0.225 × content
    content = 0.8047 × size，margin = (size - content) / 2
"""

import argparse
import os
import subprocess

from PIL import Image, ImageDraw

CONTENT_RATIO = 824.0 / 1024.0
CORNER_RATIO = 185.4 / 824.0

NODE_R = 0.126
NODE_LX = 0.205
NODE_RX = 0.795
BAR_HALF = 0.050

BG_TOP = (30, 58, 100)
BG_BOTTOM = (11, 20, 34)
GLYPH_LEFT = (52, 211, 153)
GLYPH_RIGHT = (56, 189, 248)

SUPERSAMPLE = 4

ICONSET_SPECS = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def optical_scale(size):
    """小尺寸光学补偿：缩略图会稀释笔画，适当加粗主体以维持识别度。"""
    if size >= 64:
        return 1.0
    if size >= 32:
        return 1.12
    return 1.30


def vertical_gradient(size, top, bottom):
    grad = Image.new("RGBA", (1, size))
    for y in range(size):
        grad.putpixel((0, y), lerp(top, bottom, y / max(1, size - 1)) + (255,))
    return grad.resize((size, size), Image.NEAREST)


def horizontal_gradient(size, left, right, x_start, x_end):
    grad = Image.new("RGBA", (1, size))
    span = max(1.0, float(x_end - x_start))
    for x in range(size):
        t = min(1.0, max(0.0, (x - x_start) / span))
        grad.putpixel((0, x), lerp(left, right, t) + (255,))
    return grad.resize((size, size), Image.NEAREST)


def draw_glyph(s, margin, content, boost):
    """返回主体图形的 mask（两个节点 + 中间连杆）。"""
    cy = margin + content * 0.5
    radius = content * NODE_R * boost
    half_bar = content * BAR_HALF * boost
    lx = margin + content * NODE_LX
    rx = margin + content * NODE_RX

    mask = Image.new("L", (s, s), 0)
    d = ImageDraw.Draw(mask)
    d.rectangle([lx, cy - half_bar, rx, cy + half_bar], fill=255)
    d.ellipse([lx - radius, cy - radius, lx + radius, cy + radius], fill=255)
    d.ellipse([rx - radius, cy - radius, rx + radius, cy + radius], fill=255)
    return mask, lx, rx


def render(size):
    s = size * SUPERSAMPLE
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))

    margin = s * (1.0 - CONTENT_RATIO) / 2.0
    content = s * CONTENT_RATIO

    plate = Image.new("L", (s, s), 0)
    ImageDraw.Draw(plate).rounded_rectangle(
        [margin, margin, s - margin - 1, s - margin - 1],
        radius=content * CORNER_RATIO,
        fill=255,
    )
    img.paste(vertical_gradient(s, BG_TOP, BG_BOTTOM), (0, 0), plate)

    glyph, x_start, x_end = draw_glyph(s, margin, content, optical_scale(size))
    img.paste(horizontal_gradient(s, GLYPH_LEFT, GLYPH_RIGHT, x_start, x_end), (0, 0), glyph)

    return img.resize((size, size), Image.LANCZOS)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.getcwd(), help="项目根目录（默认当前目录）")
    ap.add_argument("--preview", action="store_true", help="额外输出 1024 PNG 供检查")
    args = ap.parse_args()

    root = os.path.abspath(args.root)
    iconset = os.path.join(root, "build", "AppIcon.iconset")
    out_icns = os.path.join(root, "Resources", "AppIcon.icns")

    os.makedirs(iconset, exist_ok=True)
    os.makedirs(os.path.dirname(out_icns), exist_ok=True)

    cache = {}
    for size, filename in ICONSET_SPECS:
        if size not in cache:
            cache[size] = render(size)
        cache[size].save(os.path.join(iconset, filename))
    print("已渲染 %d 个切片 -> %s" % (len(ICONSET_SPECS), iconset))

    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out_icns], check=True)
    print("已生成 %s (%d bytes)" % (out_icns, os.path.getsize(out_icns)))

    if args.preview:
        cache.setdefault(1024, render(1024)).save(os.path.join(root, "build", "AppIcon-preview.png"))
        print("预览图 -> %s" % os.path.join(root, "build", "AppIcon-preview.png"))


if __name__ == "__main__":
    main()
