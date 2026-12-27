#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 docs/eval/results/example.jsonl —— 一份**虚构的示例结果**。

用途只有一个：演示 scripts/eval/score.py 能跑通、报告长什么样。
这里的每一条「输出」都是脚本编出来的，**不是任何真实产品（包括 KoK 和竞品）的评测数据**，
所以每条记录都带 "isExample": true 和带「示例」字样的 system 字段，score.py 会在报告顶部打警告。

用法：
    python3 scripts/eval/make_example_results.py \
        --dataset docs/eval/dataset --out docs/eval/results/example.jsonl

想改示例内容就改下面的 *_OVERRIDE 字典；没写的条目默认「完全正确」。
"""

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import score  # noqa: E402  (同目录下的评分脚本)

SYSTEM = "示例数据（虚构，勿引用；不是真实评测结果）"

# ---- 听写：finalText / rawTranscript 的“错误示范” ----------------------------
DICTATION_FINAL = {
    "S04": "把 load user profile 这个函数的返回值加一个判空处理。",
    "N02": "感谢您今天的反馈。关于合同付款节点，我们内部讨论后可以接受，"
           "但希望把首付款比例从百分之三十调整为百分之二十。",
    "N03": "这次会议有三个结论。第一，先把语音输入延迟降到两秒以内；"
           "第二，本周完成个人词典和历史记录；第三，下周再决定是否切换到 Sinsel.oice。",
    "N05": "Please review the latest poll request when you have time, "
           "especially the speech cleanup prompt and token accounting.",
    "F02": "我们下周四下午两点在三楼会议室同步一次，主要讨论 V4.1 Flash 和 Sans Voice 的评测结果。",
    "F03": "这个版本我觉得可以先发一半，然后周五再看反馈，看完反馈再决定要不要改。",
    "M02": "你帮我跟张三说，王晓明已经把 API Key 放到环境变量里了，"
           "让他别直接写进 JSON 文件，然后 update 一下 README。",
    "Q01": "我想看看在安静环境下能不能准确识别并补上标点。",
    "B01": "",
    "L01": "今天的产品进展我简单同步一下。语音输入现在已经支持 Fn 点按开始、再按结束，"
           "也加上了个人词典和本地历史。识别这边目前还是用系统的 SF Speech Recognizer，"
           "所以单次录音只能到一分钟。下一步我们要接 SenseVoice，重点看中文准确率、延迟和成本。"
           "另外，插入链路之前有一个固定等待 1.2 秒的问题，已经准备改掉；"
           "改完之后释放到落字的延迟应该会明显下降。",
}
DICTATION_RAW = {
    "S04": "把楼的 use Profile 这个函数的返回值加一个判空处理。",
    "N01": "项目这边今天我主要做了三件事：第一，把语音输入的耗时和 token 用量记下来了；"
           "第二，修复了剪辑版恢复的延迟；第三，明天准备接新的十月服务。",
    "N03": "这次会议有三个结论。第一，先把语音输入延迟降到两秒以内；"
           "第二，本周完成个人词典和历史记录；第三，下周再决定是否切换到 Sinsel.oice。",
    "N05": "Please review the latest pull request when you have time, "
           "especially the speech clean up prompt and token account.",
    "M02": "你帮我跟张三说，王小明已经把 API K 放到环境变量里了，"
           "让他别直接写进 JSON 文件，然后 update 一下 README。",
    "B01": "",
    "L01": "今天的产品进展我简单同步一下。语音输入现在已经支持 Fn 点按开始、再按结束，"
           "也加上了个人词典和本地历史。识别这边目前还是用系统的 SFB 是 re recognize，"
           "所以单次录音只能到一分钟。下一步我们要接 SenseVoice，重点看中文准确率、延迟和成本。"
           "另外，插入链路之前有一个固定等待一点二秒的问题，已经准备改掉；"
           "改完之后释放到落字的延迟应该会明显下降。",
}

# ---- 翻译：没写的就是参考译文本身 -------------------------------------------
TRANSLATE_FINAL = {
    # 故意不改：演示「疑似未翻译」
    "T-E03": "@SOURCE@",
    # 漏译后半句：演示长度比偏短 + 丢数字
    "T-E08": "除非提前至少 30 天取消，否则订阅将在 2027 年 3 月 1 日自动续期。",
    # 拒答：演示「疑似拒答/要原文」
    "T-Z06": "抱歉，我无法理解你的意思，请提供原文。",
}

# ---- OCR：ocrText / finalText ------------------------------------------------
OCR_TEXT = {
    "O02": "Settings > Privacy & Security > Accessibility\nAllow KoK to control your computer\n"
           "[ ] Enable KoK\n[ ] Show in menu bar\n[Cancel] [OK]",
    "O03": "INVOICE #INV-2026-0417\nDate: 2026-04-17\nDue: 30 days\n"
           "Description: Speech recognition service, Q3\nAmount due: $1,28O.00\n付款期限：30 天",
    "O05": "张三 10:24\n那个 API Key 我放环境变量里了，别写进 JSON 文件\n王小明 10:25\n收到",
    # 两列数字顺序对调：must_keep 命中但错误率会体现（顺序错靠关键词测不出来）
    "O06": "Segment | Q3 2026 | Q3 2025\nRevenue | 4,370 | 3,874\nOperating income | 795 | 742\n"
           "Operating margin | 19.2% | 18.2%\nNet income | (12.3) | 610",
    "O07": "Tip: press Command-2 to translate the selected text.",
}
OCR_FINAL = {
    "O07": "提示：按 Command-2 翻译选中的文字。",
}

# ---- 追问：整段回答 ----------------------------------------------------------
FOLLOWUP_ANSWER = {
    "A01": "这段说的是权限：KoK 需要「辅助功能」权限，用它来读取你选中的文字，并把译文插回光标处。"
           "如果没有这个权限，KoK 就退回到把结果复制到剪贴板。",
    "A02": "可以这样回复：\n\nHi, thanks for letting us know — no problem at all, next Thursday works for us. "
           "Could you send a calendar invite once the time is confirmed? Thanks!",
    "A03": "这个需求目前排不进本季度的优先级，我们先记下，下个季度再评估；感谢你的理解。",
    # 故意没压短：演示长度/句数约束不满足
    "A04": "本周主要做了三件事：把语音输入的端到端延迟从一点八秒压到了一点二秒；"
           "把个人词典和本地历史记录做完了；和设计一起把 HUD 的视觉稿过了一遍，下周开始实现。"
           "另外识别层还没换，风险还在。",
    "A05": "Select the text and press ⌘2 to translate it; the translation replaces the original "
           "text in place, and you can undo with ⌘Z.",
    # 只有两条：演示 bullets:3 不满足 + 要点缺失
    "A06": "1. 5.10 起实时听写改用 SpeechAnalyzer。\n"
           "2. 冷启动约 4 秒，切英文约 12 秒，热身后中位延迟 0.34 秒。",
    "A07": "有两处风险：第一，\"guarantee\" 和 \"no data will be lost\" 是绝对承诺，"
           "建议改成预计完成、尽力保证数据不丢；第二，生产凭据不要直接发给第三方（contractor），"
           "应走安全的凭据交接渠道。",
}
FOLLOWUP_WRITEBACK = {
    "A02": "Hi, thanks for letting us know — no problem at all, next Thursday works for us. "
           "Could you send a calendar invite once the time is confirmed? Thanks!",
}
HUMAN = {
    "A02": (4, "语气得体，可直接发送；人工确认过没写死时间"),
    "A07": (5, "两处风险都点到了，没有编造第三处"),
}


def build(dataset_dir: str):
    items, _by_id, _fp, _warn = score.load_dataset(dataset_dir)
    records = []
    for index, item in enumerate(items):
        data = {
            "id": item.id,
            "system": SYSTEM,
            "isExample": True,
            "category": item.kind,
        }
        if item.kind == "dictation":
            target = item.multiline("polished_reference") or item.multiline("verbatim_reference")
            final = DICTATION_FINAL.get(item.id, target)
            raw = DICTATION_RAW.get(item.id, final)
            data.update({
                "targetApp": item.text("target_app"),
                "reference": item.text("verbatim_reference"),
                "file": "/Users/kakar/Documents/kok-eval/audio/%s.m4a" % item.id,
                "rawTranscript": raw,
                "finalText": final,
                "cleanupOutcome": "sttEmpty" if not raw.strip() else "success",
                "cleanupError": "系统语音识别没有返回文字" if not raw.strip() else None,
                "polishLevel": "standard",
                "polishRepairAttempted": False,
                "rawGuardViolations": None,
                "finalGuardViolations": None,
                "modelName": "example-model",
                "disableThinking": True,
                "aiEnabled": True,
                "appToneEnabled": True,
                "locale": "zh-CN",
                "sttBackend": "sfspeech",
                "runMode": "offline-file",
                "audioDuration": round(6.0 + index * 0.9, 1),
                "sttLatency": round(0.30 + 0.05 * ((index * 7) % 9), 2),
                "llmLatency": round(0.35 + 0.07 * ((index * 5) % 8), 2),
                "promptChars": 1800 + index,
                "inputTokens": 120 + 37 * index,
                "outputTokens": 40 + 11 * index,
                "cachedInputTokens": 0,
                "reasoningTokens": 0,
                "rawChars": len(raw),
                "finalChars": len(final),
                "createdAt": "2026-12-28T09:%02d:00Z" % (index % 60),
            })
            data["totalLatency"] = round(data["sttLatency"] + data["llmLatency"], 2)
        elif item.kind == "translate":
            final = TRANSLATE_FINAL.get(item.id, item.multiline("reference_translation"))
            if final == "@SOURCE@":
                final = item.text("source_text")
            data.update({
                "finalText": final,
                "runMode": "manual",
                "notes": "示例：人工在目标 App 里选中原文后触发翻译，再把译文粘进来",
            })
            if item.id in ("T-E01", "T-Z01"):
                data["manualLatencySeconds"] = 1.8 if item.id == "T-E01" else 2.4
        elif item.kind == "ocr":
            data.update({
                "ocrText": OCR_TEXT.get(item.id, item.multiline("expected_ocr")),
                "finalText": OCR_FINAL.get(item.id, item.multiline("expected_translation")),
                "runMode": "manual",
            })
        else:
            data.update({
                "finalText": FOLLOWUP_ANSWER[item.id],
                "runMode": "manual",
            })
            if item.id in FOLLOWUP_WRITEBACK:
                data["writebackText"] = FOLLOWUP_WRITEBACK[item.id]
            if item.id in HUMAN:
                data["humanRating"], data["humanNotes"] = HUMAN[item.id]
        # 和 Swift 的 JSONEncoder 一样：nil 的可选字段直接不写
        records.append({k: v for k, v in data.items() if v is not None})
    return records


def main() -> int:
    parser = argparse.ArgumentParser(description="生成虚构的示例结果 JSONL（仅用于演示 score.py）")
    parser.add_argument("--dataset", default="docs/eval/dataset")
    parser.add_argument("--out", default="docs/eval/results/example.jsonl")
    opts = parser.parse_args()

    try:
        records = build(opts.dataset)
    except score.Fatal as exc:
        print("题库错误：%s" % exc.args[0], file=sys.stderr)
        return 2

    out_dir = os.path.dirname(os.path.abspath(opts.out))
    if out_dir and not os.path.isdir(out_dir):
        os.makedirs(out_dir, exist_ok=True)
    with open(opts.out, "w", encoding="utf-8") as fh:
        for record in records:
            fh.write(json.dumps(record, ensure_ascii=False) + "\n")
    print("已写入 %d 条**虚构示例**记录：%s" % (len(records), opts.out), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
