"""Compose KoK's silent product walkthroughs, offline, from SwiftUI test views.

Run from the repository root on macOS. No desktop capture or network calls.
See README.md for dependencies and how to refresh the underlying views.
"""
import argparse
from functools import lru_cache
from pathlib import Path
import subprocess
import tempfile

from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps

ASSETS = Path(__file__).resolve().parent / 'assets'
SIZE = (1280, 800)
DARK = '#171b23'
SUB = '#565d68'
BLUE = '#1467db'
FPS = 24
FONT = next(Path('/System/Library/AssetsV2').glob('com_apple_MobileAsset_Font*/*.asset/AssetData/PingFang.ttc'),
            Path('/System/Library/Fonts/PingFang.ttc'))


@lru_cache(None)
def font(size, bold):
    return ImageFont.truetype(str(FONT), size, index=11 if bold else 7)


def label(im, point, value, size, color=DARK, bold=False, centered=False):
    ImageDraw.Draw(im).text(point, value, fill=color, font=font(size, bold), anchor='mm' if centered else 'lm')


def rounded(im, rect, radius, fill, outline=None, width=1):
    ImageDraw.Draw(im).rounded_rectangle(rect, radius, fill=fill, outline=outline, width=width)


def shadow(im, rect, radius=32):
    layer = Image.new('RGBA', im.size)
    x, y, w, h = rect
    rounded(layer, (x, y + 15, w, h + 18), radius, '#19314638')
    im.alpha_composite(layer.filter(ImageFilter.GaussianBlur(25)))


def window(im, rect, title):
    shadow(im, rect)
    x, y, w, _ = rect
    rounded(im, rect, 25, '#fdfdfd', '#edf0f4')
    label(im, ((w + x) // 2, y + 38), title, 23, SUB, centered=True)
    for i, color in enumerate(['#ff625b', '#febf45', '#33c949']):
        left = x + 29 + 30 * i
        rounded(im, (left, y + 28, left + 17, y + 45), 9, color)
    ImageDraw.Draw(im).line((x + 1, y + 75, w - 1, y + 75), fill='#ececec', width=2)


def cursor(im, xy):
    x, y = xy
    points = [(x + dx, y + dy) for dx, dy in ((0, 0), (0, 45), (11, 34), (21, 55), (30, 50),
                                                  (20, 31), (39, 31), (0, 0))]
    ImageDraw.Draw(im).polygon(points, fill=DARK)
    ImageDraw.Draw(im).line(points, fill='white', width=3, joint='curve')


def render(folder, directory, encoder):
    landscape = Image.open(ASSETS / 'dawn-60.webp').convert('RGBA')
    background = ImageOps.fit(landscape, SIZE)
    icon = Image.open(ASSETS / 'icon.png').convert('RGBA')
    background.alpha_composite(icon.resize((51, 51), Image.Resampling.LANCZOS), (46, 35))
    label(background, (108, 61), 'KoK', 31, bold=True)
    label(background, (1022, 62), '7.0  /  Mac 功能预览', 22, SUB)
    parts = {}

    def panel(im, key, center, extent):
        if key not in parts:
            parts[key] = Image.open(folder / (key + '.png')).convert('RGBA')
        tile = ImageOps.contain(parts[key], extent, Image.Resampling.LANCZOS)
        x = int(center[0] - tile.width / 2)
        y = int(center[1] - tile.height / 2)
        shadow(im, (x + 4, y + 5, x + tile.width - 4, y + tile.height - 6))
        im.alpha_composite(tile, (x, y))
        return tile.size

    def frame(name, detail, step):
        im = background.copy()
        rounded(im, (265, 25, 995, 101), 38, '#15181f')
        label(im, (630, 62), detail, 30, 'white', centered=True)
        if name == 'dictate':
            window(im, (189, 170, 1091, 571), '备忘录')
            label(im, (249, 322), '项目进度', 39, bold=True)
            text = '周五之前先跑测试，不要发布。' if step == 3 else ''
            label(im, (249, 397), text, 35)
            x = 249 + int(font(35, False).getlength(text))
            rounded(im, (x, 376, x + 3, 419), 1, BLUE)
            if step:
                panel(im, 'flow-hud-' + ('', 'listening', 'polishing', 'done')[step], (640, 535), (675, 183))
        elif name == 'point':
            window(im, (113, 152, 902, 578), '客户消息')
            rounded(im, (170, 252, 838, 467), 5, '#fbf8f2', BLUE if step else '#e2e1dc', 4)
            label(im, (220, 333), '设计评审  Design review', 33, bold=True)
            label(im, (220, 400), '周五上午  10:30', 33)
            if step >= 1:
                cursor(im, (419, 414))
            if step == 2:
                panel(im, 'flow-fn-command', (931, 400), (614, 429))
            elif step == 3:
                panel(im, 'flow-hover-preview', (913, 416), (530, 592))
        else:
            if step == 3:
                panel(im, 'action-result-light', (640, 410), (630, 575))
            else:
                w, h = panel(im, 'action-editor-light', (640, 410), (625, 560))
                if step:
                    x, y = 640 - w // 2, 410 - h // 2
                    rect = [(0.243, 0.31, 0.954, 0.56), (0.04, 0.59, 0.963, 0.697)][step - 1]
                    box = tuple(int(x + v * w if i % 2 == 0 else y + v * h) for i, v in enumerate(rect))
                    rounded(im, box, 12, None, BLUE, 3)
                    cursor(im, (box[2] - 40, box[3] - 20))
        return im.convert('RGB')

    captions = {
        'dictate': ('在输入框里点按 Fn', '看到「正在听写」再开口', '再按一次 Fn，按你的设置整理', '整理好的话回到光标处'),
        'point': ('在原来的应用里找到图片', '鼠标指向图片，按住 Fn', '看到「正在听指令」再说话', '松开 Fn，核对图片与问题后再发送'),
        'action': ('给常用的工作起个名字', '用自己的话写下要求', '按需要绑定快捷键，保存动作', '选中消息就能用，回复内容由你确认'),
    }
    for name, steps in captions.items():
        print('Rendering', name, flush=True)
        frames = [frame(name, caption, i) for i, caption in enumerate(steps)]
        clip = directory / (name + '-70.mp4')
        frames[2 if name == 'point' else 1].save(directory / (name + '-70.webp'), quality=87, method=6)
        args = [encoder, '-nostdin', '-loglevel', 'error', '-y', '-f', 'rawvideo', '-s', f'{SIZE[0]}x{SIZE[1]}',
                '-pix_fmt', 'rgb24', '-r', str(FPS), '-i', '-', '-an', '-c:v', 'libx264', '-crf', '17',
                '-pix_fmt', 'yuv420p', '-movflags', '+faststart', str(clip)]
        with subprocess.Popen(args, stdin=subprocess.PIPE) as job:
            for i, im in enumerate(frames):
                data = im.tobytes()
                for index in range(2 * FPS):
                    if i and index < 5:
                        job.stdin.write(Image.blend(frames[i - 1], im, (index + 1) / 6).tobytes())
                    else:
                        job.stdin.write(data)
            job.stdin.close()
            if job.wait():
                raise RuntimeError('Encoding failed')
    social = ImageOps.fit(landscape, (1200, 630), centering=(0.5, 0.92))
    social.alpha_composite(icon.resize((62, 62), Image.Resampling.LANCZOS), (65, 68))
    label(social, (136, 99), 'KoK   /   7.0 功能预览', 30, bold=True)
    label(social, (69, 233), '选中任何内容，', 67, bold=True)
    label(social, (69, 321), '说出你的想法。', 67, bold=True)
    label(social, (71, 411), 'AI where you work.', 33, SUB)
    panel(social, 'flow-fn-command', (876, 313), (552, 423))
    social.convert('RGB').save(directory / 'share-70.jpg', quality=93, subsampling=0, optimize=True)


if __name__ == '__main__':
    options = argparse.ArgumentParser()
    options.add_argument('input', nargs='?', type=Path, default=Path('build/qa'))
    options.add_argument('--ffmpeg', default='ffmpeg')
    args = options.parse_args()
    with tempfile.TemporaryDirectory() as work:
        render(args.input, Path(work), args.ffmpeg)
        for file in Path(work).iterdir():
            (ASSETS / file.name).write_bytes(file.read_bytes())
