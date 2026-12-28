#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""score.py 的离线回归校验。

只验证「评分器对现有虚构示例的输出没有意外变化」，不是产品质量分数。
只用标准库；只把活动题库的 4 个 CSV 和 docs/eval/results/example.jsonl
复制到临时目录，在临时目录中以 `python -I -S` 运行 score.py。
不读取用户目录、真实评测结果或图片，不调用线上服务。常规校验不写入仓库中的
输入和报告文件；只有 --update-baseline 会更新两个基线文件，且不会修改输入文件。

用法：
    python3 scripts/eval/score_regression.py
    python3 scripts/eval/score_regression.py --update-baseline

退出码：0 通过；1 基线、输出或错误路径校验失败。
"""

import argparse
import difflib
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
SCORER = REPO_ROOT / "scripts" / "eval" / "score.py"
DATASET_DIR = REPO_ROOT / "docs" / "eval" / "dataset"
EXAMPLE_RESULTS = REPO_ROOT / "docs" / "eval" / "results" / "example.jsonl"
BASELINE_JSON = REPO_ROOT / "docs" / "eval" / "results" / "score-regression-baseline.json"
GOLDEN_REPORT = REPO_ROOT / "docs" / "eval" / "results" / "score-regression-example-report.md"

DATASET_FILES = ("dictation.csv", "translation.csv", "ocr.csv", "followup.csv")
SCHEMA = "kok-offline-scorer-regression-v1"
CATEGORY_LABELS = ("听写", "翻译", "截图/OCR", "追问")
TIMESTAMP_RE = re.compile(r"^- 生成时间：.*$", re.MULTILINE)
TIMESTAMP_PLACEHOLDER = "- 生成时间：<GENERATED_AT>"
EXAMPLE_WARNING = "不得引用为真实评测结论"


class CheckError(Exception):
    """校验失败，带可读的定位信息。"""


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for block in iter(lambda: fh.read(65536), b""):
            digest.update(block)
    return digest.hexdigest()


def sha256_text(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def read_example_records():
    """读取虚构示例并确认它没有被替换成真实结果。"""
    if not EXAMPLE_RESULTS.is_file():
        raise CheckError("缺少虚构示例：%s" % EXAMPLE_RESULTS.relative_to(REPO_ROOT))
    records = []
    text = EXAMPLE_RESULTS.read_text(encoding="utf-8-sig")
    for line_no, raw in enumerate(text.splitlines(), start=1):
        if not raw.strip():
            continue
        try:
            record = json.loads(raw)
        except ValueError as exc:
            raise CheckError("example.jsonl 第 %d 行不是合法 JSON：%s" % (line_no, exc))
        if not isinstance(record, dict):
            raise CheckError("example.jsonl 第 %d 行应为 JSON 对象" % line_no)
        records.append(record)
    if not records:
        raise CheckError("example.jsonl 没有记录")
    bad = [
        str(r.get("id", "?"))
        for r in records
        if r.get("isExample") is not True
        or not isinstance(r.get("system"), str)
        or "示例" not in r["system"]
    ]
    if bad:
        raise CheckError(
            "回归基线只允许使用虚构示例；这些记录缺少 isExample=true 或 system 含“示例”：%s"
            % "、".join(bad[:5])
        )
    return records


def input_manifest(records):
    """锁定实际参与回归的输入；不包含图片、音频或真实结果。"""
    manifest = {}
    for name in DATASET_FILES:
        path = DATASET_DIR / name
        if not path.is_file():
            raise CheckError("缺少活动题库文件：%s" % path.relative_to(REPO_ROOT))
        manifest["docs/eval/dataset/%s" % name] = {
            "sha256": sha256_file(path),
            "bytes": path.stat().st_size,
        }
    manifest["docs/eval/results/example.jsonl"] = {
        "sha256": sha256_file(EXAMPLE_RESULTS),
        "bytes": EXAMPLE_RESULTS.stat().st_size,
        "records": len(records),
        "all_records_isExample": True,
    }
    return manifest


def prepare_workspace(workspace):
    """只复制评分所需的 4 个 CSV 和虚构示例。"""
    dataset = workspace / "dataset"
    dataset.mkdir()
    for name in DATASET_FILES:
        shutil.copyfile(str(DATASET_DIR / name), str(dataset / name))
    shutil.copyfile(str(EXAMPLE_RESULTS), str(workspace / "example.jsonl"))


def run_score(workspace, results_name, extra_args=(), out_name="report.md"):
    cmd = [
        sys.executable, "-I", "-S", str(SCORER),
        "--dataset", "dataset",
        "--results", results_name,
        "--out", out_name,
    ]
    cmd.extend(extra_args)
    try:
        return subprocess.run(
            cmd,
            cwd=str(workspace),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=120,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise CheckError("score.py 运行超过 120 秒")


def canonicalize_report(text):
    """固定报告里唯一已知的时间变量；其它内容必须原样比较。"""
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    matches = TIMESTAMP_RE.findall(text)
    if len(matches) != 1:
        raise CheckError("报告中应有且仅有一行“生成时间”，实际找到 %d 行" % len(matches))
    text = TIMESTAMP_RE.sub(TIMESTAMP_PLACEHOLDER, text, count=1)
    if not text.endswith("\n"):
        text += "\n"
    return text


def run_example(parent_dir, name):
    workspace = parent_dir / name
    workspace.mkdir()
    prepare_workspace(workspace)
    proc = run_score(workspace, "example.jsonl")
    if proc.returncode != 0:
        raise CheckError(
            "示例评分以退出码 %d 结束：%s" % (proc.returncode, (proc.stderr or proc.stdout).strip())
        )
    report_path = workspace / "report.md"
    if not report_path.is_file():
        raise CheckError("score.py 退出码为 0，但没有写出报告文件")
    return canonicalize_report(report_path.read_text(encoding="utf-8"))


def extract_profile(report):
    """从规范化报告中提取需要锁定的稳定字段。"""
    profile = {"example_warning": EXAMPLE_WARNING in report}

    match = re.search(
        r"^- 题库：`[^`]+`（指纹 `([^`]+)`，共 (\d+) 条：", report, re.MULTILINE)
    if not match:
        raise CheckError("报告缺少题库指纹/条数行")
    profile["fingerprint"] = match.group(1)
    profile["total_items"] = int(match.group(2))

    match = re.search(
        r"^- 结果文件：`[^`]+`（系统标记：(.+)）$", report, re.MULTILINE
    )
    if not match:
        raise CheckError("报告缺少系统标记行")
    profile["system_label"] = match.group(1)

    categories = {}
    for label in CATEGORY_LABELS:
        match = re.search(
            r"^\| %s \| (\d+) \| (\d+)/(\d+) \| ([^|]+?) \|" % re.escape(label),
            report,
            re.MULTILINE,
        )
        if not match:
            raise CheckError("汇总表缺少类别：%s" % label)
        categories[label] = {
            "items": int(match.group(1)),
            "scored_items": int(match.group(2)),
            "average": match.group(4).strip(),
        }
    profile["categories"] = categories

    match = re.search(
        r"^\| \*\*总分\*\* \| (\d+) \| (\d+)/(\d+) \| ([^|]+?) \|", report, re.MULTILINE
    )
    if not match:
        raise CheckError("汇总表缺少总分")
    profile["total_items_in_summary"] = int(match.group(1))
    profile["scored_items"] = int(match.group(2))
    profile["total_score"] = match.group(4).strip()

    profile["canonical_report_sha256"] = sha256_text(report)
    return profile


def run_error_paths(parent_dir):
    """错误输入应失败，不能被当成一份“满分/零分基线”。"""
    workspace = parent_dir / "error-path"
    workspace.mkdir()
    prepare_workspace(workspace)
    (workspace / "unknown-id.jsonl").write_text(
        json.dumps({"id": "NOT_IN_DATASET", "finalText": "x"}, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    default = run_score(workspace, "unknown-id.jsonl", out_name="bad-report.md")
    skip_bad = run_score(
        workspace, "unknown-id.jsonl", extra_args=("--skip-bad",), out_name="bad-report.md"
    )
    return {
        "unknown_id_default_exit": default.returncode,
        "unknown_id_skip_bad_no_scoreable_exit": skip_bad.returncode,
    }


def compare_manifest(actual, expected):
    if actual == expected:
        return
    keys = sorted(set(actual) | set(expected))
    details = []
    for key in keys:
        if actual.get(key) != expected.get(key):
            details.append("%s（实际 %s，基线 %s）" % (
                key, actual.get(key), expected.get(key)))
    raise CheckError("输入文件与基线不一致：\n  - " + "\n  - ".join(details))


def show_diff(expected, actual):
    diff = list(difflib.unified_diff(
        expected.splitlines(), actual.splitlines(),
        fromfile=GOLDEN_REPORT.name, tofile="当前输出", lineterm="",
    ))
    if len(diff) > 80:
        diff = diff[:80] + ["...（差异过长，已截断）"]
    return "\n".join(diff)


def write_baseline(parent_dir):
    parent_dir.mkdir(parents=True, exist_ok=True)
    records = read_example_records()
    manifest = input_manifest(records)
    report = run_example(parent_dir, "update")
    profile = extract_profile(report)
    if not profile["example_warning"]:
        raise CheckError("虚构示例的报告缺少“不得引用为真实评测结论”警告，拒绝建立基线")
    error_paths = run_error_paths(parent_dir)

    baseline = {
        "schema": SCHEMA,
        "description": (
            "只用虚构示例验证 scripts/eval/score.py 的可复现性；"
            "其中的分数不是 KoK 或任何产品的质量分数。"
        ),
        "is_product_quality_score": False,
        "uses_only_fictional_example": True,
        "scorer": "scripts/eval/score.py",
        "dataset": "docs/eval/dataset",
        "example_results": "docs/eval/results/example.jsonl",
        "golden_report": "docs/eval/results/score-regression-example-report.md",
        "inputs": manifest,
        "run": {
            "python": "-I -S",
            "args": ["--dataset", "dataset", "--results", "example.jsonl", "--out", "report.md"],
            "normalization": "仅将唯一的“- 生成时间：…”行替换为占位符；其余报告文本逐字节比较。",
        },
        "expected": profile,
        "error_paths": error_paths,
    }

    with GOLDEN_REPORT.open("w", encoding="utf-8", newline="\n") as fh:
        fh.write(report)
    with BASELINE_JSON.open("w", encoding="utf-8", newline="\n") as fh:
        json.dump(baseline, fh, ensure_ascii=False, indent=2, sort_keys=True)
        fh.write("\n")


def verify(parent_dir):
    parent_dir.mkdir(parents=True, exist_ok=True)
    if not BASELINE_JSON.is_file() or not GOLDEN_REPORT.is_file():
        raise CheckError("缺少基线文件；请先运行 --update-baseline")
    try:
        baseline = json.loads(BASELINE_JSON.read_text(encoding="utf-8"))
    except ValueError as exc:
        raise CheckError("基线 JSON 无法解析：%s" % exc)
    if baseline.get("schema") != SCHEMA:
        raise CheckError("未知的基线 schema：%r" % baseline.get("schema"))
    if baseline.get("is_product_quality_score") is not False:
        raise CheckError("基线没有声明 is_product_quality_score=false，拒绝执行")
    if baseline.get("uses_only_fictional_example") is not True:
        raise CheckError("基线没有声明 uses_only_fictional_example=true，拒绝执行")

    records = read_example_records()
    compare_manifest(input_manifest(records), baseline.get("inputs"))

    first = run_example(parent_dir, "run-1")
    second = run_example(parent_dir, "run-2")
    if first != second:
        raise CheckError("两次独立运行的规范化报告不一致；评分器输出不可复现")

    golden = GOLDEN_REPORT.read_text(encoding="utf-8")
    if golden != first:
        raise CheckError(
            "当前评分报告与锁定基线不一致（只忽略了生成时间）：\n"
            + show_diff(golden, first)
            + "\n如果是有意修改，先复核差异，再用 --update-baseline 更新基线。"
        )

    profile = extract_profile(first)
    expected = baseline.get("expected")
    if profile != expected:
        changed = [
            key for key in sorted(set(profile) | set(expected or {}))
            if profile.get(key) != (expected or {}).get(key)
        ]
        raise CheckError("报告摘要与基线不一致：%s" % "、".join(changed))
    if not profile["example_warning"]:
        raise CheckError("报告缺少虚构示例警告")

    actual_error_paths = run_error_paths(parent_dir)
    if actual_error_paths != baseline.get("error_paths"):
        raise CheckError("错误路径退出码与基线不一致：实际 %r，基线 %r" % (
            actual_error_paths, baseline.get("error_paths")))
    if actual_error_paths != {
        "unknown_id_default_exit": 3,
        "unknown_id_skip_bad_no_scoreable_exit": 4,
    }:
        raise CheckError("错误路径退出码不符合 score.py 的 3/4 约定：%r" % actual_error_paths)

    return profile


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="离线校验 score.py 对虚构示例的输出；不是产品质量评测。"
    )
    parser.add_argument(
        "--update-baseline",
        action="store_true",
        help="有意更新两个回归基线文件；会改写 docs/eval/results/ 下的基线产物",
    )
    args = parser.parse_args(argv)

    try:
        with tempfile.TemporaryDirectory(prefix="kok-score-regression-") as tmp:
            parent_dir = Path(tmp)
            if args.update_baseline:
                write_baseline(parent_dir / "update")
                print("已写入回归基线：%s 和 %s" % (
                    BASELINE_JSON.relative_to(REPO_ROOT),
                    GOLDEN_REPORT.relative_to(REPO_ROOT),
                ))
            profile = verify(parent_dir / "verify")
    except CheckError as exc:
        print("FAIL：%s" % exc, file=sys.stderr)
        return 1

    print("PASS：score.py 离线回归基线与当前输出一致")
    print("  性质：仅虚构示例，验证评分器可复现性；不是产品质量分数，分数不得引用为真实结论")
    print("  输入：4 个活动题库 CSV + example.jsonl（哈希锁定，仅在临时目录处理）")
    print("  示例：指纹 %s，覆盖 %d/%d，示例总分 %s" % (
        profile["fingerprint"], profile["scored_items"], profile["total_items"],
        profile["total_score"],
    ))
    print("  报告：规范化 Markdown 全文一致；重复运行 2 次逐字节一致；SHA-256 %s" % (
        profile["canonical_report_sha256"],
    ))
    print("  错误路径：未知 id 默认退出 3；--skip-bad 后无可评条目退出 4")
    return 0


if __name__ == "__main__":
    sys.exit(main())
