#!/usr/bin/env python3
"""从 website/landing/claims.json 生成 5 个落地页 website/landing/<id>.html。

只用 Python 标准库。可重复运行：同样的输入产生逐字节相同的输出
（不写时间戳、不随机、不依赖字典顺序）。

用法：
    python3 scripts/build-landing.py            # 生成 / 覆盖落地页
    python3 scripts/build-landing.py --check    # 只校验磁盘上的页面是否与输入一致（CI 用）
    python3 scripts/build-landing.py --prune    # 额外删除 claims.json 里已不存在的旧页面

模板占位符：{{NAME}} 形式，全部由本脚本填充；生成后如果还剩任何
{{...}}，校验会失败并以非零状态退出。

文案里的 `反引号` 会被渲染成 <kbd>，主标题里的换行会被渲染成 <br>，
其余文本一律做 HTML 转义。
"""

from __future__ import annotations

import argparse
import html
import json
import re
import sys
from pathlib import Path

from release_info import read_release

ROOT = Path(__file__).resolve().parent.parent
LANDING_DIR = ROOT / "website" / "landing"
CLAIMS_PATH = LANDING_DIR / "claims.json"
TEMPLATE_PATH = LANDING_DIR / "template.html"

ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
PLACEHOLDER_RE = re.compile(r"\{\{[A-Z0-9_]+\}\}")
BACKTICK_RE = re.compile(r"`([^`]+)`")
TITLE_RE = re.compile(r"<title>(.*?)</title>", re.S)
H1_RE = re.compile(r"<h1>(.*?)</h1>", re.S)
BTN_RE = re.compile(r'<a class="btn" href="([^"]*)"')
TAG_RE = re.compile(r"<[^>]+>")

# 自包含检查：页面里不允许出现任何需要外部资源的写法。
FORBIDDEN_PATTERNS = (
    ("<script", "页面不允许出现 <script>"),
    ("<link", "页面不允许出现 <link>（外部样式/字体）"),
    ("<img", "页面不允许出现 <img>（外部图片）"),
    ("<iframe", "页面不允许出现 <iframe>"),
    ("src=", "页面不允许出现 src=（外部资源）"),
    ("@import", "CSS 不允许 @import"),
    ("url(", "CSS 不允许 url()（外部资源）"),
)

REQUIRED_SITE_KEYS = (
    "name",
    "repo_url",
    "home_url",
    "privacy_note",
    "icp",
)
REQUIRED_CLAIM_KEYS = (
    "id",
    "angle",
    "eyebrow",
    "headline",
    "subheadline",
    "audience",
    "points",
    "cta_text",
    "wrong_when",
    "why_try",
    "how_to_verify",
)
REQUIRED_POINT_KEYS = ("title", "detail")


class BuildError(Exception):
    """输入不合法或生成结果没通过校验。"""


def esc(text: str) -> str:
    return html.escape(text, quote=True)


def with_kbd(text: str) -> str:
    """转义后把 `⌘2` 这种反引号片段渲染成 <kbd>。"""
    return BACKTICK_RE.sub(lambda m: f"<kbd>{esc(m.group(1))}</kbd>", esc(text))


def load_claims() -> dict:
    if not CLAIMS_PATH.is_file():
        raise BuildError(f"找不到 {CLAIMS_PATH}")
    try:
        data = json.loads(CLAIMS_PATH.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise BuildError(f"{CLAIMS_PATH} 不是合法 JSON：{exc}") from exc
    if not isinstance(data, dict):
        raise BuildError(f"{CLAIMS_PATH} 顶层必须是对象")
    return data


def check_text(value, where: str, errors: list[str]) -> None:
    if not isinstance(value, str) or not value.strip():
        errors.append(f"{where} 必须是非空字符串")


def validate_input(data: dict) -> tuple[dict, list[dict]]:
    errors: list[str] = []
    site = data.get("site")
    if not isinstance(site, dict):
        raise BuildError("claims.json 缺少 site 对象")
    for key in REQUIRED_SITE_KEYS:
        check_text(site.get(key), f"site.{key}", errors)
    if not str(site.get("repo_url")).startswith("https://"):
        errors.append("site.repo_url 必须是 https:// 链接")
    if "download_url" in site or "requirement" in site:
        errors.append("下载地址与系统要求由 appcast 自动提供，请移除对应字段")

    claims = data.get("claims")
    if not isinstance(claims, list) or not claims:
        raise BuildError("claims.json 的 claims 必须是非空数组")

    seen: set[str] = set()
    for index, claim in enumerate(claims):
        where = f"claims[{index}]"
        if not isinstance(claim, dict):
            errors.append(f"{where} 必须是对象")
            continue
        for key in REQUIRED_CLAIM_KEYS:
            if key == "points":
                continue
            check_text(claim.get(key), f"{where}.{key}", errors)
        claim_id = claim.get("id")
        if isinstance(claim_id, str):
            where = f"claims[{index}]（id={claim_id}）"
            if not ID_RE.match(claim_id):
                errors.append(f"{where} 的 id 只能包含小写字母、数字和连字符")
            if claim_id in seen:
                errors.append(f"{where} 的 id 重复")
            seen.add(claim_id)
        points = claim.get("points")
        if not isinstance(points, list) or len(points) != 3:
            errors.append(f"{where}.points 必须是恰好 3 条的数组")
        else:
            for p_index, point in enumerate(points):
                if not isinstance(point, dict):
                    errors.append(f"{where}.points[{p_index}] 必须是对象")
                    continue
                for key in REQUIRED_POINT_KEYS:
                    check_text(point.get(key), f"{where}.points[{p_index}].{key}", errors)

    if errors:
        raise BuildError("claims.json 校验失败：\n  - " + "\n  - ".join(errors))
    return site, claims


def render_points(points: list[dict]) -> str:
    blocks = []
    for index, point in enumerate(points, start=1):
        blocks.append(
            "      <div class=\"card\">\n"
            f"        <div class=\"num\">{index:02d}</div>\n"
            f"        <h3>{with_kbd(point['title'])}</h3>\n"
            f"        <p>{with_kbd(point['detail'])}</p>\n"
            "      </div>"
        )
    return "\n".join(blocks)


def render(template: str, site: dict, claim: dict) -> str:
    headline_plain = " ".join(claim["headline"].split())
    headline_html = "<br>".join(esc(part) for part in claim["headline"].split("\n"))
    values = {
        "SITE_NAME": esc(site["name"]),
        "TITLE": esc(f"{headline_plain}｜{site['name']}"),
        "META_DESCRIPTION": esc(claim["subheadline"]),
        "EYEBROW": esc(claim["eyebrow"]),
        "HEADLINE_HTML": headline_html,
        "SUBHEADLINE": with_kbd(claim["subheadline"]),
        "AUDIENCE": with_kbd(claim["audience"]),
        "POINTS_HTML": render_points(claim["points"]),
        "CTA_TEXT": esc(claim["cta_text"]),
        "DOWNLOAD_URL": esc(site["download_url"]),
        "REPO_URL": esc(site["repo_url"]),
        "HOME_URL": esc(site["home_url"]),
        "REQUIREMENT": esc(site["requirement"]),
        "PRIVACY_NOTE": with_kbd(site["privacy_note"]),
        "WRONG_WHEN": with_kbd(claim["wrong_when"]),
        "WHY_TRY": with_kbd(claim["why_try"]),
        "HOW_TO_VERIFY": with_kbd(claim["how_to_verify"]),
        "ICP": esc(site["icp"]),
    }
    page = template
    for key, value in values.items():
        page = page.replace("{{" + key + "}}", value)
    return page if page.endswith("\n") else page + "\n"


def validate_page(page: str, site: dict, claim: dict) -> list[str]:
    errors: list[str] = []
    leftovers = sorted(set(PLACEHOLDER_RE.findall(page)))
    if leftovers:
        errors.append("还有未替换的占位符：" + "、".join(leftovers))
    if "{{" in page or "}}" in page:
        errors.append("页面里还有 {{ 或 }} 残留")

    title_match = TITLE_RE.search(page)
    if not title_match or not TAG_RE.sub("", title_match.group(1)).strip():
        errors.append("<title> 为空")

    h1_match = H1_RE.search(page)
    if not h1_match or not TAG_RE.sub("", h1_match.group(1)).strip():
        errors.append("<h1> 主标题为空")

    buttons = BTN_RE.findall(page)
    if len(buttons) != 2 or f'<a href="{esc(site["download_url"])}" download>下载</a>' not in page:
        errors.append("需要两个下载按钮和一个页脚下载直链")
    for href in buttons:
        if href != esc(site["download_url"]):
            errors.append(f"下载按钮未直达正式版 DMG：{href}")

    if esc(site["icp"]) not in page:
        errors.append("页脚缺少备案号")
    if with_kbd(site["privacy_note"]) not in page:
        errors.append("页面缺少隐私说明")
    card_count = page.count('class="card"')
    if card_count != 3:
        errors.append(f"支撑点卡片数量应为 3，实际 {card_count}")

    for needle, message in FORBIDDEN_PATTERNS:
        if needle in page:
            errors.append(f"{message}（命中 {needle!r}）")

    # 允许的外部链接只出现在 <a href> 里；别处出现 http(s):// 一律算外部资源。
    without_anchors = re.sub(r'<a [^>]*href="[^"]*"[^>]*>', "", page)
    if "http://" in without_anchors or "https://" in without_anchors:
        errors.append("链接之外出现了 http(s):// 地址（页面必须自包含）")

    if not claim["headline"].strip():
        errors.append("主张主标题为空")
    return errors


def build(check_only: bool = False, prune: bool = False) -> int:
    data = load_claims()
    site, claims = validate_input(data)
    release = read_release()
    site["download_url"] = release.url
    site["requirement"] = release.requirement
    template = TEMPLATE_PATH.read_text(encoding="utf-8")

    rendered: dict[str, str] = {}
    failures: list[str] = []
    for claim in claims:
        page = render(template, site, claim)
        errors = validate_page(page, site, claim)
        if errors:
            failures.extend(f"  {claim['id']}.html：" + e for e in errors)
        rendered[claim["id"]] = page

    if failures:
        raise BuildError("生成结果校验失败：\n" + "\n".join(failures))

    wanted = {f"{claim_id}.html" for claim_id in rendered}
    if check_only:
        stale = []
        for claim_id, page in rendered.items():
            path = LANDING_DIR / f"{claim_id}.html"
            if not path.is_file():
                stale.append(f"  缺少 {path.relative_to(ROOT)}")
            elif path.read_text(encoding="utf-8") != page:
                stale.append(f"  与输入不一致 {path.relative_to(ROOT)}")
        if stale:
            raise BuildError("--check 未通过：\n" + "\n".join(stale))
        print(f"OK：{len(rendered)} 个落地页与文案、模板和正式版信息一致")
        return 0

    LANDING_DIR.mkdir(parents=True, exist_ok=True)
    for claim_id, page in rendered.items():
        path = LANDING_DIR / f"{claim_id}.html"
        with path.open("w", encoding="utf-8", newline="\n") as handle:
            handle.write(page)
        print(f"生成 {path.relative_to(ROOT)}")

    leftovers = sorted(
        p.name
        for p in LANDING_DIR.glob("*.html")
        if p.name != TEMPLATE_PATH.name and p.name not in wanted
    )
    if leftovers:
        if prune:
            for name in leftovers:
                (LANDING_DIR / name).unlink()
                print(f"删除旧页面 website/landing/{name}")
        else:
            print(
                "提示：以下页面不在 claims.json 里（加 --prune 可删除）："
                + "、".join(leftovers),
                file=sys.stderr,
            )
    print(f"完成：{len(rendered)} 个落地页")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="生成 KoK 落地页")
    parser.add_argument("--check", action="store_true", help="只校验磁盘上的页面是否与输入一致")
    parser.add_argument("--prune", action="store_true", help="删除 claims.json 里已不存在的旧页面")
    args = parser.parse_args(argv)
    try:
        return build(check_only=args.check, prune=args.prune)
    except BuildError as exc:
        print(f"错误：{exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
