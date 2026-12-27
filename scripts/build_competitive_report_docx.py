from __future__ import annotations

import re
from pathlib import Path

from docx import Document
from docx.enum.section import WD_ORIENT, WD_SECTION
from docx.enum.table import WD_ALIGN_VERTICAL, WD_TABLE_ALIGNMENT
from docx.enum.text import WD_ALIGN_PARAGRAPH, WD_BREAK, WD_LINE_SPACING
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.shared import Cm, Pt, RGBColor

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "docs" / "competitive-analysis-2026-12-27.md"
OUT = ROOT / "docs" / "KoK-竞品分析与制胜策略-2026-12-27.docx"
CHART = ROOT / "docs" / "assets" / "kok-competitive-position-map.png"
ICON = ROOT / "KoK" / "Assets.xcassets" / "AppIcon.appiconset" / "icon_512x512@2x.png"

INK = "20201E"
MUTED = "716F68"
RED = "D93A30"
SAGE = "38566E"
GOLD = "B4883F"
BG = "F7F5F0"
LIGHT_RED = "FBEDE9"
HAIRLINE = "DDD7CE"
WHITE = "FFFFFF"

LATIN = "Avenir Next"
CJK = "Hiragino Sans GB"
CODE = "Menlo"


def rgb(hex_color: str) -> RGBColor:
    return RGBColor.from_string(hex_color)


def set_run_fonts(run, name: str | None = None, east_asia: str | None = None) -> None:
    if name:
        run.font.name = name
    rpr = run._element.get_or_add_rPr()
    fonts = rpr.find(qn("w:rFonts"))
    if fonts is None:
        fonts = OxmlElement("w:rFonts")
        rpr.append(fonts)
    if name:
        fonts.set(qn("w:ascii"), name)
        fonts.set(qn("w:hAnsi"), name)
    if east_asia:
        fonts.set(qn("w:eastAsia"), east_asia)
    # remove theme font references so our font is authoritative
    for attr in ("w:asciiTheme", "w:hAnsiTheme", "w:eastAsiaTheme", "w:cstheme"):
        if fonts.get(qn(attr)) is not None:
            del fonts.attrib[qn(attr)]


def shade(cell, fill: str) -> None:
    tc_pr = cell._tc.get_or_add_tcPr()
    old = tc_pr.find(qn("w:shd"))
    if old is not None:
        tc_pr.remove(old)
    sh = OxmlElement("w:shd")
    sh.set(qn("w:val"), "clear")
    sh.set(qn("w:color"), "auto")
    sh.set(qn("w:fill"), fill)
    tc_pr.append(sh)


def cell_margins(cell, top: int = 80, bottom: int = 80, left: int = 110, right: int = 110) -> None:
    tc_pr = cell._tc.get_or_add_tcPr()
    mar = tc_pr.find(qn("w:tcMar"))
    if mar is None:
        mar = OxmlElement("w:tcMar")
        tc_pr.append(mar)
    for key, value in (("top", top), ("bottom", bottom), ("left", left), ("right", right)):
        el = mar.find(qn(f"w:{key}"))
        if el is None:
            el = OxmlElement(f"w:{key}")
            mar.append(el)
        el.set(qn("w:w"), str(value))
        el.set(qn("w:type"), "dxa")


def set_cell_width(cell, width_cm: float) -> None:
    cell.width = Cm(width_cm)
    tc_pr = cell._tc.get_or_add_tcPr()
    tc_w = tc_pr.find(qn("w:tcW"))
    if tc_w is None:
        tc_w = OxmlElement("w:tcW")
        tc_pr.append(tc_w)
    tc_w.set(qn("w:w"), str(int(round(width_cm * 567))))
    tc_w.set(qn("w:type"), "dxa")


def table_borders(table, top: str = "BFB9AE", bottom: str = "BFB9AE", inside_h: str = "E1DCD4") -> None:
    tbl_pr = table._tbl.tblPr
    old = tbl_pr.find(qn("w:tblBorders"))
    if old is not None:
        tbl_pr.remove(old)
    borders = OxmlElement("w:tblBorders")
    for name, color, sz in (
        ("top", top, 10),
        ("left", "auto", 0),
        ("bottom", bottom, 10),
        ("right", "auto", 0),
        ("insideH", inside_h, 4),
        ("insideV", "auto", 0),
    ):
        el = OxmlElement(f"w:{name}")
        if color == "auto":
            el.set(qn("w:val"), "nil")
        else:
            el.set(qn("w:val"), "single")
            el.set(qn("w:sz"), str(sz))
            el.set(qn("w:space"), "0")
            el.set(qn("w:color"), color)
        borders.append(el)
    tbl_pr.append(borders)


def set_repeat_header(row) -> None:
    tr_pr = row._tr.get_or_add_trPr()
    el = OxmlElement("w:tblHeader")
    el.set(qn("w:val"), "true")
    tr_pr.append(el)


def prevent_row_split(row) -> None:
    tr_pr = row._tr.get_or_add_trPr()
    el = OxmlElement("w:cantSplit")
    el.set(qn("w:val"), "true")
    tr_pr.append(el)


def set_para_shading(paragraph, fill: str) -> None:
    p_pr = paragraph._p.get_or_add_pPr()
    sh = p_pr.find(qn("w:shd"))
    if sh is None:
        sh = OxmlElement("w:shd")
        p_pr.append(sh)
    sh.set(qn("w:val"), "clear")
    sh.set(qn("w:color"), "auto")
    sh.set(qn("w:fill"), fill)


def set_para_border(paragraph, *, left: str | None = None, bottom: str | None = None,
                     top: str | None = None, sz: int = 8, space: int = 4) -> None:
    p_pr = paragraph._p.get_or_add_pPr()
    pbdr = p_pr.find(qn("w:pBdr"))
    if pbdr is None:
        pbdr = OxmlElement("w:pBdr")
        p_pr.append(pbdr)
    if left:
        el = OxmlElement("w:left")
        el.set(qn("w:val"), "single")
        el.set(qn("w:sz"), str(sz))
        el.set(qn("w:space"), str(space))
        el.set(qn("w:color"), left)
        pbdr.append(el)
    if bottom:
        el = OxmlElement("w:bottom")
        el.set(qn("w:val"), "single")
        el.set(qn("w:sz"), str(sz))
        el.set(qn("w:space"), str(space))
        el.set(qn("w:color"), bottom)
        pbdr.append(el)
    if top:
        el = OxmlElement("w:top")
        el.set(qn("w:val"), "single")
        el.set(qn("w:sz"), str(sz))
        el.set(qn("w:space"), str(space))
        el.set(qn("w:color"), top)
        pbdr.append(el)


def add_field(paragraph, instr: str, placeholder: str = "1") -> None:
    run = paragraph.add_run()
    fld_begin = OxmlElement("w:fldChar")
    fld_begin.set(qn("w:fldCharType"), "begin")
    instr_el = OxmlElement("w:instrText")
    instr_el.set(qn("xml:space"), "preserve")
    instr_el.text = f" {instr} "
    fld_sep = OxmlElement("w:fldChar")
    fld_sep.set(qn("w:fldCharType"), "separate")
    txt = OxmlElement("w:t")
    txt.text = placeholder
    fld_end = OxmlElement("w:fldChar")
    fld_end.set(qn("w:fldCharType"), "end")
    run._r.append(fld_begin)
    run._r.append(instr_el)
    run._r.append(fld_sep)
    run._r.append(txt)
    run._r.append(fld_end)


PPR_ORDER = [
    "pStyle", "keepNext", "keepLines", "pageBreakBefore", "framePr", "widowControl",
    "numPr", "suppressLineNumbers", "pBdr", "shd", "tabs", "suppressAutoHyphens",
    "kinsoku", "wordWrap", "overflowPunct", "topLinePunct", "autoSpaceDE",
    "autoSpaceDN", "bidi", "adjustRightInd", "snapToGrid", "spacing", "ind",
    "contextualSpacing", "mirrorIndents", "suppressOverlap", "jc", "textDirection",
    "textAlignment", "textboxTightWrap", "outlineLvl", "divId", "cnfStyle", "rPr",
    "sectPr", "pPrChange",
]

RPR_ORDER = [
    "rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps", "strike",
    "dstrike", "outline", "shadow", "emboss", "imprint", "noProof", "snapToGrid",
    "vanish", "webHidden", "color", "spacing", "w", "kern", "position", "sz",
    "szCs", "highlight", "u", "effect", "bdr", "shd", "fitText", "vertAlign",
    "rtl", "cs", "em", "lang", "eastAsianLayout", "specVanish", "oMath",
]

TCPR_ORDER = [
    "cnfStyle", "tcW", "gridSpan", "hMerge", "vMerge", "tcBorders", "shd",
    "noWrap", "tcMar", "textDirection", "tcFitText", "vAlign", "hideMark",
    "headers", "cellIns", "cellDel", "cellMerge", "tcPrChange",
]

TRPR_ORDER = [
    "cnfStyle", "divId", "gridBefore", "gridAfter", "wBefore", "wAfter",
    "cantSplit", "trHeight", "tblHeader", "tblCellSpacing", "jc", "hidden",
    "ins", "del", "trPrChange",
]

TBLPR_ORDER = [
    "tblStyle", "tblpPr", "tblOverlap", "bidiVisual", "tblStyleRowBandSize",
    "tblStyleColBandSize", "tblW", "jc", "tblCellSpacing", "tblInd", "tblBorders",
    "shd", "tblLayout", "tblCellMar", "tblLook", "tblCaption", "tblDescription",
]


def normalize_xml_order(doc: Document) -> None:
    """Put hand-built OOXML property children into schema order for Word.

    LibreOffice tolerates out-of-order pPr/tblPr children; Microsoft Word is
    stricter. Sorting here avoids repair dialogs without changing semantics.
    """
    order_map = {
        qn("w:pPr"): PPR_ORDER,
        qn("w:rPr"): RPR_ORDER,
        qn("w:tcPr"): TCPR_ORDER,
        qn("w:trPr"): TRPR_ORDER,
        qn("w:tblPr"): TBLPR_ORDER,
    }
    roots = [doc.element]
    for section in doc.sections:
        roots.extend([
            section.header._element,
            section.footer._element,
            section.first_page_header._element,
            section.first_page_footer._element,
        ])
    for root in roots:
        for tag, order in order_map.items():
            for parent in root.iter(tag):
                children = list(parent)
                children.sort(
                    key=lambda c: order.index(c.tag.split("}")[-1])
                    if c.tag.split("}")[-1] in order
                    else len(order)
                )
                for child in children:
                    parent.remove(child)
                    parent.append(child)


def add_hyperlink(paragraph, url: str, text: str, color: str = "1A5E85") -> None:
    part = paragraph.part
    r_id = part.relate_to(url, "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink", is_external=True)
    hyperlink = OxmlElement("w:hyperlink")
    hyperlink.set(qn("r:id"), r_id)
    new_run = OxmlElement("w:r")
    r_pr = OxmlElement("w:rPr")
    r_fonts = OxmlElement("w:rFonts")
    r_fonts.set(qn("w:ascii"), LATIN)
    r_fonts.set(qn("w:hAnsi"), LATIN)
    r_fonts.set(qn("w:eastAsia"), CJK)
    r_pr.append(r_fonts)
    color_el = OxmlElement("w:color")
    color_el.set(qn("w:val"), color)
    r_pr.append(color_el)
    u = OxmlElement("w:u")
    u.set(qn("w:val"), "single")
    r_pr.append(u)
    new_run.append(r_pr)
    t = OxmlElement("w:t")
    t.text = text
    new_run.append(t)
    hyperlink.append(new_run)
    paragraph._p.append(hyperlink)


TOKEN_RE = re.compile(
    r"(\*\*.*?\*\*|`[^`\n]+`|\*[^*\n]+?\*|https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)"
)


def add_inline(paragraph, text: str, *, base_size: float | None = None,
               base_color: str = INK, suppress_urls: bool = False) -> None:
    """Add Markdown-lite inline formatting: **bold**, *italic*, `code`, URLs."""
    pos = 0
    for m in re.finditer(r"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+", text) if suppress_urls else []:
        pass
    token_text = text
    # Newlines are hard line breaks in the Word document.
    parts = re.split(r"(\n)", token_text)
    for part in parts:
        if part == "\n":
            paragraph.add_run().add_break()
            continue
        last = 0
        for m in TOKEN_RE.finditer(part):
            if m.start() > last:
                r = paragraph.add_run(part[last:m.start()])
                set_run_fonts(r, LATIN, CJK)
                if base_size:
                    r.font.size = Pt(base_size)
                r.font.color.rgb = rgb(base_color)
            tok = m.group(0)
            if tok.startswith("**") and tok.endswith("**") and len(tok) > 4:
                r = paragraph.add_run(tok[2:-2])
                set_run_fonts(r, LATIN, CJK)
                r.bold = True
                if base_size:
                    r.font.size = Pt(base_size)
                r.font.color.rgb = rgb(base_color)
            elif tok.startswith("`") and tok.endswith("`"):
                r = paragraph.add_run(tok[1:-1])
                set_run_fonts(r, CODE, CJK)
                r.font.size = Pt((base_size or 10.2) - 1)
                r.font.color.rgb = rgb("4A483F")
            elif tok.startswith("*") and tok.endswith("*") and len(tok) > 2:
                r = paragraph.add_run(tok[1:-1])
                set_run_fonts(r, LATIN, CJK)
                r.italic = True
                r.font.color.rgb = rgb(MUTED)
                if base_size:
                    r.font.size = Pt((base_size or 10.2) - 0.4)
            else:
                # URL
                add_hyperlink(paragraph, tok, tok)
            last = m.end()
        if last < len(part):
            r = paragraph.add_run(part[last:])
            set_run_fonts(r, LATIN, CJK)
            if base_size:
                r.font.size = Pt(base_size)
            r.font.color.rgb = rgb(base_color)


def setup_styles(doc: Document) -> None:
    styles = doc.styles
    normal = styles["Normal"]
    normal.font.name = LATIN
    normal.font.size = Pt(10.2)
    normal.font.color.rgb = rgb(INK)
    normal.element.get_or_add_rPr().rFonts.set(qn("w:eastAsia"), CJK)
    pf = normal.paragraph_format
    pf.line_spacing = 1.32
    pf.space_after = Pt(4)
    pf.space_before = Pt(0)

    for name, size, color in (("Heading 1", 20, INK), ("Heading 2", 14, INK), ("Heading 3", 11, INK)):
        st = styles[name]
        st.font.name = LATIN
        st.element.get_or_add_rPr().rFonts.set(qn("w:eastAsia"), CJK)
        st.font.size = Pt(size)
        st.font.bold = True
        st.font.color.rgb = rgb(color)
        st.paragraph_format.keep_with_next = True
        st.paragraph_format.line_spacing = 1.08
    styles["Heading 1"].paragraph_format.space_before = Pt(0)
    styles["Heading 1"].paragraph_format.space_after = Pt(9)
    styles["Heading 2"].paragraph_format.space_before = Pt(14)
    styles["Heading 2"].paragraph_format.space_after = Pt(4)
    styles["Heading 3"].paragraph_format.space_before = Pt(11)
    styles["Heading 3"].paragraph_format.space_after = Pt(3)
    styles["Heading 3"].font.color.rgb = rgb(RED)
    # Heading 2 gets a subtle red left rule.
    # Applied per paragraph for reliability.


def section_page_width(section) -> float:
    return (section.page_width - section.left_margin - section.right_margin) / 360000.0  # EMU -> cm


def setup_section(section, *, landscape: bool = False) -> None:
    if landscape:
        section.orientation = WD_ORIENT.LANDSCAPE
        section.page_width = Cm(29.7)
        section.page_height = Cm(21.0)
        section.left_margin = Cm(1.7)
        section.right_margin = Cm(1.7)
        section.top_margin = Cm(1.55)
        section.bottom_margin = Cm(1.45)
    else:
        section.orientation = WD_ORIENT.PORTRAIT
        section.page_width = Cm(21.0)
        section.page_height = Cm(29.7)
        section.left_margin = Cm(2.0)
        section.right_margin = Cm(2.0)
        section.top_margin = Cm(2.0)
        section.bottom_margin = Cm(1.65)
        section.header_distance = Cm(0.85)
        section.footer_distance = Cm(0.75)


def add_header_footer(section) -> None:
    # First page (cover) intentionally has no header/footer.
    section.different_first_page_header_footer = True

    header = section.header
    header.is_linked_to_previous = False
    p = header.paragraphs[0]
    p.text = ""
    p.paragraph_format.space_after = Pt(2)
    r = p.add_run("KOK  /  STRATEGY MEMO")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(7.5)
    r.bold = True
    r.font.color.rgb = rgb(RED)
    r2 = p.add_run("      2026-12-27      竞品分析与制胜策略")
    set_run_fonts(r2, LATIN, CJK)
    r2.font.size = Pt(7.5)
    r2.font.color.rgb = rgb(MUTED)
    set_para_border(p, bottom=HAIRLINE, sz=4, space=3)

    footer = section.footer
    footer.is_linked_to_previous = False
    p = footer.paragraphs[0]
    p.text = ""
    p.alignment = WD_ALIGN_PARAGRAPH.RIGHT
    r = p.add_run("KoK · 竞品分析与制胜策略   /   ")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(7.5)
    r.font.color.rgb = rgb(MUTED)
    add_field(p, "PAGE", "1")
    for run in p.runs:
        # field runs created via add_field also get small muted styling
        run.font.size = Pt(7.5)
        run.font.color.rgb = rgb(MUTED)


def add_cover(doc: Document) -> None:
    sec = doc.sections[0]
    # Top label
    p = doc.add_paragraph()
    p.paragraph_format.space_before = Pt(8)
    p.paragraph_format.space_after = Pt(30)
    r = p.add_run("STRATEGY MEMO   /   DECEMBER 2026")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(9)
    r.bold = True
    r.font.color.rgb = rgb(RED)

    # App icon
    p = doc.add_paragraph()
    p.paragraph_format.space_after = Pt(22)
    p.add_run().add_picture(str(ICON), width=Cm(2.15))

    # Title
    p = doc.add_paragraph()
    p.paragraph_format.space_after = Pt(10)
    p.paragraph_format.line_spacing = 0.95
    r = p.add_run("KoK 竞品分析")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(42)
    r.bold = True
    r.font.color.rgb = rgb(INK)
    p.add_run().add_break(WD_BREAK.LINE)
    r = p.add_run("与制胜策略")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(42)
    r.bold = True
    r.font.color.rgb = rgb(INK)

    p = doc.add_paragraph()
    p.paragraph_format.space_before = Pt(13)
    p.paragraph_format.space_after = Pt(16)
    r = p.add_run("在翻译、听写与通用 AI 之间，")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(16)
    r.font.color.rgb = rgb("47453F")
    p.add_run().add_break(WD_BREAK.LINE)
    r = p.add_run("赢下中文双语职场人的「桌面动作层」")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(16)
    r.font.color.rgb = rgb("47453F")

    # red rule
    p = doc.add_paragraph()
    p.paragraph_format.space_after = Pt(15)
    set_para_border(p, bottom=RED, sz=20, space=1)
    p.paragraph_format.line_spacing = Pt(1)

    p = doc.add_paragraph()
    p.paragraph_format.space_after = Pt(74)
    r = p.add_run(
        "不靠功能更多。靠更少切换、更快写回、更难替代。\n"
        "从「翻译 + 语音 + 截图」的合集，转向「读懂 → 追问 → 回复 → 原地生效」的闭环。"
    )
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(12.5)
    r.font.color.rgb = rgb("5D5A53")

    # Quote box at the near bottom
    table = doc.add_table(rows=1, cols=1)
    table.alignment = WD_TABLE_ALIGNMENT.LEFT
    table.autofit = False
    cell = table.cell(0, 0)
    set_cell_width(cell, 16.5)
    shade(cell, "22221F")
    cell_margins(cell, 250, 250, 320, 320)
    cp = cell.paragraphs[0]
    cp.paragraph_format.space_after = Pt(0)
    cp.paragraph_format.line_spacing = 1.35
    r = cp.add_run("市场不会奖励功能最多的工具。\n")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(17)
    r.bold = True
    r.font.color.rgb = rgb(WHITE)
    r = cp.add_run("它只奖励，在关键时刻最省事的那一个。")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(17)
    r.bold = True
    r.font.color.rgb = rgb("FF766A")

    p = doc.add_paragraph()
    p.paragraph_format.space_before = Pt(18)
    p.paragraph_format.space_after = Pt(0)
    r = p.add_run("分析对象  KoK 5.29 (68) / Windows Preview 5.21\n")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(8.5)
    r.font.color.rgb = rgb(MUTED)
    r = p.add_run("数据截止  2026-12-27   ·   公开资料桌面研究   ·   内部决策稿")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(8.5)
    r.font.color.rgb = rgb(MUTED)

    doc.add_page_break()


def add_toc_page(doc: Document) -> None:
    p = doc.add_paragraph()
    p.paragraph_format.space_before = Pt(14)
    p.paragraph_format.space_after = Pt(10)
    r = p.add_run("READING GUIDE")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(8.5)
    r.bold = True
    r.font.color.rgb = rgb(RED)

    p = doc.add_paragraph()
    p.paragraph_format.space_after = Pt(4)
    r = p.add_run("先看这一页")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(30)
    r.bold = True
    r.font.color.rgb = rgb(INK)

    # Reading guide callout
    guide = doc.add_table(rows=1, cols=1)
    guide.autofit = False
    cell = guide.cell(0, 0)
    set_cell_width(cell, 16.5)
    shade(cell, LIGHT_RED)
    cell_margins(cell, 220, 220, 300, 300)
    p = cell.paragraphs[0]
    p.paragraph_format.space_after = Pt(2)
    r = p.add_run("如果只读三句话")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(8.5)
    r.bold = True
    r.font.color.rgb = rgb(RED)
    for text in (
        "① 真正要赢的不是“AI 翻译”，而是中英双语职场人的「选中文 → 看懂 → 追问 → 回复 → 写回」。",
        "② Typeless 与 Wispr Flow 已能处理选中文本；Raycast 把 AI、翻译、听写装进启动器。我们的差异化窗口在收窄。",
        "③ 先修官网/信任/计量，再把问答结果也能原地生效；用 Pro 订阅替换无限免费云额度。",
    ):
        p = cell.add_paragraph()
        p.paragraph_format.space_after = Pt(6)
        p.paragraph_format.line_spacing = 1.3
        r = p.add_run(text)
        set_run_fonts(r, LATIN, CJK)
        r.font.size = Pt(10.2)
        r.font.color.rgb = rgb(INK)

    p = doc.add_paragraph()
    p.paragraph_format.space_before = Pt(30)
    p.paragraph_format.space_after = Pt(9)
    r = p.add_run("报告结构")
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(13)
    r.bold = True
    r.font.color.rgb = rgb(INK)

    sections = [
        ("00", "一页结论", "判断、定位与三个不要做"),
        ("01", "我们手里的牌", "哪些是真差异，哪些只是入场券"),
        ("02", "市场怎么变了", "竞品动态、价格带与定位图"),
        ("03", "竞品拆解", "Typeless、Wispr Flow、Raycast、Bob、沉浸式翻译"),
        ("04", "我们如何赢", "目标客户、产品优先级、定价、渠道与 90 天计划"),
        ("05", "风险与反证", "何时应该改变策略"),
        ("06", "最后一页", "竞争的本质"),
        ("A–D", "附录", "评测任务、访谈提纲、来源与口径"),
    ]
    table = doc.add_table(rows=len(sections) + 1, cols=3)
    table.autofit = False
    table.alignment = WD_TABLE_ALIGNMENT.LEFT
    widths = [1.8, 4.7, 10.0]
    headers = ["", "章节", "这章回答什么"]
    for j, h in enumerate(headers):
        c = table.cell(0, j)
        set_cell_width(c, widths[j])
        shade(c, "22221F")
        cp = c.paragraphs[0]
        cp.paragraph_format.space_after = Pt(0)
        r = cp.add_run(h)
        set_run_fonts(r, LATIN, CJK)
        r.font.size = Pt(8)
        r.bold = True
        r.font.color.rgb = rgb(WHITE)
    for i, (num, title, desc) in enumerate(sections, 1):
        vals = [num, title, desc]
        for j, v in enumerate(vals):
            c = table.cell(i, j)
            set_cell_width(c, widths[j])
            shade(c, BG if i % 2 else WHITE)
            cp = c.paragraphs[0]
            cp.paragraph_format.space_after = Pt(1)
            cp.paragraph_format.line_spacing = 1.1
            r = cp.add_run(v)
            set_run_fonts(r, LATIN, CJK)
            r.font.size = Pt(9.5 if j < 2 else 9)
            if j == 0:
                r.bold = True
                r.font.color.rgb = rgb(RED)
            elif j == 1:
                r.bold = True
            else:
                r.font.color.rgb = rgb(MUTED)
    table_borders(table, top="BFB9AE", bottom="BFB9AE", inside_h="E5DFD7")

    p = doc.add_paragraph()
    p.paragraph_format.space_before = Pt(22)
    r = p.add_run(
        "口径：竞品能力与价格来自公开产品页/帮助中心（截至 2026-12-27），未做付费实测；"
        "带 S 的编号见附录 D。本文为内部战略讨论，不构成对外宣传承诺。"
    )
    set_run_fonts(r, LATIN, CJK)
    r.font.size = Pt(8.3)
    r.font.color.rgb = rgb(MUTED)
    doc.add_page_break()


def is_page_break_heading(title: str) -> bool:
    # Let the executive summary flow into section 1 and let the appendices flow
    # after the closing section; only major resets keep explicit page breaks.
    return title.startswith("4. ")


def add_table_block(doc: Document, block: list[str], table_index: int, content_width_cm: float) -> None:
    rows = []
    for line in block:
        if re.match(r"^\|[\s:|-]+\|$", line):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        rows.append(cells)
    if not rows:
        return
    ncols = len(rows[0])
    header = rows[0]
    data = rows[1:]

    if ncols == 8:
        widths = [2.85, 3.05, 3.3, 3.3, 3.65, 2.9, 3.2, 3.25]
    elif ncols == 4 and header[0] == "当前能力":
        widths = [3.4, 5.3, 5.05, 3.15]
    elif ncols == 4 and header[0] == "赛道":
        widths = [2.9, 3.7, 5.1, 5.2]
    elif ncols == 4 and header[0] == "阶段":
        widths = [2.25, 1.25, 6.25, 7.15]
    elif ncols == 3 and header[0] == "产品":
        widths = [2.6, 4.6, 10.7]
    elif ncols == 3 and header[0] == "层级" and "价格" in header[2]:
        widths = [2.1, 9.6, 5.2]
    elif ncols == 3 and header[0] == "层级":
        widths = [1.65, 8.9, 6.35]
    elif ncols == 3 and header[0] == "风险":
        widths = [3.3, 5.3, 8.4]
    elif ncols == 3 and header[0] == "类型":
        widths = [2.4, 8.5, 6.1]
    elif ncols == 2:
        widths = [5.3, 11.6]
    else:
        widths = [content_width_cm / ncols] * ncols

    # Normalize to page content width.
    total = sum(widths)
    widths = [w * content_width_cm / total for w in widths]

    table = doc.add_table(rows=0, cols=ncols)
    table.autofit = False
    table.alignment = WD_TABLE_ALIGNMENT.CENTER
    table.allow_autofit = False

    # Header row
    hr = table.add_row()
    for j, txt in enumerate(header):
        c = hr.cells[j]
        set_cell_width(c, widths[j])
        shade(c, "22221F")
        cell_margins(c, 75, 75, 100, 100)
        c.vertical_alignment = WD_ALIGN_VERTICAL.CENTER
        p = c.paragraphs[0]
        p.paragraph_format.space_after = Pt(0)
        p.paragraph_format.line_spacing = 1.0
        if ncols == 8 and 1 <= j <= 5:
            p.alignment = WD_ALIGN_PARAGRAPH.CENTER
        r = p.add_run(txt.replace("**", ""))
        set_run_fonts(r, LATIN, CJK)
        r.font.size = Pt(8.2 if ncols == 8 else 8.45)
        r.bold = True
        r.font.color.rgb = rgb(WHITE)
    set_repeat_header(hr)
    prevent_row_split(hr)

    for ridx, cells in enumerate(data, 1):
        row = table.add_row()
        prevent_row_split(row)
        first_clean = cells[0].replace("**", "").strip()
        row_fill = WHITE if ridx % 2 else BG
        if first_clean == "KoK":
            row_fill = "FFF0EC"
        for j, txt in enumerate(cells):
            c = row.cells[j]
            set_cell_width(c, widths[j])
            shade(c, row_fill)
            cell_margins(c, 55, 55, 100, 100)
            c.vertical_alignment = WD_ALIGN_VERTICAL.CENTER
            p = c.paragraphs[0]
            p.paragraph_format.space_after = Pt(0)
            p.paragraph_format.line_spacing = 1.05
            if ncols == 8 and 1 <= j <= 5:
                p.alignment = WD_ALIGN_PARAGRAPH.CENTER
            add_inline(p, txt, base_size=8.1 if ncols == 8 else 8.55)
            if j == 0:
                for run in p.runs:
                    run.bold = True
                    if run.font.size is None:
                        run.font.size = Pt(8.55)
    table_borders(table)
    # spacer paragraph after table
    sp = doc.add_paragraph()
    sp.paragraph_format.space_after = Pt(3)
    sp.paragraph_format.space_before = Pt(1)
    sp.paragraph_format.line_spacing = 0.8
    sp.add_run().font.size = Pt(2)


def add_quote(doc: Document, text: str, content_width_cm: float) -> None:
    is_final = text.lstrip().startswith("当一个人正在工作")
    table = doc.add_table(rows=1, cols=1)
    table.autofit = False
    table.alignment = WD_TABLE_ALIGNMENT.CENTER
    cell = table.cell(0, 0)
    set_cell_width(cell, content_width_cm)
    if is_final:
        shade(cell, "22221F")
        cell_margins(cell, 300, 300, 320, 320)
    else:
        shade(cell, "F9EFEC")
        cell_margins(cell, 170, 170, 250, 250)
        set_para_border(cell.paragraphs[0], left=RED, sz=18, space=5)
    p = cell.paragraphs[0]
    p.paragraph_format.space_after = Pt(0)
    p.paragraph_format.line_spacing = 1.3
    add_inline(p, text, base_size=13 if is_final else 10.6,
               base_color=WHITE if is_final else INK)
    if is_final:
        # re-color plain runs white (bold inline tokens etc.)
        for r in p.runs:
            r.font.color.rgb = rgb(WHITE)
    sp = doc.add_paragraph()
    sp.paragraph_format.space_after = Pt(4)
    sp.paragraph_format.space_before = Pt(1)
    sp.paragraph_format.line_spacing = 0.8
    sp.add_run().font.size = Pt(2)


def add_list_item(doc: Document, marker: str, text: str, level: int, continuations: list[str]) -> None:
    if marker == "•":
        bullet = "◦" if level > 0 else "•"
        indent_cm = 0.26 + 0.48 * level
        hang = 0.33
        number = bullet
    else:
        number = marker
        indent_cm = 0.26 + 0.40 * level
        hang = 0.42 if len(marker) >= 2 else 0.33
    p = doc.add_paragraph()
    p.paragraph_format.left_indent = Cm(indent_cm + 0.35)
    p.paragraph_format.first_line_indent = Cm(-hang)
    p.paragraph_format.space_after = Pt(4)
    p.paragraph_format.line_spacing = 1.28
    r = p.add_run(number + "  ")
    set_run_fonts(r, LATIN, CJK)
    # Keep the bullet glyph in the Latin face. Without this, Word/LibreOffice can
    # resolve an ASCII bullet through the CJK face when the next text is Chinese,
    # producing visibly inconsistent bullet sizes.
    p.runs[0]._element.get_or_add_rPr().rFonts.set(qn("w:eastAsia"), LATIN)
    r.font.size = Pt(9.5 if level == 0 else 9.1)
    r.bold = marker != "•"
    r.font.color.rgb = rgb(RED)
    add_inline(p, text, base_size=10.2)
    for cont in continuations:
        cp = doc.add_paragraph()
        cp.paragraph_format.left_indent = Cm(indent_cm + 0.35)
        cp.paragraph_format.space_after = Pt(3)
        cp.paragraph_format.line_spacing = 1.25
        add_inline(cp, cont, base_size=9.5)


def make_docx() -> None:
    text = SRC.read_text(encoding="utf-8")
    body = text[text.index("## 0. 一页结论"):]

    doc = Document()
    setup_styles(doc)
    setup_section(doc.sections[0], landscape=False)
    add_header_footer(doc.sections[0])

    props = doc.core_properties
    props.title = "KoK 竞品分析与制胜策略"
    props.subject = "竞品分析、市场策略与 90 天行动计划"
    props.author = "KoK 战略分析"
    props.keywords = "KoK, 竞品分析, 市场策略, 语音输入, 翻译, 桌面效率"
    props.comments = "数据截止 2026-12-27；公开资料桌面研究；内部决策稿。"

    add_cover(doc)
    add_toc_page(doc)

    lines = body.splitlines()
    n = len(lines)
    i = 0
    table_index = 0
    first_h2 = True
    section_landscape_until_32 = False

    while i < n:
        line = lines[i]
        stripped = line.strip()
        if not stripped:
            i += 1
            continue
        if stripped.startswith("---"):
            i += 1
            continue

        # Table block
        if stripped.startswith("|"):
            block = []
            while i < n and lines[i].strip().startswith("|"):
                block.append(lines[i].strip())
                i += 1
            table_index += 1
            add_table_block(doc, block, table_index, section_page_width(doc.sections[-1]))
            continue

        # Headings
        if line.startswith("#### "):
            title = line[5:].strip()
            p = doc.add_paragraph(style="Heading 3")
            add_inline(p, title, base_size=11, base_color=RED)
            for r in p.runs:
                r.bold = True
                r.font.color.rgb = rgb(RED)
            i += 1
            continue
        if line.startswith("### "):
            title = line[4:].strip()
            if title.startswith("3.2 六个关键对手") and section_landscape_until_32:
                # back to portrait after the wide feature matrix
                sec = doc.add_section(WD_SECTION.NEW_PAGE)
                setup_section(sec, landscape=False)
                sec.different_first_page_header_footer = False
                section_landscape_until_32 = False
            p = doc.add_paragraph(style="Heading 2")
            add_inline(p, title, base_size=14, base_color=INK)
            for r in p.runs:
                r.bold = True
                r.font.color.rgb = rgb(INK)
            set_para_border(p, left=RED, sz=12, space=8)
            i += 1
            continue
        if line.startswith("## "):
            title = line[3:].strip()
            if title.startswith("3. "):
                # Dedicated landscape section for the competitive matrix.
                sec = doc.add_section(WD_SECTION.NEW_PAGE)
                setup_section(sec, landscape=True)
                sec.different_first_page_header_footer = False
                section_landscape_until_32 = True
            elif not first_h2 and is_page_break_heading(title):
                doc.add_page_break()
            p = doc.add_paragraph(style="Heading 1")
            add_inline(p, title, base_size=20, base_color=INK)
            for r in p.runs:
                r.bold = True
                r.font.color.rgb = rgb(INK)
            set_para_border(p, bottom=RED, sz=12, space=5)
            first_h2 = False
            i += 1
            continue

        # Blockquotes: consecutive lines beginning with >
        if line.lstrip().startswith(">"):
            qlines = []
            while i < n and lines[i].lstrip().startswith(">"):
                qlines.append(lines[i].lstrip()[1:].strip())
                i += 1
            add_quote(doc, "\n".join(qlines), section_page_width(doc.sections[-1]))
            continue

        # Standalone image
        m_img = re.match(r"!\[(.*?)\]\((.*?)\)", stripped)
        if m_img:
            alt, rel = m_img.groups()
            img_path = (SRC.parent / rel).resolve()
            p = doc.add_paragraph()
            p.alignment = WD_ALIGN_PARAGRAPH.CENTER
            p.paragraph_format.space_before = Pt(6)
            p.paragraph_format.space_after = Pt(3)
            p.add_run().add_picture(str(img_path), width=Cm(16.5))
            cap = doc.add_paragraph()
            cap.alignment = WD_ALIGN_PARAGRAPH.CENTER
            cap.paragraph_format.space_after = Pt(8)
            r = cap.add_run("图 1   KoK 的竞争位置：语言任务专用 × 当前 App 原地生效")
            set_run_fonts(r, LATIN, CJK)
            r.font.size = Pt(8.3)
            r.font.color.rgb = rgb(MUTED)
            i += 1
            continue

        # List item with optional indented continuation lines.
        ul = re.match(r"^(\s*)-\s+(.*)$", line)
        ol = re.match(r"^(\s*)(\d+)\.\s+(.*)$", line)
        if ul or ol:
            if ul:
                level = 1 if len(ul.group(1)) >= 2 else 0
                marker = "•"
                item_text = ul.group(2)
            else:
                level = 1 if len(ol.group(1)) >= 2 else 0
                marker = f"{ol.group(2)}."
                item_text = ol.group(3)
            i += 1
            cont = []
            while i < n:
                nxt = lines[i]
                if not nxt.strip():
                    break
                if (nxt.lstrip().startswith((">", "|", "#", "![")) or nxt.strip().startswith("---")
                        or re.match(r"^\s*-\s+", nxt) or re.match(r"^\s*\d+\.\s+", nxt)):
                    break
                cont.append(nxt.strip())
                i += 1
            add_list_item(doc, marker, item_text, level, cont)
            continue

        # Paragraph: collect until blank or next structural block.
        plines = [line.strip()]
        i += 1
        while i < n:
            nxt = lines[i]
            ns = nxt.strip()
            if not ns or ns.startswith(("|", "#", ">", "![")) or ns.startswith("---"):
                break
            if re.match(r"^\s*-\s+", nxt) or re.match(r"^\s*\d+\.\s+", nxt):
                break
            plines.append(ns)
            i += 1
        p = doc.add_paragraph()
        add_inline(p, " ".join(plines), base_size=10.2)

    # Ensure the final section is portrait if something went wrong.
    # (Expected: 3.2 switched it back.)
    normalize_xml_order(doc)
    # Let Word refresh fields (page numbers) when the document opens.
    settings = doc.settings.element
    update = settings.find(qn("w:updateFields"))
    if update is None:
        update = OxmlElement("w:updateFields")
        settings.append(update)
    update.set(qn("w:val"), "true")
    doc.save(OUT)
    print("saved", OUT, "tables", table_index)


if __name__ == "__main__":
    make_docx()
