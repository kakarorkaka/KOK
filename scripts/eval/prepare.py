#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""评测前的两个小工具（都只读题库，不联网）。

1) 生成「待填结果模板」——每条题目一行，字段已经摆好，人工跑完直接往里填：

    python3 scripts/eval/prepare.py template --dataset docs/eval/dataset \
        --system "KoK 5.29" --out /tmp/kok-run.jsonl

2) 生成 KoK 离线听写跑批用的 manifest（KOK_EVAL_MANIFEST 指向的 JSON 数组）：

    python3 scripts/eval/prepare.py voice-manifest --dataset docs/eval/dataset \
        --audio-dir /Users/kakar/Documents/kok-eval/audio --out /tmp/voice-manifest.json

模板里的输入字段（sourceText / selectedText / userQuestion / imageDesc 等）只是方便操作的人复制，
score.py 不看它们；评分只看 id、finalText、ocrText、rawTranscript、writebackText 这几个字段。
"""

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import score  # noqa: E402


def build_template(items, system):
    rows = []
    for item in items:
        data = {
            "id": item.id,
            "system": system,
            "category": item.kind,
            "runMode": "manual",
        }
        if item.kind == "dictation":
            data.update({
                "targetApp": item.text("target_app"),
                "reference": item.text("verbatim_reference"),
                "condition": item.text("condition"),
                "rawTranscript": "",
                "finalText": "",
            })
        elif item.kind == "translate":
            data.update({
                "direction": item.text("direction"),
                "sourceText": item.text("source_text"),
                "finalText": "",
            })
        elif item.kind == "ocr":
            data.update({
                "direction": item.text("direction"),
                "imageDesc": item.text("image_desc"),
                "setupHint": item.text("setup_hint"),
                "ocrText": "",
                "finalText": "",
            })
        else:
            data.update({
                "selectedText": item.text("selected_text"),
                "userQuestion": item.text("user_question"),
                "finalText": "",
                "writebackText": "",
            })
        data["notes"] = ""
        rows.append(data)
    return rows


def build_voice_manifest(items, audio_dir):
    entries = []
    missing = []
    for item in items:
        if item.kind != "dictation":
            continue
        path = os.path.join(audio_dir, "%s.m4a" % item.id)
        if not os.path.isfile(path):
            alt = os.path.join(audio_dir, "%s.wav" % item.id)
            path = alt if os.path.isfile(alt) else path
        if not os.path.isfile(path):
            missing.append(item.id)
        entries.append({
            "id": item.id,
            "file": path,
            "targetApp": item.text("target_app"),
            "reference": item.text("verbatim_reference"),
        })
    return entries, missing


def main() -> int:
    parser = argparse.ArgumentParser(description="生成结果模板或 KoK 听写 manifest")
    sub = parser.add_subparsers(dest="mode", required=True)

    tpl = sub.add_parser("template", help="生成待填的结果 JSONL 模板")
    tpl.add_argument("--dataset", default="docs/eval/dataset")
    tpl.add_argument("--system", default="", help="写进每条记录的 system 字段，例如 KoK 5.29")
    tpl.add_argument("--out", default="-")

    man = sub.add_parser("voice-manifest", help="生成 KOK_EVAL_MANIFEST 用的 JSON 数组")
    man.add_argument("--dataset", default="docs/eval/dataset")
    man.add_argument("--audio-dir", default="/Users/kakar/Documents/kok-eval/audio")
    man.add_argument("--out", default="-")

    opts = parser.parse_args()

    try:
        items, _by_id, _fp, _warn = score.load_dataset(opts.dataset)
    except score.Fatal as exc:
        print("题库错误：%s" % exc.args[0], file=sys.stderr)
        return 2

    if opts.mode == "template":
        rows = build_template(items, opts.system)
        text = "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)
        label = "结果模板（%d 条）" % len(rows)
    else:
        entries, missing = build_voice_manifest(items, opts.audio_dir)
        text = json.dumps(entries, ensure_ascii=False, indent=2) + "\n"
        label = "听写 manifest（%d 条）" % len(entries)
        if missing:
            print("警告：这些 ID 在 %s 下找不到音频文件：%s" % (opts.audio_dir, "、".join(missing)),
                  file=sys.stderr)

    if opts.out in ("-", ""):
        sys.stdout.write(text)
    else:
        out_dir = os.path.dirname(os.path.abspath(opts.out))
        if out_dir and not os.path.isdir(out_dir):
            os.makedirs(out_dir, exist_ok=True)
        with open(opts.out, "w", encoding="utf-8") as fh:
            fh.write(text)
        print("已写入%s：%s" % (label, opts.out), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
