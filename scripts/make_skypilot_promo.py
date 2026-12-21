#!/usr/bin/env python3
"""Build the SkyPilot 16:9 promo from real iPhone screen recordings.

The film is composed at 1920x1080 (30 fps) and later scaled to 3840x2160 by
scripts/render_skypilot_promo.sh. No actor footage is used: every task shot is
the real iPhone screen recorded with `devicectl device capture screenrecording`.
"""

from __future__ import annotations

import argparse
import math
import subprocess
import sys
from functools import lru_cache
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / "assets" / "promo-work"
SCREEN = WORK / "screen"

W, H, FPS = 1920, 1080, 30
PHONE_W, PHONE_H = 430, 932
PHONE_ROOT = WORK / "phone"

# Scene start (seconds) / duration (seconds). The cuts follow the voice track
# mixed in scripts/mix_skypilot_promo_audio.py.
SCENES = [
    ("intro", 0.0, 5.6, None),
    ("weather", 5.6, 12.4, "weather.mp4"),
    ("keyboard", 18.0, 10.8, "keyboard.mp4"),
    ("change", 28.8, 20.0, "change.mp4"),
    ("standby", 48.8, 15.8, "standby.mp4"),
    ("features", 64.6, 20.2, None),
    ("outro", 84.8, 6.5, None),
]
TOTAL = SCENES[-1][1] + SCENES[-1][2]

# Claude-like warm ivory, ink, and terracotta. Serif headlines + sans UI labels.
WHITE = (34, 33, 31)
SOFT = (95, 91, 84)
MUTED = (139, 134, 125)
CYAN = (207, 101, 72)      # terracotta accent
BLUE = (71, 111, 105)
AMBER = (181, 119, 62)
GREEN = (91, 122, 87)
VIOLET = (126, 103, 124)
DEEP = (248, 246, 242)
PAPER = (247, 245, 240)

PINGFANG = ("/System/Library/AssetsV2/com_apple_MobileAsset_Font8/"
            "86ba2c91f017a3749571a82f2c6d890ac7ffb2fb.asset/AssetData/PingFang.ttc")
SONGTI = "/System/Library/Fonts/Supplemental/Songti.ttc"
GEORGIA = "/System/Library/Fonts/Supplemental/Georgia Bold.ttf"


@lru_cache(maxsize=None)
def cn(size: int, weight: str = "regular") -> ImageFont.FreeTypeFont:
    # Keep Chinese in the system sans; only the brand wordmark keeps its serif voice.
    index = {"regular": 3, "medium": 7, "semibold": 11, "light": 15}[weight]
    return ImageFont.truetype(PINGFANG, size, index=index)


@lru_cache(maxsize=None)
def en(size: int, weight: str = "demi") -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(GEORGIA, size)


def clamp(v: float, a: float = 0.0, b: float = 1.0) -> float:
    return max(a, min(b, v))


def ease(v: float) -> float:
    x = clamp(v)
    return x * x * (3 - 2 * x)


def show(t: float, start: float, dur: float = 0.42) -> int:
    return int(round(255 * ease((t - start) / dur)))


def rgba(color: tuple[int, int, int], a: int = 255) -> tuple[int, int, int, int]:
    return (color[0], color[1], color[2], max(0, min(255, int(a))))


def text(d: ImageDraw.ImageDraw, xy, s: str, font, color=WHITE, a: int = 255,
         anchor: str = "la", spacing: int = 12, align: str = "left") -> None:
    if a <= 0:
        return
    d.multiline_text(xy, s, font=font, fill=rgba(color, a), anchor=anchor,
                     spacing=spacing, align=align)


def tracked(d: ImageDraw.ImageDraw, x: float, y: float, s: str, font,
            color=WHITE, a: int = 255, tracking: float = 0.0,
            anchor: str = "mm") -> float:
    """Letter-spaced single-line text. Returns total width."""
    if a <= 0:
        return 0
    widths = [d.textlength(ch, font=font) for ch in s]
    total = sum(widths) + tracking * (len(s) - 1)
    if anchor[0] == "m":
        x -= total / 2
    elif anchor[0] == "r":
        x -= total
    bbox = d.textbbox((0, 0), s, font=font)
    yy = y
    if anchor[1] == "m":
        yy -= (bbox[3] + bbox[1]) / 2
    elif anchor[1] == "b":
        yy -= bbox[3]
    elif anchor[1] == "a":
        yy -= bbox[1]
    for ch, cw in zip(s, widths):
        d.text((x, yy), ch, font=font, fill=rgba(color, a))
        x += cw + tracking
    return total


def chip(d: ImageDraw.ImageDraw, x: float, y: float, label: str, font,
         fg=WHITE, bg=(238, 229, 212), border=(218, 211, 200), a: int = 255,
         padx: int = 20, pady: int = 10, radius: int | None = None) -> float:
    if a <= 0:
        return 0
    bb = d.textbbox((0, 0), label, font=font)
    w = bb[2] - bb[0] + 2 * padx
    h = bb[3] - bb[1] + 2 * pady
    rr = h // 2 if radius is None else radius
    d.rounded_rectangle((x, y, x + w, y + h), radius=rr,
                        fill=rgba(bg, a), outline=rgba(border, a), width=2)
    d.text((x + padx - bb[0], y + pady - bb[1]), label, font=font,
           fill=rgba(fg, a))
    return w


def chip_row(d: ImageDraw.ImageDraw, x: float, y: float, labels: list[str],
             font, gap: int = 14, **kw) -> tuple[float, float]:
    xx = x
    for label in labels:
        w = chip(d, xx, y, label, font, **kw)
        xx += w + gap
    return xx - gap, y + (d.textbbox((0, 0), "国", font=font)[3] + 2 * kw.get("pady", 10))


def wave(d: ImageDraw.ImageDraw, x: float, y: float, w: float, h: float,
         t: float, color=CYAN, a: int = 255, count: int = 16) -> None:
    if a <= 0:
        return
    gap = w / count
    for i in range(count):
        ph = (i * 0.73) + t * (2.6 + (i % 3) * 0.32)
        amp = (0.27 + 0.4 * abs(math.sin(ph)) + 0.16 * abs(math.sin(ph * 0.51 + 1.3)))
        bar = max(4.0, h * amp)
        x0 = x + i * gap
        d.rounded_rectangle((x0, y + (h - bar) / 2, x0 + gap * 0.48, y + (h + bar) / 2),
                            radius=max(2, int(gap * 0.24)), fill=rgba(color, a))


def make_bg(paper, seed: int) -> Image.Image:
    """A soft warm ivory canvas with only a faint paper grain (very quiet)."""
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    arr = np.empty((H, W, 3), dtype=np.float32)
    arr[:] = np.array(paper, dtype=np.float32)
    r2 = ((xx - W / 2) / (W * 0.72)) ** 2 + ((yy - H / 2) / (H * 0.75)) ** 2
    arr *= (1.0 - 0.035 * np.clip(r2, 0, 1))[..., None]
    rng = np.random.default_rng(seed)
    arr += rng.normal(0, 1.3, (H, W, 1)).astype(np.float32)
    arr += rng.normal(0, 0.4, (H, W, 3)).astype(np.float32)
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), "RGB")


def add_phone_shadow(bg: Image.Image, x: float, y: float, w=PHONE_W, h=PHONE_H) -> Image.Image:
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    sh = ImageDraw.Draw(layer)
    sh.rounded_rectangle((x - 12, y - 7, x + w + 16, y + h + 25), radius=66, fill=(60, 52, 42, 70))
    layer = layer.filter(ImageFilter.GaussianBlur(22))
    out = bg.convert("RGBA")
    out.alpha_composite(layer)
    return out.convert("RGB")


PAPER_SPEC = {
    "intro": ((248, 246, 241), 11),
    "weather": ((247, 245, 240), 21),
    "keyboard": ((247, 245, 240), 31),
    "change": ((248, 245, 239), 41),
    "standby": ((245, 246, 240), 51),
    "features": ((247, 245, 240), 61),
    "outro": ((248, 246, 241), 71),
}

BG: dict[str, Image.Image] = {}
for _name, (_paper, _seed) in PAPER_SPEC.items():
    BG[_name] = make_bg(_paper, _seed)

PHONE_X, PHONE_Y = 138, 73
for _name in ("weather", "keyboard", "change", "standby"):
    _x = 1320 if _name == "keyboard" else PHONE_X
    BG[_name] = add_phone_shadow(BG[_name], _x, PHONE_Y)

_logo_full = Image.open(WORK / "brand-mark.png").convert("RGBA")
_appicon_full = Image.open(WORK / "app-icon.png").convert("RGBA")


@lru_cache(maxsize=None)
def app_icon(size: int = 280) -> Image.Image:
    im = _appicon_full.resize((size, size), Image.Resampling.LANCZOS)
    m = Image.new("L", (size, size), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, size, size), radius=int(size * 0.235), fill=255)
    im.putalpha(m)
    return im


@lru_cache(maxsize=None)
def brand_mark(size: int = 56) -> Image.Image:
    return _logo_full.resize((size, size), Image.Resampling.LANCZOS)


_phone_mask = Image.new("L", (PHONE_W, PHONE_H), 0)
ImageDraw.Draw(_phone_mask).rounded_rectangle((0, 0, PHONE_W, PHONE_H), radius=58, fill=255)


def paste_phone(img: Image.Image, frame: Image.Image | None, x: int, y: int) -> None:
    if frame is None:
        return
    if frame.size != (PHONE_W, PHONE_H):
        frame = frame.resize((PHONE_W, PHONE_H), Image.Resampling.LANCZOS)
    img.paste(frame, (x, y), _phone_mask)
    d = ImageDraw.Draw(img, "RGBA")
    d.rounded_rectangle((x - 3, y - 3, x + PHONE_W + 3, y + PHONE_H + 3), radius=61,
                        outline=(71, 64, 55, 150), width=2)
    d.rounded_rectangle((x - 7, y - 7, x + PHONE_W + 7, y + PHONE_H + 7), radius=64,
                        outline=(222, 214, 202, 130), width=1)


def brand_header(d: ImageDraw.ImageDraw, idx: int | None = None,
                 caption: str | None = None, a: int = 255) -> None:
    mark = brand_mark(47)
    d._image.paste(mark, (56, 42), mark)
    text(d, (114, 46), "SkyPilot", en(34, "demi"), WHITE, a)
    if idx is not None:
        text(d, (W - 76, 51), f"{idx:02d} / 07", en(25, "medium"), MUTED, a, anchor="ra")
    if caption:
        text(d, (W - 76, 84), caption, cn(21, "regular"), MUTED, int(a * 0.78), anchor="ra")


class ClipReader:
    """Sequentially reads RGB frames from a phone-screen edit via ffmpeg."""

    def __init__(self, path: Path):
        self.w, self.h = PHONE_W, PHONE_H
        self.proc = subprocess.Popen(
            ["ffmpeg", "-v", "error", "-i", str(path), "-f", "rawvideo",
             "-pix_fmt", "rgb24", "-"],
            stdout=subprocess.PIPE,
        )
        self.last: Image.Image | None = None
        self.eof = False

    def read(self) -> Image.Image:
        if self.eof and self.last is not None:
            return self.last
        n = self.w * self.h * 3
        data = self.proc.stdout.read(n)
        if len(data) < n:
            self.eof = True
            if self.last is not None:
                return self.last
            return Image.new("RGB", (self.w, self.h), (16, 25, 39))
        self.last = Image.frombytes("RGB", (self.w, self.h), data)
        return self.last

    def close(self) -> None:
        if self.proc.poll() is None:
            self.proc.terminate()


def title_pair(d, x, kicker_no, kicker, y, a1=255, a2=255) -> None:
    text(d, (x, y), kicker_no, en(44, "demi"), CYAN, a1)
    text(d, (x + 82, y + 12), kicker, cn(27, "medium"), SOFT, a2)


def scene_intro(t: float) -> Image.Image:
    img = BG["intro"].copy()
    d = ImageDraw.Draw(img, "RGBA")
    # Icon + wordmark settle in.
    p = ease((t - 0.42) / 0.9)
    iy = 195 + int((1 - p) * 28)
    icon = app_icon(280)
    img.paste(icon, (W // 2 - 140, iy), icon)
    a = show(t, 1.02, 0.7)
    tracked(d, W / 2, 640 - (1 - ease((t - 1.05) / 0.8)) * 22, "SkyPilot",
            en(165, "heavy"), WHITE, a, tracking=2.0)
    a2 = show(t, 1.62, 0.7)
    text(d, (W / 2, 785), "说一句，手机自己动。", cn(48, "regular"), WHITE, a2,
         anchor="ma", spacing=8)
    a3 = show(t, 2.22, 0.6)
    if a3:
        d.line((W / 2 - 95, 887, W / 2 + 95, 887), fill=rgba(CYAN, int(a3 * 0.7)), width=2)
        text(d, (W / 2, 914), "iPhone  ·  iPad  ·  完全在手机上运行", cn(24, "regular"),
             MUTED, a3, anchor="ma")
    return img


def scene_weather(t: float, clip: Image.Image) -> Image.Image:
    img = BG["weather"].copy()
    d = ImageDraw.Draw(img, "RGBA")
    paste_phone(img, clip, PHONE_X, PHONE_Y)
    x = 646
    # Screen-first: the actual spoken request is the headline.
    text(d, (x, 122), "我说了这样一句：", cn(27, "regular"), MUTED, show(t, 0.1, 0.4))
    a = show(t, 0.25, 0.5)
    if a:
        y = 184
        dx = int((1 - ease((t - 0.25) / 0.5)) * 20)
        d.rounded_rectangle((x + dx, y, x + 1100 + dx, y + 122), radius=26,
                            fill=(250, 248, 243, int(a * 0.94)),
                            outline=(214, 207, 196, int(a * 0.65)), width=2)
        wave(d, x + dx + 28, y + 39, 61, 44, t, CYAN, a, 12)
        text(d, (x + dx + 108, y + 29), "打开天气，看看今天需不需要带伞。", cn(47, "medium"),
             WHITE, a, spacing=15)
    a = show(t, 0.8, 0.45)
    if a:
        text(d, (x, 333), "13 秒后，答案回来了。", cn(30, "regular"), SOFT, a)
    xx = x
    for i, (head, colr) in enumerate((("实时看屏", CYAN), ("自动执行", BLUE), ("直接回答", GREEN))):
        a = show(t, 1.3 + i * 0.18, 0.36)
        if not a:
            continue
        w = chip(d, xx, 402, head, cn(37, "medium"), fg=WHITE, bg=(250, 248, 243),
                 border=colr, a=a, padx=27, pady=17)
        xx += w + 20
    text(d, (72, 1016), "SkyPilot  ·  真实 iPhone 录屏  ·  天气 App", cn(22, "regular"), MUTED, 150)
    return img


def scene_keyboard(t: float, clip: Image.Image) -> Image.Image:
    img = BG["keyboard"].copy()
    d = ImageDraw.Draw(img, "RGBA")
    paste_phone(img, clip, 1320, PHONE_Y)
    x = 112
    a = show(t, 0.25, 0.5)
    text(d, (x, 132), "长按地球，", cn(84, "semibold"), WHITE, a, spacing=12)
    text(d, (x, 228), "选 SkyPilot 键盘。", cn(84, "semibold"), CYAN, show(t, 0.45, 0.5),
         spacing=12)
    a = show(t, 0.82, 0.4)
    text(d, (x, 354), "整段中文，一次插入。", cn(44, "regular"), SOFT, a)
    # Three-step recipe.
    labels = ["长按地球", "SkyPilot 键盘", "插入文字"]
    xx = x
    for i, lab in enumerate(labels):
        a = show(t, 1.5 + i * 0.25, 0.35)
        if a:
            fg = (250, 243, 229) if i == 2 else WHITE
            bg = AMBER if i == 2 else (249, 246, 241)
            border = AMBER if i == 2 else (218, 211, 200)
            w = chip(d, xx, 468, lab, cn(31, "medium"), fg=fg, bg=bg, border=border, a=a,
                     padx=24, pady=17)
            xx += w
            if i < 2:
                text(d, (xx + 13, 474), "→", cn(40, "regular"), CYAN, a)
                xx += 54
    a = show(t, 2.1, 0.35)
    text(d, (x, 600), "删除  ·  换行  ·  切换键盘", cn(29, "regular"), MUTED, a)
    text(d, (72, 1016), "SkyPilot  ·  真实 iPhone 录屏  ·  QQ 音乐 · SkyPilot 键盘", cn(22, "regular"),
         MUTED, 150)
    return img


def scene_change(t: float, clip: Image.Image) -> Image.Image:
    img = BG["change"].copy()
    d = ImageDraw.Draw(img, "RGBA")
    paste_phone(img, clip, PHONE_X, PHONE_Y)
    x = 622
    a = show(t, 0.25, 0.5)
    text(d, (x, 138), "我改主意了。", cn(86, "semibold"), WHITE, a, spacing=8)

    # The first request.
    a1 = show(t, 0.85, 0.4)
    if a1:
        y = 288
        d.rounded_rectangle((x, y, x + 1100, y + 82), radius=21,
                            fill=(250, 248, 243, int(a1 * 0.9)),
                            outline=(214, 207, 196, int(a1 * 0.5)), width=2)
        text(d, (x + 26, y + 20), "先找：性价比高的数码产品", cn(33, "medium"), WHITE, a1)
        if t >= 5.86:
            text(d, (x + 1020, y + 20), "旧计划", cn(23, "medium"), MUTED,
                 show(t, 5.86, 0.3), anchor="ra")
            d.line((x + 22, y + 43, x + 1015, y + 43), fill=rgba(AMBER, 160), width=2)

    # The new idea.
    a2 = show(t, 5.92, 0.4)
    if a2:
        y = 390
        dy = int((1 - ease((t - 5.92) / 0.42)) * 24)
        d.rounded_rectangle((x, y + dy, x + 1100, y + 118 + dy), radius=25,
                            fill=(250, 234, 222, int(a2 * 0.96)),
                            outline=(207, 101, 72, int(a2 * 0.88)), width=2)
        wave(d, x + 24, y + dy + 29, 58, 52, t, AMBER, a2, 11)
        text(d, (x + 102, y + dy + 12), "等等——\n改看生活用品。", cn(42, "semibold"),
             WHITE, a2, spacing=8)

    a = show(t, 12.0, 0.4)
    if a:
        text(d, (x, 658), "实时语音改需求，任务不用重开。", cn(32, "regular"), MUTED, a)
    text(d, (72, 1016), "SkyPilot  ·  真实 iPhone 录屏  ·  淘宝 · 中途改需求", cn(22, "regular"), MUTED, 150)
    return img


def scene_standby(t: float, clip: Image.Image) -> Image.Image:
    img = BG["standby"].copy()
    d = ImageDraw.Draw(img, "RGBA")
    paste_phone(img, clip, PHONE_X, PHONE_Y)
    x = 646
    a = show(t, 0.25, 0.5)
    text(d, (x, 126), "待命", cn(112, "semibold"), WHITE, a, spacing=2)
    pulse = 0.72 + 0.28 * abs(math.sin(t * 2.0))
    chip(d, x + 268, 180, "● 待命中", cn(28, "medium"), fg=GREEN,
         bg=(239, 242, 234), border=(198, 212, 199), a=int(show(t, 0.75, 0.4) * pulse),
         padx=22, pady=11)
    text(d, (x, 313), "回到主屏幕，等你的下一句。", cn(43, "regular"), SOFT, show(t, 0.7, 0.5))

    a = show(t, 1.1, 0.4)
    if a:
        y = 407
        d.rounded_rectangle((x, y, x + 1080, y + 86), radius=24,
                            fill=(247, 249, 243, int(a * 0.92)),
                            outline=(207, 217, 207, int(a * 0.62)), width=2)
        text(d, (x + 26, y + 22), "没有要求时，不调用模型。", cn(38, "semibold"), WHITE, a)

    for i, line in enumerate(("说一句，就开始做。", "做完，继续等下一句。")):
        a = show(t, 2.0 + i * 0.34, 0.4)
        if not a:
            continue
        y = 530 + i * 64
        d.ellipse((x, y + 13, x + 14, y + 27), fill=rgba(GREEN, a))
        text(d, (x + 30, y), line, cn(42, "semibold"), WHITE, a)
    a = show(t, 2.8, 0.4)
    text(d, (x, 662), "说「结束本次任务」才退出", cn(34, "regular"), SOFT, a)

    a = show(t, 6.35, 0.45)
    if a:
        y = 873
        d.rounded_rectangle((x, y, x + 1080, y + 96), radius=23,
                            fill=(245, 248, 241, int(a * 0.93)),
                            outline=(207, 217, 207, int(a * 0.6)), width=2)
        wave(d, x + 22, y + 25, 56, 47, t, GREEN, a, 11)
        text(d, (x + 100, y + 22), "打开备忘录，新建一篇笔记。", cn(34, "medium"), WHITE, a)
    text(d, (72, 1016), "SkyPilot  ·  真实 iPhone 录屏  ·  待命模式 · 备忘录", cn(22, "regular"), MUTED, 150)
    return img


FEATURE_CARDS = [
    ("连续语音监听", "任务中随时插话，后台继续听", CYAN),
    ("锁屏 / 灵动岛", "任务进度实时可见 *", VIOLET),
    ("快捷指令 · Deep Link", "Siri 一句话，直接开始任务", BLUE),
    ("任务历史 · 截图回放", "每一步画面和点击都留有记录", GREEN),
    ("失败自动重试", "截图、屏幕流、连接自动恢复", AMBER),
    ("敏感操作先确认", "发消息、付款、删除前先问你", CYAN),
    ("步骤 / 费用上限", "每个任务按你的预算来", BLUE),
    ("自定义指令", "系统提示词可改，也可恢复默认", VIOLET),
    ("本地 Keychain", "API Key 不离开这台手机", GREEN),
    ("iPhone + iPad 原生", "iPhone 与 iPad 都有原生布局", AMBER),
    ("剪贴板备用输入", "键盘不可用时，粘贴也能输入", CYAN),
    ("自动读取屏幕", "实时画面，不依赖你口头描述", BLUE),
]


def feature_card(d, x, y, w, h, num, head, sub, accent, a):
    d.rounded_rectangle((x, y, x + w, y + h), radius=18,
                        fill=(251, 249, 245, int(a * 0.80)),
                        outline=(224, 218, 209, int(a * 0.62)), width=2)
    d.rounded_rectangle((x, y + 26, x + 5, y + h - 26), radius=3, fill=rgba(accent, a))
    text(d, (x + 22, y + 15), f"{num:02d}", en(19, "demi"), accent, int(a * 0.88))
    text(d, (x + 22, y + 40), head, cn(27, "semibold"), WHITE, a)
    text(d, (x + 22, y + 82), sub, cn(20, "regular"), SOFT, int(a * 0.90))


def spec_card(d, x, y, w, h, num, head, accent, a):
    d.rounded_rectangle((x, y, x + w, y + h), radius=16,
                        fill=(251, 249, 245, int(a * 0.82)),
                        outline=(224, 218, 209, int(a * 0.62)), width=2)
    d.rounded_rectangle((x, y + 22, x + 5, y + h - 22), radius=3, fill=rgba(accent, a))
    text(d, (x + 24, y + 12), f"{num:02d}", en(17, "demi"), accent, int(a * 0.88))
    text(d, (x + 24, y + 38), head, cn(38, "semibold"), WHITE, a)


def scene_features(t: float) -> Image.Image:
    img = BG["features"].copy()
    d = ImageDraw.Draw(img, "RGBA")
    if t < 6.30:
        a = show(t, 0.08, 0.35)
        text(d, (86, 104), "模型和语音，", cn(66, "semibold"), WHITE, a)
        text(d, (86, 184), "都能自己选。", cn(66, "semibold"), CYAN, show(t, 0.28, 0.45))

        a = show(t, 0.55, 0.4)
        if a:
            x0, y0 = 86, 372
            d.rounded_rectangle((x0, y0, 1830, y0 + 302), radius=28,
                                fill=(252, 250, 246, int(a * 0.82)),
                                outline=(224, 218, 209, int(a * 0.55)), width=2)
            text(d, (x0 + 34, y0 + 26), "聊天模型", cn(31, "semibold"), WHITE, a)
            labels = ["DeepSeek", "OpenAI", "OpenRouter", "自定义"]
            xx = x0 + 34
            for lab in labels:
                w = chip(d, xx, y0 + 84, lab, cn(31, "medium"), fg=WHITE, bg=(247, 244, 239),
                          border=(218, 211, 200), a=a, padx=25, pady=15)
                xx += w + 16
            text(d, (x0 + 34, y0 + 174), "语音转写", cn(31, "semibold"), WHITE, show(t, 1.0, 0.4))
            labels = ["Qwen Realtime", "OpenAI", "OpenRouter", "自定义"]
            xx = x0 + 34
            for lab in labels:
                w = chip(d, xx, y0 + 228, lab, cn(29, "medium"), fg=WHITE, bg=(245, 248, 242),
                          border=(207, 220, 211), a=show(t, 1.0, 0.42), padx=23, pady=15)
                xx += w + 16
    elif t < 16.90:
        a = show(t, 6.3, 0.38)
        text(d, (86, 96), "还有一些功能。", cn(64, "semibold"), WHITE, show(t, 6.32, 0.45))
        gw, gh, cols = 572, 102, 3
        for i, (head, _sub, colr) in enumerate(FEATURE_CARDS):
            a = show(t, 6.45 + i * 0.12, 0.36)
            if not a:
                continue
            r, c = divmod(i, cols)
            x = 86 + c * (gw + 18)
            y = 240 + r * (gh + 16)
            spec_card(d, x, y, gw, gh, i + 1, head, colr, a)
    else:
        a = show(t, 16.94, 0.4)
        text(d, (W / 2, 175), "全在", cn(82, "semibold"), WHITE, a, anchor="ma")
        text(d, (W / 2, 270), "这台手机上。", cn(82, "semibold"), CYAN, a, anchor="ma")
        for j, name0 in enumerate(["无需 Mac", "iOS 27 本机配对", "内置回环 VPN", "iPhone + iPad"]):
            a = show(t, 17.15 + j * 0.16, 0.4)
            if a:
                f = cn(30, "medium")
                widths = [d.textlength(v, font=f) + 44 for v in ["无需 Mac", "iOS 27 本机配对", "内置回环 VPN", "iPhone + iPad"]]
                xx = (W - (sum(widths) + 16 * 3)) / 2
                fg = [GREEN, CYAN, BLUE, AMBER][j]
                chip(d, xx, 500, name0, f, fg=fg, bg=(250, 248, 243), border=fg, a=a, padx=22, pady=15)
        try:
            ipad = Image.open(ROOT / "assets/promo-captures/ipad-home-sim.png").convert("RGB")
            target_w = 560
            target_h = int(ipad.height * target_w / ipad.width)
            ipad = ipad.resize((target_w, target_h), Image.Resampling.LANCZOS)
            mask = Image.new("L", ipad.size, 0)
            ImageDraw.Draw(mask).rounded_rectangle((0, 0, target_w, target_h), radius=22, fill=255)
            iy = 626
            img.paste(ipad, (W // 2 - target_w // 2, iy), mask)
            d = ImageDraw.Draw(img, "RGBA")
            d.rounded_rectangle((W // 2 - target_w // 2, iy, W // 2 + target_w // 2, iy + target_h),
                                radius=22, outline=(80, 64, 44, 90), width=2)
        except Exception:
            pass
    return img


def scene_outro(t: float) -> Image.Image:
    img = BG["outro"].copy()
    d = ImageDraw.Draw(img, "RGBA")
    p = ease((t - 0.15) / 0.7)
    icon = app_icon(220)
    img.paste(icon, (W // 2 - 110, 208 + int((1 - p) * 20)), icon)
    a = show(t, 0.18, 0.55)
    tracked(d, W / 2, 570 - (1 - p) * 18, "SkyPilot", en(152, "heavy"), WHITE, a, tracking=2)
    a = show(t, 0.62, 0.5)
    text(d, (W / 2, 710), "说一句，手机自己动。", cn(52, "regular"), WHITE, a,
         anchor="ma", spacing=8)
    return img


SCENE_FUNCS = {
    "intro": lambda t, clip: scene_intro(t),
    "weather": scene_weather,
    "keyboard": scene_keyboard,
    "change": scene_change,
    "standby": scene_standby,
    "features": lambda t, clip: scene_features(t),
    "outro": lambda t, clip: scene_outro(t),
}


def scene_info(t: float):
    for name, start, dur, clip in SCENES:
        if start <= t < start + dur:
            return name, start, dur, clip
    return SCENES[-1][0], SCENES[-1][1], SCENES[-1][2], SCENES[-1][3]


def render_scene(name: str, local_t: float, clip_frame: Image.Image | None,
                 dur: float | None = None) -> Image.Image:
    if dur is None:
        dur = next(d for n, s, d, c in SCENES if n == name)
    img = SCENE_FUNCS[name](local_t, clip_frame)
    # Short dissolve to/from black at every scene boundary. The opening is
    # slower and the final card fades out completely.
    fade_in = 1.0 if name == "intro" else 0.26
    fade_out = 1.0 if name == "outro" else 0.24
    alpha = 0.0
    if name == "intro" and local_t < 0.7:
        alpha = (1 - ease(local_t / 0.7)) * 255
    if name == "outro" and local_t > dur - 1.1:
        alpha = ease((local_t - (dur - 1.1)) / 1.0) * 255
    if name != "intro" and local_t < fade_in:
        alpha = max(alpha, (1 - ease(local_t / fade_in)) * 255)
    if name != "outro" and local_t > dur - fade_out:
        alpha = max(alpha, ease((local_t - (dur - fade_out)) / fade_out) * 255)
    if alpha > 0:
        d = ImageDraw.Draw(img, "RGBA")
        d.rectangle((0, 0, W, H), fill=(0, 0, 0, int(alpha)))
    return img


def preview_frame(scene_name: str, local_t: float) -> Image.Image:
    item = next(x for x in SCENES if x[0] == scene_name)
    _n, _s, _d, clip_name = item
    reader = ClipReader(SCREEN / clip_name) if clip_name else None
    clip_frame = None
    if reader:
        for _ in range(round(local_t * FPS)):
            clip_frame = reader.read()
        clip_frame = reader.read()
        reader.close()
    return render_scene(scene_name, local_t, clip_frame, _d)


def render_all(out_path: Path) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        "ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-vcodec", "rawvideo",
        "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
        "-an", "-c:v", "libx264", "-preset", "fast", "-crf", "14",
        "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(out_path),
    ]
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    total_frames = 0
    for name, start, dur, clip_name in SCENES:
        reader = ClipReader(SCREEN / clip_name) if clip_name else None
        nframes = int(round(dur * FPS))
        print(f"rendering {name}: {nframes} frames", flush=True)
        for f in range(nframes):
            lt = f / FPS
            frame = reader.read() if reader else None
            img = render_scene(name, lt, frame, dur)
            proc.stdin.write(img.tobytes())
            total_frames += 1
            if f % 150 == 0:
                print(f"  {name} {f}/{nframes}", flush=True)
        if reader:
            reader.close()
    proc.stdin.close()
    rc = proc.wait()
    if rc != 0:
        raise SystemExit(f"ffmpeg master failed: {rc}")
    print(f"wrote {out_path} ({total_frames} frames, {total_frames / FPS:.2f}s)")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--preview", nargs="*", default=None,
                    help="e.g. weather:4 change:7.5 features:17.5")
    ap.add_argument("--render", action="store_true")
    args = ap.parse_args()
    if args.preview:
        outdir = WORK / "preview"
        outdir.mkdir(parents=True, exist_ok=True)
        for spec in args.preview:
            name, ts = spec.split(":", 1)
            img = preview_frame(name, float(ts))
            p = outdir / f"{name}-{ts.replace('.', '_')}.png"
            img.save(p)
            print(p)
    if args.render:
        render_all(WORK / "master-1080.mp4")


if __name__ == "__main__":
    main()
