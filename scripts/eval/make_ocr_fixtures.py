#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""按题库里的 expected_ocr 生成 OCR 练习图（SVG），方便“自制图片”。

题库里的 8 条 OCR 题没有真实图片，只有文字描述（image_desc）和期望识别结果（expected_ocr）。
这个脚本把 expected_ocr 按每题指定的字体/字号/底色排成 SVG，你用浏览器打开后截图即可：

    python3 scripts/eval/make_ocr_fixtures.py --dataset docs/eval/dataset \
        --out-dir docs/eval/dataset/ocr-fixtures

然后：浏览器打开 ocr-fixtures/O01.svg → 截取整张图 → 存成 docs/eval/dataset/images/O01.png
（PNG 放进 images/ 之后，score.py 的报告里“图片”一列会从“需自制”变成“已提供”）。

注意：
- SVG 只是**排版素材**，字体取决于本机安装情况；不同机器截出来的图可能有细微差别，
  这正是需要人工确认“图片与 expected_ocr 一致”的原因。
- 截图时请用 100% 缩放、不要压缩；同一张图给所有被测工具用同一份。
"""

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import score  # noqa: E402

# 每题的排版：底色、文字颜色、字体、字号、行高
STYLES = {
    "O01": {"bg": "#1e1e1e", "fg": "#f2f2f2", "font": "Menlo, monospace", "size": 13, "lh": 22},
    "O02": {"bg": "#f5f5f7", "fg": "#1d1d1f", "font": "SF Pro Text, Helvetica, sans-serif", "size": 13, "lh": 26},
    "O03": {"bg": "#ffffff", "fg": "#222222", "font": "SF Pro Text, Helvetica, sans-serif", "size": 14, "lh": 26},
    "O04": {"bg": "#ffffff", "fg": "#111111", "font": "Times New Roman, serif", "size": 11, "lh": 20},
    "O05": {"bg": "#ededed", "fg": "#111111", "font": "PingFang SC, SF Pro Text, sans-serif", "size": 14, "lh": 28},
    "O06": {"bg": "#ffffff", "fg": "#111111", "font": "Menlo, monospace", "size": 13, "lh": 24},
    "O07": {"bg": "#ffffff", "fg": "#bbbbbb", "font": "SF Pro Text, Helvetica, sans-serif", "size": 10, "lh": 18},
    "O08": {"bg": "#1e1e1e", "fg": "#d6d6d6", "font": "Menlo, monospace", "size": 12, "lh": 20},
}
DEFAULT_STYLE = {"bg": "#ffffff", "fg": "#111111", "font": "Menlo, monospace", "size": 13, "lh": 22}


def xml_escape(text: str) -> str:
    return (text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
            .replace('"', "&quot;"))


def render_svg(lines, style) -> str:
    pad_x = 28
    pad_y = 34
    width = 860
    height = pad_y + style["lh"] * max(1, len(lines)) + 18
    parts = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">'
        % (width, height, width, height),
        '  <rect width="100%%" height="100%%" fill="%s"/>' % style["bg"],
        '  <g font-family="%s" font-size="%d" fill="%s" xml:space="preserve" style="white-space: pre">'
        % (xml_escape(style["font"]), style["size"], style["fg"]),
    ]
    for index, line in enumerate(lines):
        y = pad_y + style["lh"] * index
        parts.append('    <text x="%d" y="%d">%s</text>' % (pad_x, y, xml_escape(line)))
    parts.append("  </g>")
    parts.append("</svg>")
    return "\n".join(parts) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description="按 expected_ocr 生成 OCR 练习图（SVG）")
    parser.add_argument("--dataset", default="docs/eval/dataset")
    parser.add_argument("--out-dir", default="docs/eval/dataset/ocr-fixtures")
    opts = parser.parse_args()

    try:
        items, _by_id, _fp, _warn = score.load_dataset(opts.dataset)
    except score.Fatal as exc:
        print("题库错误：%s" % exc.args[0], file=sys.stderr)
        return 2

    ocr_items = [i for i in items if i.kind == "ocr"]
    if not ocr_items:
        print("题库里没有 OCR 条目", file=sys.stderr)
        return 2

    if not os.path.isdir(opts.out_dir):
        os.makedirs(opts.out_dir, exist_ok=True)

    for item in ocr_items:
        lines = item.multiline("expected_ocr").split("\n")
        style = STYLES.get(item.id, DEFAULT_STYLE)
        path = os.path.join(opts.out_dir, "%s.svg" % item.id)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(render_svg(lines, style))
        print("已生成 %s（%d 行，%s %dpx）" % (path, len(lines), style["font"], style["size"]))

    print("\n下一步：用浏览器打开这些 SVG，100%% 缩放截图，存成 %s/images/<ID>.png"
          % os.path.dirname(os.path.abspath(opts.out_dir)), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
