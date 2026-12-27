from __future__ import annotations

from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "docs" / "assets" / "kok-competitive-position-map.png"
OUT.parent.mkdir(parents=True, exist_ok=True)

W, H = 1800, 1180
S = 2  # supersampling factor for clean edges
BG = "#F7F5F0"
INK = "#20201E"
MUTED = "#716F68"
LINE = "#D5D0C6"
GRID = "#E6E1D8"
RED = "#D93A30"
SLATE = "#38566E"
GOLD = "#B4883F"
SAGE = "#7B8B79"
WHITE = "#FFFFFF"

FONT_CN = "/System/Library/Fonts/Hiragino Sans GB.ttc"
FONT_LATIN = "/System/Library/Fonts/Avenir Next.ttc"

im = Image.new("RGB", (W * S, H * S), BG)
d = ImageDraw.Draw(im)


def font(size: int, bold: bool = False, latin: bool = False, cn: bool = True) -> ImageFont.FreeTypeFont:
    if latin:
        candidates = [
            FONT_LATIN,
            "/System/Library/Fonts/Helvetica.ttc",
        ]
        for path in candidates:
            if Path(path).exists():
                try:
                    return ImageFont.truetype(path, size * S, index=1 if bold else 0)
                except Exception:
                    pass
    for idx in ([1, 0] if bold else [0, 1]):
        try:
            return ImageFont.truetype(FONT_CN, size * S, index=idx)
        except Exception:
            continue
    return ImageFont.load_default()


def text(x: float, y: float, s: str, size: int, fill: str = INK, bold: bool = False,
         anchor: str = "la", latin: bool = False) -> None:
    d.text((x * S, y * S), s, font=font(size, bold=bold, latin=latin), fill=fill, anchor=anchor)


def rounded(x0: float, y0: float, x1: float, y1: float, r: float, fill: str,
            outline: str | None = None, width: int = 1) -> None:
    d.rounded_rectangle((x0 * S, y0 * S, x1 * S, y1 * S), radius=r * S,
                        fill=fill, outline=outline, width=width * S)


# soft background blocks for quadrants
LEFT, RIGHT = 132, 1668
TOP, BOTTOM = 180, 978
MIDX, MIDY = (LEFT + RIGHT) / 2, (TOP + BOTTOM) / 2
d.rectangle((LEFT * S, TOP * S, MIDX * S, MIDY * S), fill="#F1EEE7")
d.rectangle((MIDX * S, MIDY * S, RIGHT * S, BOTTOM * S), fill="#F2EEE9")
# fine border
d.rectangle((LEFT * S, TOP * S, RIGHT * S, BOTTOM * S), outline=LINE, width=1 * S)
# axes through middle
for x in range(LEFT, RIGHT):
    if x % 16 < 7:
        d.line((x * S, MIDY * S, (x + 8) * S, MIDY * S), fill=LINE, width=1 * S)
for y in range(TOP, BOTTOM):
    if y % 16 < 7:
        d.line((MIDX * S, y * S, MIDX * S, (y + 8) * S), fill=LINE, width=1 * S)

# Title
text(92, 42, "KO K  /  C O M P E T I T I V E  P O S I T I O N I N G", 18, RED, bold=True, latin=True)
text(92, 75, "KoK 的位置：语言任务专用 × 当前 App 原地生效", 45, INK, bold=True)
text(92, 133, "定性示意，不是评分。位置越靠右上：越跨任务、越直接在用户当前工作位置生效。", 21, MUTED)

# quadrant labels
text(MIDX + 22, TOP + 18, "跨 App × 多任务", 20, MUTED) 
text(LEFT + 22, TOP + 18, "跨 App × 单点", 20, MUTED)
text(MIDX + 22, BOTTOM - 38, "网页 / 通用 × 多任务", 20, MUTED)
text(LEFT + 22, BOTTOM - 38, "网页 / 通用 × 单点", 20, MUTED)

# axis captions
text((LEFT + RIGHT) / 2, BOTTOM + 32, "任务宽度：单点工具  →  多任务工作流", 22, INK, anchor="ma")
# vertical caption by rotating label block
label = "执行位置：网页 / 聊天框  →  当前 App 原地"
f = font(22, bold=True)
tmp = Image.new("RGBA", (int(f.getlength(label)) + 10, 44 * S), (0, 0, 0, 0))
td = ImageDraw.Draw(tmp)
td.text((5, 6), label, font=f, fill=INK)
rot = tmp.rotate(90, expand=True)
im.paste(rot, (26 * S, int((TOP + BOTTOM) / 2 * S - rot.height / 2)), rot)

# data points (normalized around plot area)
# y=1 is top, x=1 is right
nodes = [
    # name, x, y, color, radius, label dx, dy, anchor
    ("KoK", 0.80, 0.82, RED, 49, -72, -44, "rm"),
    ("Typeless", 0.585, 0.73, SLATE, 35, 0, 55, "ma"),
    ("Raycast", 0.755, 0.645, SLATE, 35, 47, 10, "lm"),
    ("Wispr Flow", 0.47, 0.61, SLATE, 33, -44, 0, "rm"),
    ("Superwhisper", 0.24, 0.83, SLATE, 30, 0, -52, "ma"),
    ("Bob", 0.275, 0.565, SLATE, 34, -47, 4, "rm"),
    ("讯飞输入法", 0.12, 0.69, SAGE, 28, 0, 49, "ma"),
    ("Apple 内置", 0.17, 0.355, SAGE, 31, 44, 0, "lm"),
    ("DeepL", 0.36, 0.265, SLATE, 32, 44, 10, "lm"),
    ("沉浸式翻译", 0.44, 0.11, SLATE, 35, 0, -53, "ma"),
    ("通用 AI 助手", 0.68, 0.17, GOLD, 33, 0, 50, "ma"),
]


def px(nx: float, ny: float) -> tuple[float, float]:
    return (LEFT + nx * (RIGHT - LEFT), BOTTOM - ny * (BOTTOM - TOP))


for name, nx, ny, color, r, dx, dy, anchor in nodes:
    cx, cy = px(nx, ny)
    # shadow
    d.ellipse(((cx - r + 4) * S, (cy - r + 6) * S, (cx + r + 4) * S, (cy + r + 6) * S),
              fill="#E1DCD2")
    d.ellipse(((cx - r) * S, (cy - r) * S, (cx + r) * S, (cy + r) * S), fill=color)
    if name == "KoK":
        d.ellipse(((cx - r + 7) * S, (cy - r + 7) * S, (cx + r - 7) * S, (cy + r - 7) * S),
                  outline="#F6D2CA", width=2 * S)
        text(cx, cy - 3, "K", 46, WHITE, bold=True, anchor="mm", latin=True)
    else:
        # inner dot
        d.ellipse(((cx - 5) * S, (cy - 5) * S, (cx + 5) * S, (cy + 5) * S), fill=WHITE)

    lx, ly = cx + dx, cy + dy
    main_size = 33 if name == "KoK" else 25
    main_font = font(main_size, bold=True, latin=name in {"KoK", "Raycast", "DeepL", "Typeless"})
    # Labels use a background-colored halo so they remain readable without bulky cards.
    d.text((lx * S, ly * S), name, font=main_font, fill=INK,
           anchor=anchor, stroke_width=5 * S, stroke_fill=BG)
    if name == "KoK":
        d.text(((cx - 72) * S, (cy + 28) * S), "双语上下文闭环", font=font(19),
               fill=MUTED, anchor="rm", stroke_width=4 * S, stroke_fill=BG)

# Legend
legend_y = 1062
text(94, legend_y, "图例", 19, MUTED, bold=True)
items = [
    ("KoK", RED), ("直接 / 相邻竞品", SLATE), ("系统 / 输入法", SAGE), ("通用 AI 助手", GOLD)
]
x = 172
for label, col in items:
    d.ellipse((x * S, (legend_y + 7) * S, (x + 15) * S, (legend_y + 22) * S), fill=col)
    text(x + 25, legend_y, label, 20, INK)
    x += 34 + d.textlength(label, font=font(20)) / S + 32

text(W - 92, legend_y + 28, "来源：公开产品页 / 定价页 / KoK 源码  ·  2026-12-27", 17, MUTED, anchor="ra")

im = im.resize((W, H), Image.Resampling.LANCZOS)
im.save(OUT, "PNG", optimize=True)
print(OUT)
