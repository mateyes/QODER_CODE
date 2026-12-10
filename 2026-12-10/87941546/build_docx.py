# -*- coding: utf-8 -*-
"""Build a Chinese Word document from translated markdown chunks."""
import re
import sys
from pathlib import Path

from docx import Document
from docx.enum.section import WD_SECTION
from docx.enum.table import WD_TABLE_ALIGNMENT
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.shared import Cm, Pt, RGBColor


def set_font(run, ascii_font, east_font, size, bold=False, color=None):
    run.font.name = ascii_font
    run.font.size = Pt(size)
    run.font.bold = bold
    r = run._element.rPr
    rFonts = r.find(qn('w:rFonts'))
    if rFonts is None:
        rFonts = OxmlElement('w:rFonts')
        r.append(rFonts)
    rFonts.set(qn('w:ascii'), ascii_font)
    rFonts.set(qn('w:hAnsi'), ascii_font)
    rFonts.set(qn('w:eastAsia'), east_font)
    if color:
        run.font.color.rgb = color


def add_bottom_page_number(section):
    footer = section.footer
    p = footer.paragraphs[0]
    p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    run = p.add_run()
    fld1 = OxmlElement('w:fldChar'); fld1.set(qn('w:fldCharType'), 'begin')
    instr = OxmlElement('w:instrText'); instr.set(qn('xml:space'), 'preserve'); instr.text = 'PAGE'
    fld2 = OxmlElement('w:fldChar'); fld2.set(qn('w:fldCharType'), 'end')
    run._element.append(fld1); run._element.append(instr); run._element.append(fld2)
    set_font(run, 'Times New Roman', '宋体', 9)


def add_header_text(section, text):
    header = section.header
    p = header.paragraphs[0]
    p.alignment = WD_ALIGN_PARAGRAPH.RIGHT
    run = p.add_run(text)
    set_font(run, 'Times New Roman', '楷体', 8, color=RGBColor(0x80, 0x80, 0x80))


def parse_md(lines):
    """Yield block dicts: heading/para/bullet/table/image/caption/pagebreak."""
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i].rstrip('\n')
        s = line.strip()
        if not s:
            i += 1
            continue
        if s == '[PAGEBREAK]':
            yield dict(t='pagebreak')
            i += 1
            continue
        m = re.match(r'^(#{1,5})\s+(.*)$', s)
        if m:
            yield dict(t='h', level=len(m.group(1)), text=m.group(2).strip())
            i += 1
            continue
        m = re.match(r'^!\[.*?\]\((.+?)\)\s*$', s) or re.match(r'^!\[(.+?)\]\s*$', s)
        if m:
            yield dict(t='image', path=m.group(1))
            i += 1
            continue
        m = re.match(r'^(\s*)- (.*)$', line)
        if m:
            level = 2 if len(m.group(1)) >= 2 else 1
            yield dict(t='bullet', level=level, text=m.group(2).strip())
            i += 1
            continue
        if s.startswith('|'):
            rows = []
            while i < n and lines[i].strip().startswith('|'):
                raw = lines[i].strip()
                cells = [c.strip() for c in raw.strip('|').split('|')]
                if not all(re.fullmatch(r':?-{2,}:?', c) for c in cells):
                    rows.append(cells)
                i += 1
            yield dict(t='table', rows=rows)
            continue
        if s.startswith('*') and s.endswith('*') and not s.startswith('**'):
            yield dict(t='caption', text=s.strip('*').strip())
            i += 1
            continue
        # paragraph: collect until blank or special line
        para = [s]
        i += 1
        while i < n:
            nxt = lines[i].strip()
            if not nxt or nxt.startswith(('#', '|', '- ', '![', '*', '[PAGEBREAK]')):
                break
            para.append(nxt)
            i += 1
        yield dict(t='para', text=''.join(para) if any('\u4e00' <= c <= '\u9fff' for c in para[0]) else ' '.join(para))


def add_table(doc, rows):
    if not rows:
        return
    ncols = max(len(r) for r in rows)
    t = doc.add_table(rows=len(rows), cols=ncols)
    t.style = 'Table Grid'
    t.alignment = WD_TABLE_ALIGNMENT.CENTER
    for ri, row in enumerate(rows):
        for ci in range(ncols):
            cell = t.cell(ri, ci)
            txt = row[ci] if ci < len(row) else ''
            p = cell.paragraphs[0]
            run = p.add_run(txt)
            set_font(run, 'Times New Roman', '宋体', 8.5, bold=(ri == 0))
        if ri == 0:
            for ci in range(ncols):
                tcPr = t.cell(ri, ci)._tc.get_or_add_tcPr()
                shd = OxmlElement('w:shd')
                shd.set(qn('w:val'), 'clear')
                shd.set(qn('w:fill'), 'E8E8E8')
                tcPr.append(shd)
    # repeat header row across pages
    tr = t.rows[0]._tr
    trPr = tr.get_or_add_trPr()
    tblHeader = OxmlElement('w:tblHeader')
    tblHeader.set(qn('w:val'), 'true')
    trPr.append(tblHeader)


def build(md_files, out_path, part_title, part_subtitle, header_text, img_base):
    doc = Document()
    # page setup A4
    for section in doc.sections:
        section.page_height = Cm(29.7)
        section.page_width = Cm(21.0)
        section.top_margin = Cm(2.4)
        section.bottom_margin = Cm(2.2)
        section.left_margin = Cm(2.4)
        section.right_margin = Cm(2.4)
        add_header_text(section, header_text)
        add_bottom_page_number(section)

    # cover
    for _ in range(6):
        doc.add_paragraph()
    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    set_font(p.add_run(part_title), 'Times New Roman', '黑体', 28, bold=True)
    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    set_font(p.add_run(part_subtitle), 'Times New Roman', '黑体', 18, bold=True)
    for _ in range(3):
        doc.add_paragraph()
    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    set_font(p.add_run('Marvell 88SS1321 产品规格书（MV-S111799-00 Rev. B）中文翻译'), 'Times New Roman', '宋体', 12)
    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    set_font(p.add_run('本文档为英文原版规格书的中文翻译，仅供内部参考；如与英文原版有冲突，以英文原版为准。'),
             'Times New Roman', '宋体', 10, color=RGBColor(0x66, 0x66, 0x66))
    doc.add_paragraph().add_run().add_break()
    doc.paragraphs[-1].runs[0].add_break()

    all_lines = []
    for f in md_files:
        with open(f, encoding='utf-8') as fh:
            all_lines.extend(fh.readlines())
        all_lines.append('\n')

    for blk in parse_md(all_lines):
        if blk['t'] == 'h':
            level = blk['level']
            sizes = {1: 20, 2: 15, 3: 12.5, 4: 11, 5: 10.5}
            p = doc.add_paragraph()
            style_level = min(level, 5)
            try:
                p.style = doc.styles[f'Heading {style_level}']
            except KeyError:
                p.style = doc.styles[f'Heading {min(level, 4)}']
            p.paragraph_format.space_before = Pt(14 if level <= 2 else 10)
            p.paragraph_format.space_after = Pt(8 if level <= 2 else 5)
            run = p.add_run(blk['text'])
            set_font(run, 'Times New Roman', '黑体', sizes[level], bold=True,
                     color=RGBColor(0x1F, 0x3B, 0x63) if level <= 2 else None)
            if level == 1:
                p.alignment = WD_ALIGN_PARAGRAPH.CENTER
            p.paragraph_format.keep_with_next = True
        elif blk['t'] == 'para':
            p = doc.add_paragraph()
            p.paragraph_format.first_line_indent = Pt(21)
            p.paragraph_format.line_spacing = 1.3
            p.paragraph_format.space_after = Pt(4)
            set_font(p.add_run(blk['text']), 'Times New Roman', '宋体', 10.5)
        elif blk['t'] == 'bullet':
            style = 'List Bullet 2' if blk.get('level', 1) >= 2 else 'List Bullet'
            p = doc.add_paragraph(style=style)
            p.paragraph_format.line_spacing = 1.25
            p.paragraph_format.space_after = Pt(2)
            set_font(p.add_run(blk['text']), 'Times New Roman', '宋体', 10.5)
        elif blk['t'] == 'caption':
            p = doc.add_paragraph()
            p.alignment = WD_ALIGN_PARAGRAPH.CENTER
            p.paragraph_format.space_before = Pt(4)
            p.paragraph_format.space_after = Pt(6)
            set_font(p.add_run(blk['text']), 'Times New Roman', '楷体', 9.5, bold=True)
        elif blk['t'] == 'image':
            path = (Path(img_base) / blk['path']).resolve()
            if path.exists():
                p = doc.add_paragraph()
                p.alignment = WD_ALIGN_PARAGRAPH.CENTER
                p.paragraph_format.space_before = Pt(2)
                run = p.add_run()
                run.add_picture(str(path), width=Cm(15.6))
            else:
                p = doc.add_paragraph()
                set_font(p.add_run(f'[缺失图片: {blk["path"]}]'), 'Times New Roman', '宋体', 9,
                         color=RGBColor(0xFF, 0, 0))
        elif blk['t'] == 'table':
            add_table(doc, blk['rows'])
            doc.add_paragraph().paragraph_format.space_after = Pt(2)
        elif blk['t'] == 'pagebreak':
            doc.add_page_break()

    doc.save(out_path)
    print('saved', out_path)


if __name__ == '__main__':
    # args: out.docx part_title part_subtitle header imgbase md1 [md2 ...]
    out = sys.argv[1]
    part_title = sys.argv[2]
    part_subtitle = sys.argv[3]
    header = sys.argv[4]
    img_base = sys.argv[5]
    mds = sys.argv[6:]
    build(mds, out, part_title, part_subtitle, header, img_base)
