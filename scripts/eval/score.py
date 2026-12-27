#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""KoK 双语评测集评分脚本（阶段二 T9）

用法：
    python3 scripts/eval/score.py --dataset docs/eval/dataset \
        --results docs/eval/results/example.jsonl --out /tmp/report.md

只依赖 Python 标准库，不联网。做的事情：
  1. 读题库（docs/eval/dataset 下的 4 个 CSV）并做结构校验；
  2. 读一份或多份「结果 JSONL」（KoK 的 VoiceEvaluationRunner 输出可直接喂进来）；
  3. 按类别算自动指标与条目分（0–100），输出 Markdown 报告。

退出码：
  0  报告已生成（可能有警告）
  2  题库有问题
  3  结果文件有问题（JSON 解析失败 / 缺必填字段 / id 不在题库 / 重复 id）
  4  没有任何可评分的条目

口径、权重和「测不出什么」写在 docs/eval/README.md 里；本文件只负责实现。
"""

import argparse
import csv
import hashlib
import json
import math
import os
import re
import sys
import time
from typing import Dict, List, Optional, Tuple

# --------------------------------------------------------------------------
# 常量
# --------------------------------------------------------------------------

KINDS = ("dictation", "translate", "ocr", "followup")
KIND_LABEL = {
    "dictation": "听写",
    "translate": "翻译",
    "ocr": "截图/OCR",
    "followup": "追问",
}
HEADING_LABEL = {
    "dictation": "听写明细",
    "translate": "翻译明细",
    "ocr": "截图/OCR 明细",
    "followup": "追问明细",
}
KIND_FILE = {
    "dictation": "dictation.csv",
    "translate": "translation.csv",
    "ocr": "ocr.csv",
    "followup": "followup.csv",
}
# 必填列：缺了就报错。其它列缺失只给警告。
REQUIRED_COLUMNS = {
    "dictation": ["id", "category", "target_app", "verbatim_reference", "focus"],
    "translate": ["id", "category", "direction", "source_text", "reference_translation", "focus"],
    "ocr": ["id", "category", "direction", "image_desc", "expected_ocr", "focus"],
    "followup": ["id", "category", "selected_text", "user_question", "expected_points", "focus"],
}
OPTIONAL_COLUMNS = {
    "dictation": ["must_keep", "polished_reference", "condition", "notes"],
    "translate": ["subtype", "must_keep", "notes"],
    "ocr": ["subtype", "setup_hint", "expected_translation", "must_keep", "notes"],
    "followup": [
        "subtype", "point_keywords", "context_keywords", "writeback_expected",
        "writeback_keywords", "length_rule", "format_rule", "notes",
    ],
}
DIRECTIONS = ("en2zh", "zh2en", "none")

# 结果 JSONL 里各类的必填字段
REQUIRED_RESULT_FIELDS = {
    "dictation": ["finalText"],
    "translate": ["finalText"],
    "ocr": ["ocrText", "finalText"],
    "followup": ["finalText"],
}

DIAG_FIELDS = [
    "cleanupOutcome", "sttBackend", "modelName", "polishLevel", "locale",
    "runMode", "aiEnabled", "appToneEnabled", "disableThinking",
]
LATENCY_FIELDS = ["sttLatency", "llmLatency", "totalLatency", "manualLatencySeconds"]
TOKEN_FIELDS = ["inputTokens", "outputTokens", "reasoningTokens", "cachedInputTokens"]

# 只在“明显是模型在拒答/要原文”时命中，避免把礼貌回复里的“抱歉/无法”误判
REFUSAL_MARKERS = [
    "作为 ai", "作为一个 ai", "as an ai", "i cannot", "i can't",
    "i'm sorry, but i can't", "抱歉，我无法理解", "我无法理解",
    "请提供原文", "请把原文", "please provide the text",
]

# 长度比（译文内容字符数 / 参考译文内容字符数）的可接受区间
LEN_BAND = (0.6, 1.6)
LEN_ZERO = (0.3, 2.5)


class Fatal(Exception):
    """致命错误：直接以给定退出码结束。"""


# --------------------------------------------------------------------------
# 文本工具
# --------------------------------------------------------------------------

def to_halfwidth(text: str) -> str:
    """全角 ASCII → 半角；全角空格 → 半角空格。"""
    out = []
    for ch in text:
        code = ord(ch)
        if code == 0x3000:
            out.append(" ")
        elif 0xFF01 <= code <= 0xFF5E:
            out.append(chr(code - 0xFEE0))
        else:
            out.append(ch)
    return "".join(out)


def is_cjk(ch: str) -> bool:
    code = ord(ch)
    return (
        0x3400 <= code <= 0x4DBF
        or 0x4E00 <= code <= 0x9FFF
        or 0xF900 <= code <= 0xFAFF
        or 0x3040 <= code <= 0x30FF
    )


CONNECTORS = set("._-:/@#+")


def unit_tokens(text: str) -> List[str]:
    """主指标用的切分：汉字逐字，英文/数字按整词。

    英文/数字串内部的 . _ - : / @ # + 只要两侧都是字母数字就并进同一个词，
    这样 V4.1、12.4s、2026-12-27T18:04:22Z 都算一个单位。
    """
    text = to_halfwidth(text)
    units: List[str] = []
    buf: List[str] = []
    n = len(text)

    def flush() -> None:
        if buf:
            units.append("".join(buf))
            del buf[:]

    for i, ch in enumerate(text):
        if is_cjk(ch):
            flush()
            units.append(ch)
        elif ch.isalnum():
            buf.append(ch)
        elif ch in CONNECTORS and buf and i + 1 < n and text[i + 1].isalnum() and not is_cjk(text[i + 1]):
            buf.append(ch)
        else:
            flush()
    flush()
    return units


def unit_mode(units: List[str]) -> str:
    has_cjk = any(len(u) == 1 and is_cjk(u) for u in units)
    has_word = any(not (len(u) == 1 and is_cjk(u)) for u in units)
    if has_cjk and has_word:
        return "字+词"
    if has_cjk:
        return "字"
    return "词"


def content_chars(text: str) -> List[str]:
    """只留字母、数字、汉字（去掉空白与标点），用于字符级 CER 与长度统计。"""
    return [c for c in to_halfwidth(text) if c.isalnum()]


def norm_match(text: str) -> str:
    """must_keep / 关键词匹配用：半角、去空白、忽略大小写，保留标点。"""
    return re.sub(r"\s+", "", to_halfwidth(text)).casefold()


def edit_distance(a: List[str], b: List[str]) -> int:
    if not a:
        return len(b)
    if not b:
        return len(a)
    prev = list(range(len(b) + 1))
    cur = [0] * (len(b) + 1)
    for i in range(1, len(a) + 1):
        cur[0] = i
        ai = a[i - 1]
        for j in range(1, len(b) + 1):
            cost = 0 if ai == b[j - 1] else 1
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        prev, cur = cur, prev
    return prev[len(b)]


def error_rate(ref_units: List[str], hyp_units: List[str]) -> float:
    """Levenshtein 距离 / 参考长度；参考为空时按 0/1 处理；上限 1.0。"""
    if not ref_units:
        return 0.0 if not hyp_units else 1.0
    return min(1.0, edit_distance(ref_units, hyp_units) / float(len(ref_units)))


def prep(text: str, opts) -> str:
    """错误率比较前的准备：--fold-case 时折叠大小写。

    must_keep / 关键词匹配不受影响（norm_match 本来就忽略大小写）。
    """
    return text.casefold() if getattr(opts, "fold_case", False) else text


def bigram_overlap(ref: str, hyp: str) -> Optional[float]:
    """参考译文与输出的字符二元组重合度，仅供参考，不进分数。"""
    r = "".join(content_chars(ref))
    h = "".join(content_chars(hyp))
    if len(r) < 2:
        return None
    rb = {r[i:i + 2] for i in range(len(r) - 1)}
    if not rb:
        return None
    hb = {h[i:i + 2] for i in range(len(h) - 1)}
    return len(rb & hb) / float(len(rb))


def band_score(ratio: Optional[float]) -> Optional[float]:
    if ratio is None:
        return None
    low, high = LEN_BAND
    zlow, zhigh = LEN_ZERO
    if low <= ratio <= high:
        return 1.0
    if ratio < low:
        return max(0.0, (ratio - zlow) / (low - zlow))
    return max(0.0, (zhigh - ratio) / (zhigh - high))


def untranslated(direction: str, text: str) -> bool:
    """粗判“根本没翻译”：按目标语言字符占比。"""
    if direction == "none":
        return False
    t = to_halfwidth(text)
    cjk = sum(1 for c in t if is_cjk(c))
    latin = sum(1 for c in t if c.isascii() and c.isalpha())
    total = cjk + latin
    if total == 0:
        return True
    if direction == "en2zh":
        return (cjk / float(total)) < 0.3
    return (latin / float(total)) < 0.5


def has_refusal(text: str) -> bool:
    low = to_halfwidth(text).casefold()
    return any(m in low for m in REFUSAL_MARKERS)


NUMBER_RE = re.compile(r"\d+(?:[.,]\d+)*")


def auto_number_check(reference: str, output: str) -> List[str]:
    """参考文本里出现过的阿拉伯数字串，在输出里找不到就报出来（仅提示，不进分数）。"""
    ref = to_halfwidth(reference)
    out = re.sub(r"\s+", "", to_halfwidth(output))
    out_plain = out.replace(",", "")
    missing = []
    seen = set()
    for num in NUMBER_RE.findall(ref):
        if num in seen:
            continue
        seen.add(num)
        if num in out:
            continue
        plain = num.replace(",", "")
        if plain and plain in out_plain:
            continue
        missing.append(num)
    return missing


def percentile(values: List[float], p: float) -> Optional[float]:
    if not values:
        return None
    s = sorted(values)
    idx = max(0, min(len(s) - 1, int(math.ceil(p / 100.0 * len(s))) - 1))
    return s[idx]


def fmt_pct(value: Optional[float]) -> str:
    if value is None:
        return "—"
    return "%.1f%%" % (value * 100.0)


def fmt_num(value: Optional[float], digits: int = 2) -> str:
    if value is None:
        return "—"
    return ("%." + str(digits) + "f") % value


def fmt_score(value: Optional[float]) -> str:
    if value is None:
        return "—"
    return "%.1f" % value


def md_cell(text) -> str:
    if text is None:
        return "—"
    s = str(text).replace("\n", " ").replace("|", "\\|").strip()
    return s if s else "—"


# --------------------------------------------------------------------------
# must_keep / 关键词
# --------------------------------------------------------------------------

class Token:
    """一个必须保住的事实：display 是展示用原文，alts 是可接受的写法。"""

    __slots__ = ("display", "alts")

    def __init__(self, display: str, alts: List[str]):
        self.display = display
        self.alts = [norm_match(a) for a in alts if a.strip()]


def parse_tokens(raw: Optional[str], field: str, where: str,
                 problems: List[str], warnings: Optional[List[str]] = None) -> List[Token]:
    """`A/B|C` → [Token(A|B 的替代写法), Token(C)]。空串返回 []。

    结构性问题（空条目）进 problems（题库里会中止）；过短的写法只进 warnings。
    """
    if raw is None:
        return []
    raw = raw.strip()
    if not raw:
        return []
    if warnings is None:
        warnings = []
    tokens: List[Token] = []
    for piece in raw.split("|"):
        piece = piece.strip()
        if not piece:
            problems.append("%s: %s 里有多余的 |（空条目）" % (where, field))
            continue
        alts = [a.strip() for a in piece.split("/") if a.strip()]
        if not alts:
            problems.append("%s: %s 的条目 %r 没有可用写法" % (where, field, piece))
            continue
        for alt in alts:
            if len(norm_match(alt)) <= 1:
                warnings.append(
                    "%s: %s 的写法 %r 过短，子串匹配容易误命中，建议写成有区分度的形式"
                    % (where, field, alt)
                )
        tokens.append(Token(piece, alts))
    return tokens


class KeepResult:
    def __init__(self, total: int, missing: List[str]):
        self.total = total
        self.missing = missing

    @property
    def hits(self) -> int:
        return self.total - len(self.missing)

    @property
    def ratio(self) -> Optional[float]:
        if self.total == 0:
            return None
        return self.hits / float(self.total)


def keep_check(tokens: List[Token], text: str) -> KeepResult:
    hay = norm_match(text)
    missing = []
    for token in tokens:
        if not any(alt and alt in hay for alt in token.alts):
            missing.append(token.display)
    return KeepResult(len(tokens), missing)


# --------------------------------------------------------------------------
# 题库
# --------------------------------------------------------------------------

class Item:
    def __init__(self, kind: str, row: Dict[str, str], line: int, path: str):
        self.kind = kind
        self.row = row
        self.line = line
        self.path = path
        self.id = (row.get("id") or "").strip()
        self.tokens: Dict[str, List[Token]] = {}

    @property
    def where(self) -> str:
        return "%s:%d(%s)" % (os.path.basename(self.path), self.line, self.id or "?")

    def text(self, field: str) -> str:
        value = self.row.get(field)
        return value.strip() if isinstance(value, str) else ""

    def multiline(self, field: str) -> str:
        """CSV 里用 \\n 表示换行的字段（OCR 的版面、说明文字）。"""
        return self.text(field).replace("\\n", "\n")

    def subtype(self) -> str:
        return self.text("subtype") or self.text("category")


def load_dataset(dataset_dir: str) -> Tuple[List[Item], Dict[str, Item], str, List[str]]:
    """返回 (有序条目, id→条目, 题库指纹, 警告)。题库结构错误抛 Fatal。"""
    if not os.path.isdir(dataset_dir):
        raise Fatal("题库目录不存在：%s" % dataset_dir, 2)

    items: List[Item] = []
    by_id: Dict[str, Item] = {}
    warnings: List[str] = []
    hasher = hashlib.sha256()

    for kind in KINDS:
        path = os.path.join(dataset_dir, KIND_FILE[kind])
        if not os.path.isfile(path):
            raise Fatal("题库缺少文件：%s（%s 类题目需要它）" % (path, KIND_LABEL[kind]), 2)
        with open(path, "rb") as fh:
            hasher.update(fh.read())
        with open(path, "r", encoding="utf-8-sig", newline="") as fh:
            reader = csv.DictReader(fh)
            if not reader.fieldnames:
                raise Fatal("%s 是空文件或没有表头" % path, 2)
            header = [h.strip() for h in reader.fieldnames if h is not None]
            missing = [c for c in REQUIRED_COLUMNS[kind] if c not in header]
            if missing:
                raise Fatal("%s 缺少必填列：%s（现有列：%s）" % (path, "、".join(missing), "、".join(header)), 2)
            for col in OPTIONAL_COLUMNS[kind]:
                if col not in header:
                    warnings.append("%s 缺少可选列 %s，相关指标会按“无”处理" % (os.path.basename(path), col))

            for line_no, raw_row in enumerate(reader, start=2):
                row = {}
                extra = raw_row.get(None)
                if extra and any(str(v).strip() for v in extra):
                    raise Fatal(
                        "%s 第 %d 行的列数比表头多（多出来的内容：%s）。请检查有没有多写逗号。"
                        % (os.path.basename(path), line_no, " / ".join(str(v) for v in extra)), 2)
                short = [k for k, v in raw_row.items() if k is not None and v is None]
                if short:
                    raise Fatal(
                        "%s 第 %d 行的列数比表头少（缺少：%s）。请补齐逗号。"
                        % (os.path.basename(path), line_no, "、".join(short)), 2)
                for key, value in raw_row.items():
                    if key is None:
                        continue
                    row[key.strip()] = value if isinstance(value, str) else ""
                if not any(v.strip() for v in row.values()):
                    continue  # 空行
                item = Item(kind, row, line_no, path)
                problems: List[str] = []
                _validate_item(item, problems)
                item.tokens["must_keep"] = parse_tokens(
                    item.text("must_keep"), "must_keep", item.where, problems, warnings)
                if kind == "followup":
                    item.tokens["point_keywords"] = parse_tokens(
                        item.text("point_keywords"), "point_keywords", item.where, problems, warnings)
                    item.tokens["context_keywords"] = parse_tokens(
                        item.text("context_keywords"), "context_keywords", item.where, problems, warnings)
                    item.tokens["writeback_keywords"] = parse_tokens(
                        item.text("writeback_keywords"), "writeback_keywords", item.where, problems, warnings)
                if problems:
                    raise Fatal("题库 %s 有问题：\n  - %s" % (item.where, "\n  - ".join(problems)), 2)
                if item.id in by_id:
                    raise Fatal("题库里 id 重复：%s（%s 与 %s）" % (item.id, by_id[item.id].where, item.where), 2)
                by_id[item.id] = item
                items.append(item)

    if not items:
        raise Fatal("题库是空的：%s" % dataset_dir, 2)
    return items, by_id, hasher.hexdigest()[:8], warnings


def _validate_item(item: Item, problems: List[str]) -> None:
    if not item.id:
        problems.append("缺少 id")
        return
    if not re.match(r"^[A-Za-z0-9][A-Za-z0-9_\-]*$", item.id):
        problems.append("id %r 含非法字符（只允许字母、数字、- 和 _）" % item.id)
    category = item.text("category")
    if not category:
        problems.append("缺少 category")
    elif item.kind != "dictation" and category != item.kind:
        problems.append("category 应为 %r，实际是 %r" % (item.kind, category))
    if not item.text("focus"):
        problems.append("缺少 focus（评分重点）")

    if item.kind == "dictation":
        if not item.text("verbatim_reference"):
            problems.append("缺少 verbatim_reference")
        if not item.text("target_app"):
            problems.append("缺少 target_app")
    elif item.kind == "translate":
        if item.text("direction") not in DIRECTIONS:
            problems.append("direction 必须是 en2zh / zh2en / none，实际是 %r" % item.text("direction"))
        if not item.text("source_text"):
            problems.append("缺少 source_text")
        if not item.text("reference_translation"):
            problems.append("缺少 reference_translation")
    elif item.kind == "ocr":
        if item.text("direction") not in DIRECTIONS:
            problems.append("direction 必须是 en2zh / zh2en / none，实际是 %r" % item.text("direction"))
        if not item.text("image_desc"):
            problems.append("缺少 image_desc")
        if not item.text("expected_ocr"):
            problems.append("缺少 expected_ocr")
        if item.text("direction") != "none" and not item.text("expected_translation"):
            problems.append("direction 不是 none 时必须给 expected_translation")
    elif item.kind == "followup":
        if not item.text("selected_text"):
            problems.append("缺少 selected_text")
        if not item.text("user_question"):
            problems.append("缺少 user_question")
        if not item.text("expected_points"):
            problems.append("缺少 expected_points")
        wb = item.text("writeback_expected").lower()
        if wb not in ("", "yes", "no"):
            problems.append("writeback_expected 只能是 yes / no，实际是 %r" % item.text("writeback_expected"))
        if wb == "yes" and not item.text("writeback_keywords"):
            problems.append("writeback_expected=yes 时必须给 writeback_keywords，否则无法自动判定")
        for field in ("length_rule", "format_rule"):
            rule = item.text(field)
            if not rule:
                continue
            if not _parse_rule(rule):
                problems.append("%s 格式不对：%r（支持 max:N / min:N / bullets:N / max_sentences:N）"
                                % (field, rule))


def _parse_rule(rule: str) -> Optional[Tuple[str, int]]:
    m = re.match(r"^(max|min|bullets|max_sentences):(\d+)$", rule.strip())
    if not m:
        return None
    return m.group(1), int(m.group(2))


# --------------------------------------------------------------------------
# 结果文件
# --------------------------------------------------------------------------

class Record:
    def __init__(self, data: dict, line: int, path: str, item: Optional[Item] = None):
        self.data = data
        self.line = line
        self.path = path
        self.item = item

    @property
    def where(self) -> str:
        return "%s:%d" % (os.path.basename(self.path), self.line)

    def text(self, field: str) -> str:
        value = self.data.get(field)
        return value if isinstance(value, str) else ""

    def optional_text(self, field: str) -> Optional[str]:
        value = self.data.get(field)
        if value is None:
            return None
        return value if isinstance(value, str) else str(value)

    def number(self, field: str) -> Optional[float]:
        value = self.data.get(field)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return None
        if isinstance(value, float) and (math.isnan(value) or math.isinf(value)):
            return None
        return float(value)


def load_results(path: str, by_id: Dict[str, Item]) -> Tuple[List[Record], List[str], List[str]]:
    """返回 (记录, 错误, 警告)。错误逐条列出，不抛异常，由调用方决定是否中止。"""
    errors: List[str] = []
    warnings: List[str] = []
    records: List[Record] = []

    if not os.path.isfile(path):
        return [], ["结果文件不存在：%s" % path], warnings
    try:
        with open(path, "r", encoding="utf-8-sig") as fh:
            lines = fh.read().splitlines()
    except UnicodeDecodeError as exc:
        return [], ["%s 不是 UTF-8 文本（%s）；请确认没有存成 GBK/二进制" % (path, exc)], warnings

    seen: Dict[str, int] = {}
    for idx, raw in enumerate(lines, start=1):
        if not raw.strip():
            continue
        try:
            data = json.loads(raw)
        except ValueError as exc:
            errors.append("%s:%d 不是合法 JSON：%s" % (os.path.basename(path), idx, exc))
            continue
        if not isinstance(data, dict):
            errors.append("%s:%d 应为 JSON 对象（一行一条记录），实际是 %s"
                          % (os.path.basename(path), idx, type(data).__name__))
            continue

        rid = data.get("id")
        if not isinstance(rid, str) or not rid.strip():
            errors.append("%s:%d 缺少必填字段 id（字符串）" % (os.path.basename(path), idx))
            continue
        rid = rid.strip()
        item = by_id.get(rid)
        if item is None:
            errors.append("%s:%d 的 id %r 不在题库里（题库 id 见 docs/eval/dataset）"
                          % (os.path.basename(path), idx, rid))
            continue
        if rid in seen:
            errors.append("%s:%d 的 id %r 重复（第一次出现在第 %d 行）"
                          % (os.path.basename(path), idx, rid, seen[rid]))
            continue
        seen[rid] = idx

        category = data.get("category")
        if isinstance(category, str) and category.strip():
            cat = category.strip()
            if cat not in (item.kind, item.text("category")):
                errors.append("%s:%d 的 category %r 与题库不符（应为 %r 或 %r）"
                              % (os.path.basename(path), idx, cat, item.kind, item.text("category")))
                continue

        bad = False
        for field in REQUIRED_RESULT_FIELDS[item.kind]:
            if field not in data:
                errors.append("%s:%d（id=%s）缺少必填字段 %s" % (os.path.basename(path), idx, rid, field))
                bad = True
            elif not isinstance(data[field], str):
                errors.append("%s:%d（id=%s）字段 %s 应为字符串，实际是 %s"
                              % (os.path.basename(path), idx, rid, field, type(data[field]).__name__))
                bad = True
        for field in LATENCY_FIELDS + TOKEN_FIELDS:
            if field not in data:
                continue
            value = data[field]
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                warnings.append("%s:%d（id=%s）字段 %s 不是数字，已忽略"
                                % (os.path.basename(path), idx, rid, field))
        if "humanRating" in data:
            value = data["humanRating"]
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                warnings.append("%s:%d（id=%s）字段 humanRating 不是数字（应为 0–5 的分数），已忽略"
                                % (os.path.basename(path), idx, rid))
        if bad:
            continue

        record = Record(data, idx, path, item)
        records.append(record)

    return records, errors, warnings


# --------------------------------------------------------------------------
# 评分
# --------------------------------------------------------------------------

class Scored:
    def __init__(self, item: Item, record: Record):
        self.item = item
        self.record = record
        self.components: List[Tuple[str, str, Optional[float], float]] = []  # key, label, value, weight
        self.metrics: Dict[str, str] = {}
        self.flags: List[str] = []
        self.details: Dict[str, str] = {}

    def add(self, key: str, label: str, value: Optional[float], weight: float) -> None:
        if value is None:
            return
        self.components.append((key, label, max(0.0, min(1.0, value)), weight))

    def flag(self, text: str) -> None:
        if text not in self.flags:
            self.flags.append(text)

    @property
    def score(self) -> Optional[float]:
        usable = [c for c in self.components if c[2] is not None]
        if not usable:
            return None
        total_w = sum(c[3] for c in usable)
        if total_w <= 0:
            return None
        return 100.0 * sum(c[2] * c[3] for c in usable) / total_w

    def worst(self) -> Tuple[str, float]:
        """失分最多的那一项：(label, 损失=权重×(1-值))。"""
        best = ("—", -1.0)
        for _key, label, value, weight in self.components:
            if value is None:
                continue
            loss = weight * (1.0 - value)
            if loss > best[1]:
                best = (label, loss)
        return best

    def component(self, key: str) -> Optional[float]:
        for k, _label, value, _w in self.components:
            if k == key:
                return value
        return None


def score_dictation(item: Item, record: Record, opts) -> Scored:
    s = Scored(item, record)
    final = record.text("finalText")
    raw = record.optional_text("rawTranscript")
    verbatim = item.multiline("verbatim_reference")
    polished = item.multiline("polished_reference")
    target = polished or verbatim
    ref_for_score = target if opts.score_reference == "target" else verbatim

    ref_units = unit_tokens(prep(ref_for_score, opts))
    final_units = unit_tokens(prep(final, opts))
    err = error_rate(ref_units, final_units)
    err_verbatim = error_rate(unit_tokens(prep(verbatim, opts)), final_units)
    cer = error_rate(content_chars(prep(ref_for_score, opts)), content_chars(prep(final, opts)))
    raw_err = None
    if raw is not None:
        raw_err = error_rate(ref_units, unit_tokens(prep(raw, opts)))

    keep = keep_check(item.tokens.get("must_keep", []), final)

    s.add("acc", "目标文本错误率", 1.0 - err, 0.6)
    s.add("keep", "数字/术语保留", keep.ratio, 0.4)

    if not final.strip():
        s.flag("输出为空")
    if keep.missing:
        s.flag("丢失数字/术语：%s" % "、".join(keep.missing))
    ref_len = len(content_chars(ref_for_score))
    out_len = len(content_chars(final))
    if ref_len:
        ratio = out_len / float(ref_len)
        if ratio < 0.5:
            s.flag("输出明显变短（%.2f 倍），可能漏内容" % ratio)
        elif ratio > 1.8:
            s.flag("输出明显变长（%.2f 倍），可能加了原文没有的内容" % ratio)
    missing_numbers = auto_number_check(ref_for_score, final)
    if missing_numbers:
        s.flag("数字自动核对未命中（仅提示）：%s" % "、".join(missing_numbers))
    if polished and opts.score_reference == "verbatim":
        s.flag("本题有 polished_reference，但当前按逐字口径评分")

    s.metrics = {
        "score": fmt_score(s.score),
        "err": fmt_pct(err),
        "err_verbatim": fmt_pct(err_verbatim),
        "cer": fmt_pct(cer),
        "raw_err": fmt_pct(raw_err),
        "mode": unit_mode(ref_units),
        "keep": ("%d/%d" % (keep.hits, keep.total)) if keep.total else "—",
        "missing": "、".join(keep.missing) if keep.missing else "",
        "flags": "；".join(s.flags),
    }
    s.details["ref_used"] = "polished_reference" if (polished and opts.score_reference == "target") else "verbatim_reference"
    return s


def score_translate(item: Item, record: Record, opts) -> Scored:
    s = Scored(item, record)
    final = record.text("finalText")
    direction = item.text("direction")
    ref = item.multiline("reference_translation")
    tokens = item.tokens.get("must_keep", [])

    keep = keep_check(tokens, final)
    ref_len = len(content_chars(ref))
    out_len = len(content_chars(final))
    ratio = (out_len / float(ref_len)) if ref_len else None
    len_score = band_score(ratio)
    overlap = bigram_overlap(ref, final)

    is_untranslated = untranslated(direction, final)
    refusal = has_refusal(final)

    s.add("keep", "数字/专名保留", keep.ratio, 0.6)
    s.add("len", "长度比", len_score, 0.4)
    if is_untranslated:
        s.flag("疑似未翻译（目标语言字符占比过低）")
    if refusal:
        s.flag("疑似拒答/要原文")
    if is_untranslated or refusal:
        s.components = [(k, label, 0.0, w) for (k, label, _v, w) in s.components]

    if keep.missing:
        s.flag("丢失数字/专名：%s" % "、".join(keep.missing))
    if ratio is not None:
        if ratio < LEN_BAND[0]:
            s.flag("长度比 %.2f 偏短，疑似漏译" % ratio)
        elif ratio > LEN_BAND[1]:
            s.flag("长度比 %.2f 偏长，疑似扩写/瞎编" % ratio)
    missing_numbers = auto_number_check(ref, final)
    if missing_numbers:
        s.flag("数字自动核对未命中（仅提示，可能是单位换算）：%s" % "、".join(missing_numbers))
    if not final.strip():
        s.flag("输出为空")

    s.metrics = {
        "score": fmt_score(s.score),
        "keep": ("%d/%d" % (keep.hits, keep.total)) if keep.total else "—",
        "missing": "、".join(keep.missing) if keep.missing else "",
        "ratio": fmt_num(ratio),
        "len_score": fmt_pct(len_score),
        "overlap": fmt_pct(overlap),
        "flags": "；".join(s.flags),
    }
    return s


def score_ocr(item: Item, record: Record, opts) -> Scored:
    s = Scored(item, record)
    ocr = record.text("ocrText")
    final = record.text("finalText")
    direction = item.text("direction")
    expected_ocr = item.multiline("expected_ocr")
    expected_trans = item.multiline("expected_translation")
    tokens = item.tokens.get("must_keep", [])

    has_ocr = bool(ocr.strip())
    if has_ocr:
        ocr_err = error_rate(unit_tokens(prep(expected_ocr, opts)), unit_tokens(prep(ocr, opts)))
        ocr_keep = keep_check(tokens, ocr)
        s.add("ocr_acc", "OCR 错误率", 1.0 - ocr_err, 0.45)
        s.add("ocr_keep", "OCR 数字/专名保留", ocr_keep.ratio, 0.2)
        if ocr_keep.missing:
            s.flag("OCR 丢失：%s" % "、".join(ocr_keep.missing))
    else:
        ocr_err = None
        ocr_keep = None
        s.flag("ocrText 为空：OCR 子项不计分，只评译文")

    trans_keep = None
    ratio = None
    len_score = None
    if direction == "none":
        if has_ocr and norm_match(final) != norm_match(ocr):
            s.flag("direction=none 期望不翻译，但 finalText 与 ocrText 不一致（需人工判断）")
    else:
        trans_keep = keep_check(tokens, final)
        ref_len = len(content_chars(expected_trans))
        out_len = len(content_chars(final))
        ratio = (out_len / float(ref_len)) if ref_len else None
        len_score = band_score(ratio)
        s.add("trans_keep", "译文数字/专名保留", trans_keep.ratio, 0.25)
        s.add("trans_len", "译文长度比", len_score, 0.1)
        if trans_keep.missing:
            s.flag("译文丢失：%s" % "、".join(trans_keep.missing))
        if untranslated(direction, final):
            s.flag("译文疑似未翻译")
            s.components = [
                (k, label, 0.0 if k in ("trans_keep", "trans_len") else v, w)
                for (k, label, v, w) in s.components
            ]
        if has_refusal(final):
            s.flag("译文疑似拒答/要原文")
        if ratio is not None:
            if ratio < LEN_BAND[0]:
                s.flag("译文长度比 %.2f 偏短，疑似漏译" % ratio)
            elif ratio > LEN_BAND[1]:
                s.flag("译文长度比 %.2f 偏长，疑似扩写" % ratio)
        missing_numbers = auto_number_check(expected_trans, final)
        if missing_numbers:
            s.flag("译文数字自动核对未命中（仅提示）：%s" % "、".join(missing_numbers))

    if not final.strip():
        s.flag("输出为空")

    s.metrics = {
        "score": fmt_score(s.score),
        "ocr_err": fmt_pct(ocr_err),
        "ocr_keep": ("%d/%d" % (ocr_keep.hits, ocr_keep.total)) if (ocr_keep and ocr_keep.total) else "—",
        "trans_keep": ("%d/%d" % (trans_keep.hits, trans_keep.total)) if (trans_keep and trans_keep.total) else "—",
        "ratio": fmt_num(ratio),
        "flags": "；".join(s.flags),
    }
    return s


def count_bullets(text: str) -> int:
    lines = [ln for ln in text.splitlines() if ln.strip()]
    line_bullets = sum(
        1 for ln in lines if re.match(r"^\s*(?:\d+[.)、]|[-*•·])\s*\S", ln)
    )
    if line_bullets:
        return line_bullets
    # 没有换行时退而数行内编号
    return len(re.findall(r"(?:^|\s)\d+[.)、]\s*\S", text))


def count_sentences(text: str) -> int:
    parts = re.split(r"[。！？!?；;\n]+|\.(?=\s|$)", text)
    return len([p for p in parts if p.strip()])


def check_rules(item: Item, text: str) -> Tuple[Optional[float], List[str]]:
    """length_rule / format_rule：返回 (通过比例, 未通过的说明)。"""
    checks: List[Tuple[str, bool]] = []
    for field in ("length_rule", "format_rule"):
        rule = item.text(field)
        if not rule:
            continue
        parsed = _parse_rule(rule)
        if not parsed:
            continue
        name, value = parsed
        if name == "max":
            n = len(content_chars(text))
            checks.append(("内容字符数 %d ≤ %d" % (n, value), n <= value))
        elif name == "min":
            n = len(content_chars(text))
            checks.append(("内容字符数 %d ≥ %d" % (n, value), n >= value))
        elif name == "bullets":
            n = count_bullets(text)
            checks.append(("条目数 %d ≥ %d" % (n, value), n >= value))
        elif name == "max_sentences":
            n = count_sentences(text)
            checks.append(("句数 %d ≤ %d" % (n, value), n <= value))
    if not checks:
        return None, []
    failed = [label for label, ok in checks if not ok]
    passed = sum(1 for _label, ok in checks if ok) / float(len(checks))
    return passed, failed


def score_followup(item: Item, record: Record, opts) -> Scored:
    s = Scored(item, record)
    answer = record.text("finalText")
    ctx = keep_check(item.tokens.get("context_keywords", []), answer)
    points = keep_check(item.tokens.get("point_keywords", []), answer)

    # 上下文只做二值粗判：回答里出现任意一个原文关键词，就算“没跑题”。
    # 命中比例仍然显示在表里，但回复类答案天然不会复述原文，按比例扣分不公平。
    ctx_ok = None if not ctx.total else (1.0 if ctx.hits >= 1 else 0.0)
    s.add("ctx", "上下文命中", ctx_ok, 0.3)
    s.add("points", "要点覆盖", points.ratio, 0.4)

    wb_expected = item.text("writeback_expected").lower() == "yes"
    wb_ratio = None
    wb_ok = None
    wb_source = "finalText"
    if wb_expected:
        wb_text = record.optional_text("writebackText")
        if wb_text is not None and wb_text.strip():
            wb_source = "writebackText"
        else:
            wb_text = answer
        wb = keep_check(item.tokens.get("writeback_keywords", []), wb_text)
        wb_ratio = wb.ratio
        refusal = has_refusal(wb_text)
        wb_ok = 1.0 if (wb_ratio is not None and wb_ratio >= 0.6 and not refusal) else 0.0
        s.add("writeback", "可写回文本", wb_ok, 0.2)
        if wb_ok == 0.0:
            if refusal:
                s.flag("疑似拒答，没有给出可写回文本")
            elif wb.missing:
                s.flag("可写回文本缺少：%s" % "、".join(wb.missing))
            else:
                s.flag("没有识别出可写回文本")

    rules_value, rules_failed = check_rules(item, answer)
    if rules_value is not None:
        s.add("rules", "长度/格式约束", rules_value, 0.1)
        for label in rules_failed:
            s.flag("未满足约束：%s" % label)

    if ctx.total and ctx.hits == 0:
        s.flag("回答里没有出现任何原文关键词（可能答非所问，也可能只是没复述原文）")
    if points.missing:
        s.flag("缺少要点：%s" % "、".join(points.missing))
    if not answer.strip():
        s.flag("输出为空")

    s.metrics = {
        "score": fmt_score(s.score),
        "ctx": ("%d/%d" % (ctx.hits, ctx.total)) if ctx.total else "—",
        "points": ("%d/%d" % (points.hits, points.total)) if points.total else "—",
        "writeback": ("是" if wb_ok == 1.0 else ("否" if wb_ok == 0.0 else "—")),
        "wb_source": wb_source if wb_expected else "—",
        "rules": fmt_pct(rules_value),
        "flags": "；".join(s.flags),
    }
    return s


SCORERS = {
    "dictation": score_dictation,
    "translate": score_translate,
    "ocr": score_ocr,
    "followup": score_followup,
}


# --------------------------------------------------------------------------
# 汇总与报告
# --------------------------------------------------------------------------

def summarize(scored: List[Scored], items: List[Item]) -> Dict[str, dict]:
    out: Dict[str, dict] = {}
    for kind in KINDS:
        total = len([i for i in items if i.kind == kind])
        rows = [s for s in scored if s.item.kind == kind and s.score is not None]
        out[kind] = {"total": total, "scored": len(rows), "rows": rows}
    return out


def kind_key_metrics(kind: str, rows: List[Scored]) -> str:
    if not rows:
        return "无数据"
    def avg(getter):
        vals = [v for v in (getter(r) for r in rows) if v is not None]
        return (sum(vals) / len(vals)) if vals else None

    def inv(value):
        return None if value is None else 1.0 - value

    if kind == "dictation":
        errs = avg(lambda r: inv(r.component("acc")))
        keeps = avg(lambda r: r.component("keep"))
        return "目标错误率 %s / 数字术语保留 %s" % (fmt_pct(errs), fmt_pct(keeps))
    if kind == "translate":
        keeps = avg(lambda r: r.component("keep"))
        ratios = []
        for r in rows:
            try:
                ratios.append(float(r.metrics["ratio"]))
            except (TypeError, ValueError):
                pass
        flagged = len([r for r in rows if r.flags])
        return "数字专名保留 %s / 长度比中位 %s / 有标记 %d 条" % (
            fmt_pct(keeps), fmt_num(percentile(ratios, 50)) if ratios else "—", flagged)
    if kind == "ocr":
        errs = avg(lambda r: inv(r.component("ocr_acc")))
        keeps = avg(lambda r: r.component("trans_keep"))
        return "OCR 错误率 %s / 译文保留 %s" % (fmt_pct(errs), fmt_pct(keeps))
    pts = avg(lambda r: r.component("points"))
    wb = [r.component("writeback") for r in rows if r.component("writeback") is not None]
    ctx_vals = [r.component("ctx") for r in rows if r.component("ctx") is not None]
    ctx_txt = ("%d/%d" % (len([v for v in ctx_vals if v == 1.0]), len(ctx_vals))) if ctx_vals else "—"
    wb_txt = "—"
    if wb:
        wb_txt = "%d/%d" % (len([v for v in wb if v == 1.0]), len(wb))
    return "未跑题 %s / 要点覆盖 %s / 可写回 %s" % (ctx_txt, fmt_pct(pts), wb_txt)


def collect_diagnostics(records: List[Record]) -> List[str]:
    lines: List[str] = []
    for field in DIAG_FIELDS:
        counts: Dict[str, int] = {}
        for r in records:
            if field not in r.data:
                continue
            value = r.data[field]
            key = json.dumps(value, ensure_ascii=False) if not isinstance(value, str) else value
            counts[key] = counts.get(key, 0) + 1
        if counts:
            parts = ["%s×%d" % (k, v) for k, v in sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))]
            lines.append("- `%s`：%s" % (field, "、".join(parts)))

    for field in LATENCY_FIELDS:
        vals = [v for v in (r.number(field) for r in records) if v is not None]
        if vals:
            lines.append("- `%s`（秒）：P50 %s / P95 %s / 最大 %s（%d 条）" % (
                field, fmt_num(percentile(vals, 50)), fmt_num(percentile(vals, 95)),
                fmt_num(max(vals)), len(vals)))
    token_parts = []
    for field in TOKEN_FIELDS:
        vals = [v for v in (r.number(field) for r in records) if v is not None]
        if vals:
            token_parts.append("%s %d" % (field, int(sum(vals))))
    if token_parts:
        lines.append("- token 合计：" + " / ".join(token_parts))

    guard = 0
    for r in records:
        for field in ("rawGuardViolations", "finalGuardViolations"):
            value = r.data.get(field)
            if isinstance(value, list) and value:
                guard += 1
    if guard:
        lines.append("- 触发保真校验（raw/finalGuardViolations 非空）的记录：%d 条" % guard)
    return lines


def collect_human(records: List[Record]) -> Tuple[Optional[float], List[str]]:
    ratings = []
    rows = []
    for r in records:
        value = r.data.get("humanRating")
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            continue
        ratings.append(float(value))
        note = r.optional_text("humanNotes") or ""
        rows.append("- `%s`：%s%s" % (r.data.get("id"), fmt_num(float(value), 1),
                                     ("　备注：" + note) if note else ""))
    avg = (sum(ratings) / len(ratings)) if ratings else None
    return avg, rows


def image_status(dataset_dir: str, item: Item) -> str:
    for ext in ("png", "jpg", "jpeg", "webp"):
        path = os.path.join(dataset_dir, "images", "%s.%s" % (item.id, ext))
        if os.path.isfile(path):
            return "已提供"
    return "需自制"


def render_system(label: str, scored: List[Scored], records: List[Record],
                  items: List[Item], dataset_dir: str, opts,
                  errors: List[str], warnings: List[str]) -> List[str]:
    out: List[str] = []
    summary = summarize(scored, items)

    out.append("## 汇总（%s）" % label)
    out.append("")
    out.append("| 类别 | 条目 | 覆盖 | 平均分 | 关键指标 |")
    out.append("|---|---:|---:|---:|---|")
    kind_avgs = []
    for kind in KINDS:
        info = summary[kind]
        rows = info["rows"]
        avg = (sum(r.score for r in rows) / len(rows)) if rows else None
        if avg is not None:
            kind_avgs.append(avg)
        out.append("| %s | %d | %d/%d | %s | %s |" % (
            KIND_LABEL[kind], info["total"], info["scored"], info["total"],
            fmt_score(avg), md_cell(kind_key_metrics(kind, rows))))
    total_items = len(items)
    scored_n = sum(info["scored"] for info in summary.values())
    overall = (sum(kind_avgs) / len(kind_avgs)) if len(kind_avgs) == len(KINDS) else None
    out.append("| **总分** | %d | %d/%d | %s | 四类平均分的算术平均，仅用于看趋势 |" % (
        total_items, scored_n, total_items, fmt_score(overall)))
    out.append("")

    missing_items = [i for i in items if i.id not in {s.item.id for s in scored}]
    if missing_items:
        out.append("未覆盖的条目（%d）：%s" % (
            len(missing_items), "、".join("`%s`" % i.id for i in missing_items)))
        out.append("")

    # 最差 5 条
    ranked = sorted([s for s in scored if s.score is not None], key=lambda s: (s.score, s.item.id))
    out.append("## 最差 5 条（%s）" % label)
    out.append("")
    if not ranked:
        out.append("没有可评分的条目。")
        out.append("")
    else:
        out.append("| 排名 | id | 类别 | 分数 | 主要失分项 | 标记 |")
        out.append("|---:|---|---|---:|---|---|")
        for idx, s in enumerate(ranked[:5], start=1):
            worst_label, _loss = s.worst()
            out.append("| %d | `%s` | %s | %s | %s | %s |" % (
                idx, s.item.id, KIND_LABEL[s.item.kind], fmt_score(s.score),
                md_cell(worst_label), md_cell("；".join(s.flags))))
        out.append("")

    # 明细
    for kind in KINDS:
        rows = [s for s in scored if s.item.kind == kind]
        out.append("## %s（%s）" % (HEADING_LABEL[kind], label))
        out.append("")
        if not rows:
            out.append("没有结果。")
            out.append("")
            continue
        if kind == "dictation":
            out.append("| id | 子类型 | 目标 App | 分数 | 目标错误率 | 逐字错误率 | 字符级 CER | 原始错误率 | 单位 | 数字术语保留 | 缺失 | 标记 |")
            out.append("|---|---|---|---:|---:|---:|---:|---:|---|---:|---|---|")
            for s in rows:
                m = s.metrics
                out.append("| `%s` | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                    s.item.id, md_cell(s.item.text("category")), md_cell(s.item.text("target_app")),
                    m["score"], m["err"], m["err_verbatim"], m["cer"], m["raw_err"], m["mode"],
                    m["keep"], md_cell(m["missing"]), md_cell(m["flags"])))
        elif kind == "translate":
            out.append("| id | 场景 | 方向 | 分数 | 数字专名保留 | 缺失 | 长度比 | 长度分 | 参考重合 | 标记 |")
            out.append("|---|---|---|---:|---:|---|---:|---:|---:|---|")
            for s in rows:
                m = s.metrics
                out.append("| `%s` | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                    s.item.id, md_cell(s.item.subtype()), md_cell(s.item.text("direction")),
                    m["score"], m["keep"], md_cell(m["missing"]), m["ratio"], m["len_score"],
                    m["overlap"], md_cell(m["flags"])))
        elif kind == "ocr":
            out.append("| id | 场景 | 方向 | 分数 | OCR 错误率 | OCR 保留 | 译文保留 | 译文长度比 | 图片 | 标记 |")
            out.append("|---|---|---|---:|---:|---:|---:|---:|---|---|")
            for s in rows:
                m = s.metrics
                out.append("| `%s` | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                    s.item.id, md_cell(s.item.subtype()), md_cell(s.item.text("direction")),
                    m["score"], m["ocr_err"], m["ocr_keep"], m["trans_keep"], m["ratio"],
                    image_status(dataset_dir, s.item), md_cell(m["flags"])))
        else:
            out.append("| id | 场景 | 分数 | 上下文命中 | 要点覆盖 | 可写回 | 判定来源 | 约束 | 标记 |")
            out.append("|---|---|---:|---:|---:|---|---|---:|---|")
            for s in rows:
                m = s.metrics
                out.append("| `%s` | %s | %s | %s | %s | %s | %s | %s | %s |" % (
                    s.item.id, md_cell(s.item.subtype()), m["score"], m["ctx"], m["points"],
                    m["writeback"], m["wb_source"], m["rules"], md_cell(m["flags"])))
        out.append("")

    diag = collect_diagnostics(records)
    if diag:
        out.append("## 运行诊断（%s，来自结果文件，不计入质量分）" % label)
        out.append("")
        out.extend(diag)
        out.append("")

    human_avg, human_rows = collect_human(records)
    if human_rows:
        out.append("## 人工评分（%s，不计入自动分）" % label)
        out.append("")
        out.append("平均人工分：%s（%d 条）" % (fmt_num(human_avg, 2), len(human_rows)))
        out.append("")
        out.extend(human_rows)
        out.append("")

    if warnings:
        out.append("## 警告（%s）" % label)
        out.append("")
        for w in warnings:
            out.append("- %s" % w)
        out.append("")
    if errors:
        out.append("## 跳过的记录（%s）" % label)
        out.append("")
        for e in errors:
            out.append("- %s" % e)
        out.append("")
    return out


def render_report(systems: List[dict], items: List[Item], dataset_dir: str,
                  fingerprint: str, opts, dataset_warnings: List[str]) -> str:
    out: List[str] = []
    out.append("# KoK 双语评测报告（自动评分）")
    out.append("")

    if any(sysinfo["is_example"] for sysinfo in systems):
        out.append("> ⚠️ **示例数据**：本次结果文件标记为示例/虚构数据（`isExample=true` 或 system 含“示例”）。"
                   "下面的分数只用来演示脚本能跑通，**不得引用为真实评测结论，更不代表任何竞品的水平**。")
        out.append("")

    counts = {}
    for item in items:
        counts[item.kind] = counts.get(item.kind, 0) + 1
    out.append("- 生成时间：%s" % time.strftime("%Y-%m-%d %H:%M:%S"))
    out.append("- 题库：`%s`（指纹 `%s`，共 %d 条：%s）" % (
        dataset_dir, fingerprint, len(items),
        " / ".join("%s %d" % (KIND_LABEL[k], counts.get(k, 0)) for k in KINDS)))
    out.append("- 听写评分口径：`--score-reference %s`（%s）" % (
        opts.score_reference,
        "整理后参考优先，没有就用逐字参考" if opts.score_reference == "target" else "一律对照逐字参考"))
    out.append("- 大小写：%s" % ("已折叠（--fold-case）" if opts.fold_case else "不折叠（默认，代码标识符大小写算错）"))
    for sysinfo in systems:
        out.append("- 结果文件：`%s`（系统标记：%s）" % (sysinfo["path"], sysinfo["label"]))
    out.append("")

    if len(systems) > 1:
        out.append("## 横向对比")
        out.append("")
        out.append("| 系统 | %s | 总分 |" % " | ".join(KIND_LABEL[k] for k in KINDS))
        out.append("|---|---:|---:|---:|---:|---:|")
        for sysinfo in systems:
            summary = summarize(sysinfo["scored"], items)
            cells = []
            avgs = []
            for kind in KINDS:
                rows = summary[kind]["rows"]
                avg = (sum(r.score for r in rows) / len(rows)) if rows else None
                if avg is not None:
                    avgs.append(avg)
                cells.append(fmt_score(avg))
            overall = (sum(avgs) / len(avgs)) if len(avgs) == len(KINDS) else None
            out.append("| %s | %s | %s |" % (md_cell(sysinfo["label"]), " | ".join(cells), fmt_score(overall)))
        out.append("")
        out.append("> 对比只在**同一题库指纹**下有意义；请确认各系统覆盖的条目一致。")
        out.append("")

    for sysinfo in systems:
        out.extend(render_system(
            sysinfo["label"], sysinfo["scored"], sysinfo["records"], items, dataset_dir, opts,
            sysinfo["errors"], sysinfo["warnings"]))

    out.append("## 分数口径（自动部分）")
    out.append("")
    out.append("| 类别 | 条目分 = 100 × 加权平均 | 备注 |")
    out.append("|---|---|---|")
    out.append("| 听写 | 0.6 ×（1 − 目标文本错误率）+ 0.4 × 数字/术语保留率 | 没有 must_keep 的条目只算错误率 |")
    out.append("| 翻译 | 0.6 × 数字/专名保留率 + 0.4 × 长度分 | 疑似未翻译或拒答直接记 0 |")
    out.append("| 截图/OCR | 0.45 ×（1 − OCR 错误率）+ 0.2 × OCR 保留 + 0.25 × 译文保留 + 0.1 × 译文长度分 | "
               "ocrText 为空或 direction=none 时只算适用项并重新归一 |")
    out.append("| 追问 | 0.3 × 上下文未跑题 + 0.4 × 要点覆盖 + 0.2 × 可写回 + 0.1 × 长度/格式约束 | "
               "不适用的项不参与并重新归一 |")
    out.append("")
    out.append("- 错误率 = Levenshtein 距离 ÷ 参考长度，上限 100%（空输出按全错）；主指标切分为「汉字逐字 + 英文/数字整词」，"
               "字符级 CER 另列。")
    out.append("- 长度比 = 输出内容字符数 ÷ 参考译文内容字符数；%.1f–%.1f 之间满分，%.1f 以下或 %.1f 以上记 0。"
               % (LEN_BAND[0], LEN_BAND[1], LEN_ZERO[0], LEN_ZERO[1]))
    out.append("- must_keep / 关键词是子串匹配（忽略空白与大小写），命中任一替代写法即算保住。")
    out.append("")

    out.append("## 这份报告测不出什么")
    out.append("")
    out.append("- **真实插入/写回成功率**：脚本只看文本，不看文字有没有落到光标、有没有覆盖选区、⌘Z 能不能撤销。")
    out.append("- **语气是否得体**：邮件/聊天/代码场景的语气只能人工看；追问的“可写回”只做了关键词粗判。")
    out.append("- **延迟体感**：离线跑批的 `sttLatency`/`llmLatency` 是文件模式耗时，不等于实时听写的松手到落字；"
               "竞品要人工掐表填 `manualLatencySeconds`。")
    out.append("- **漏译/瞎编的语义判断**：长度比和关键词只能筛出明显异常，同义改写、事实替换仍需人工读。")
    out.append("- **OCR 版面**：脚本按纯文本顺序比对，不评价表格/分栏是否被还原成正确版面。")
    out.append("完整口径见 `docs/eval/README.md`。")
    out.append("")

    if dataset_warnings:
        out.append("## 题库警告")
        out.append("")
        for w in dataset_warnings:
            out.append("- %s" % w)
        out.append("")

    return "\n".join(out) + "\n"


# --------------------------------------------------------------------------
# 入口
# --------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="KoK 双语评测集评分脚本：读题库 + 结果 JSONL，输出 Markdown 报告。")
    parser.add_argument("--dataset", required=True, help="题库目录，例如 docs/eval/dataset")
    parser.add_argument("--results", required=True, nargs="+",
                        help="一份或多份结果 JSONL（多份时输出横向对比表）")
    parser.add_argument("--out", default="-", help="报告输出路径；省略或 - 表示写到标准输出")
    parser.add_argument("--score-reference", choices=("target", "verbatim"), default="target",
                        help="听写评分参考：target=整理后参考优先（默认），verbatim=一律逐字参考")
    parser.add_argument("--fold-case", action="store_true",
                        help="比较时折叠英文大小写（默认不折叠，代码标识符大小写算错）")
    parser.add_argument("--system", default=None,
                        help="覆盖结果文件里的 system 名称（只能用于单份结果文件）")
    parser.add_argument("--skip-bad", action="store_true",
                        help="结果文件有错误时跳过坏行继续评分（默认遇到错误直接中止并列出全部问题）")
    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_parser()
    opts = parser.parse_args(argv)

    if opts.system and len(opts.results) > 1:
        print("错误：--system 只能配合单份结果文件使用（多份时请在 JSONL 里写 system 字段）", file=sys.stderr)
        return 2

    try:
        items, by_id, fingerprint, dataset_warnings = load_dataset(opts.dataset)
    except Fatal as exc:
        print("题库错误：%s" % exc.args[0], file=sys.stderr)
        return exc.args[1] if len(exc.args) > 1 else 2

    systems = []
    all_errors = []
    for path in opts.results:
        records, errors, warnings = load_results(path, by_id)
        if errors:
            all_errors.append((path, errors))
        label = opts.system
        if not label:
            labels = []
            for r in records:
                value = r.data.get("system")
                if isinstance(value, str) and value.strip() and value.strip() not in labels:
                    labels.append(value.strip())
            if len(labels) > 1:
                warnings.append("结果文件里出现了多个 system 值：%s；报告统一用第一个" % "、".join(labels))
            label = labels[0] if labels else os.path.splitext(os.path.basename(path))[0]
        is_example = False
        for r in records:
            if r.data.get("isExample") is True:
                is_example = True
                break
            value = r.data.get("system")
            if isinstance(value, str) and ("示例" in value or "example" in value.lower()):
                is_example = True
                break
        scored = []
        for record in records:
            item = record.item
            if item is None:
                continue
            scorer = SCORERS[item.kind]
            scored.append(scorer(item, record, opts))
        systems.append({
            "path": path,
            "label": label,
            "records": records,
            "scored": scored,
            "errors": errors if opts.skip_bad else [],
            "warnings": warnings,
            "is_example": is_example,
        })

    if all_errors and not opts.skip_bad:
        print("结果文件有 %d 处问题，已中止（加 --skip-bad 可以跳过坏行继续评分）：" %
              sum(len(e) for _p, e in all_errors), file=sys.stderr)
        for path, errors in all_errors:
            print("  %s：" % path, file=sys.stderr)
            for err in errors:
                print("    - %s" % err, file=sys.stderr)
        return 3

    scored_total = sum(len([s for s in sysinfo["scored"] if s.score is not None]) for sysinfo in systems)
    if scored_total == 0:
        print("没有任何可评分的条目：结果文件里没有与题库匹配的记录。", file=sys.stderr)
        for path, errors in all_errors:
            for err in errors:
                print("    - %s" % err, file=sys.stderr)
        return 4

    report = render_report(systems, items, opts.dataset, fingerprint, opts, dataset_warnings)

    if opts.out in ("-", ""):
        sys.stdout.write(report)
    else:
        out_dir = os.path.dirname(os.path.abspath(opts.out))
        if out_dir and not os.path.isdir(out_dir):
            os.makedirs(out_dir, exist_ok=True)
        with open(opts.out, "w", encoding="utf-8") as fh:
            fh.write(report)
        print("报告已写入：%s（%d 条评分）" % (opts.out, scored_total), file=sys.stderr)

    for path, errors in all_errors:
        for err in errors:
            print("警告：已跳过 %s" % err, file=sys.stderr)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Fatal as exc:
        print("错误：%s" % exc.args[0], file=sys.stderr)
        sys.exit(exc.args[1] if len(exc.args) > 1 else 2)
    except KeyboardInterrupt:
        sys.exit(130)
