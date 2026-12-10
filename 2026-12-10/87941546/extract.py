# -*- coding: utf-8 -*-
"""Extract structured content (headings/paragraphs/tables/figures) from the 88SS1321 PDF."""
import json
import os
import re
import sys

import pymupdf

PDF = r'E:\器件\mavell\88SS1321_Product Specification-MV-S111799-00B.pdf'

WM_PAT = re.compile(r'g5iky7x9|EXASCEND|MARVELL CONFIDENTIAL|12167135')
FOOTER_PAT = re.compile(
    r'^(Copyright © 2020 Marvell|CONFIDENTIAL$|Doc No\. MV-S111799|February 12, 2020|'
    r'Document Classification:|MARVELL CONFIDENTIAL)', re.I)
PAGENO_PAT = re.compile(r'^\d+-\d+$')
TAB_CAP_PAT = re.compile(r'^Table \d+-\d+(\s{2,}|\s*\()')
FIG_CAP_PAT = re.compile(r'^Figure \d+-\d+(\s{2,}|$)')
BULLET_CHAR = '\uf06e'


def clean_text(text):
    t = text.strip()
    if not t or WM_PAT.search(t) or FOOTER_PAT.match(t) or PAGENO_PAT.match(t):
        return ''
    return t


def collect_items(page):
    """All cleaned spans on the page with geometry."""
    d = page.get_text('dict')
    items, bullets = [], []
    for b in d['blocks']:
        if b['type'] != 0:
            continue
        for l in b['lines']:
            spans = []
            for s in l['spans']:
                if not s['text'].strip():
                    continue
                if WM_PAT.search(s['text']):
                    continue
                if s['size'] >= 13.5 and 'Helvetica' in s['font']:
                    continue
                spans.append(s)
            if not spans:
                continue
            for s in spans:
                if BULLET_CHAR in s['text'] or s['text'].strip() == 'l':
                    bullets.append((s['bbox'][0], s['bbox'][1]))
                    continue
                t = clean_text(s['text'])
                if not t:
                    continue
                items.append(dict(text=t.strip(), x0=s['bbox'][0], x1=s['bbox'][2],
                                  y0=s['bbox'][1], y1=s['bbox'][3],
                                  size=s['size'], bold='Bold' in s['font']))
    return items, bullets


def group_rows(items):
    """Group spans into visual rows: same y-band, non-overlapping x, merged left-to-right."""
    items = sorted(items, key=lambda r: (round((r['y0'] + r['y1']) / 2, 1), r['x0']))
    rows = []
    for it in items:
        yc = (it['y0'] + it['y1']) / 2
        target = None
        for row in rows[-6:]:
            ry = (row['y0'] + row['y1']) / 2
            if abs(yc - ry) < 4.5 and (it['x0'] >= row['x1'] - 1 or it['x1'] <= row['x0'] + 1):
                target = row
                break
        if target is None:
            rows.append(dict(y0=it['y0'], y1=it['y1'], x0=it['x0'], x1=it['x1'], cells=[it]))
        else:
            target['cells'].append(it)
            target['y0'] = min(target['y0'], it['y0'])
            target['y1'] = max(target['y1'], it['y1'])
            target['x0'] = min(target['x0'], it['x0'])
            target['x1'] = max(target['x1'], it['x1'])
    rows.sort(key=lambda r: (round(r['y0'], 1), r['x0']))
    out = []
    for row in rows:
        cells = []
        for s in sorted(row['cells'], key=lambda c: c['x0']):
            if cells and s['x0'] - cells[-1]['x1'] < 2.5 and abs(s['size'] - cells[-1]['size']) < 1.0 \
                    and s['bold'] == cells[-1]['bold']:
                cells[-1]['text'] += s['text']
                cells[-1]['x1'] = s['x1']
            else:
                cells.append(dict(text=s['text'], x0=s['x0'], x1=s['x1'], y0=s['y0'], y1=s['y1'],
                                  size=s['size'], bold=s['bold']))
        text = ''.join(c['text'] for c in cells).strip()
        if not text:
            continue
        out.append(dict(y0=row['y0'], y1=row['y1'], x0=row['x0'], text=text,
                        size=max(c['size'] for c in cells),
                        bold=all(c['bold'] for c in cells),
                        cells=cells))
    return out


def cluster(xs, tol=7):
    xs = sorted(xs)
    out = []
    for x in xs:
        if not out or x - out[-1][-1] > tol:
            out.append([x])
        else:
            out[-1].append(x)
    return [sum(g) / len(g) for g in out]


def page_elements(page, pno, img_dir, cont_anchors=None):
    items, bullets = collect_items(page)
    n = len(items)
    if n == 0:
        # maybe an image-only page: render whole content area
        name = f'fig_p{pno:04d}_full.png'
        pix = page.get_pixmap(clip=pymupdf.Rect(66, 62, 546, 712), dpi=150)
        pix.save(os.path.join(img_dir, name))
        return [dict(type='figure', image=name)], None

    # figure detection: caption 'Figure X-Y' (caption sits ABOVE the diagram in this document)
    fig_caps = [it for it in items if FIG_CAP_PAT.match(it['text']) and it['size'] < 11]
    tab_caps = [it for it in items if TAB_CAP_PAT.match(it['text'])]

    ordered = sorted(items, key=lambda t: t['y0'])
    fig_imgs = []
    for fc in fig_caps:
        cap_bottom = fc['y1']
        # find next caption / prose / page end below the caption
        boundary = 704.0
        for it in ordered:
            if it['y0'] <= cap_bottom + 3 or it is fc:
                continue
            if FIG_CAP_PAT.match(it['text']) or TAB_CAP_PAT.match(it['text']):
                boundary = min(boundary, it['y0'] - 4)
                break
            if it['size'] >= 9.3 and it['x0'] <= 150:
                boundary = min(boundary, it['y0'] - 4)
                break
        y_top = cap_bottom + 5
        y_bot = boundary
        # fallback: caption below diagram (region above caption)
        if y_bot - y_top < 35:
            above = [it['y1'] for it in ordered if it['y1'] < fc['y0'] - 4]
            if above:
                y_top2 = max(above) + 6
                if fc['y0'] - 4 - y_top2 >= 35:
                    y_top, y_bot = y_top2, fc['y0'] - 4
        if y_bot - y_top >= 35:
            name = f'fig_p{pno:04d}_{int(fc["y0"])}.png'
            pix = page.get_pixmap(clip=pymupdf.Rect(64, y_top, 548, y_bot), dpi=170)
            pix.save(os.path.join(img_dir, name))
            fig_imgs.append((y_top - 4, y_bot + 2, name, fc['y0'], fc['text']))

    def in_fig(y):
        return any(a <= y < b for a, b, _, _, _ in fig_imgs)

    keep = [it for it in items if not in_fig(it['y0']) or FIG_CAP_PAT.match(it['text'])]
    rows = group_rows(keep)
    for r in rows:
        r['bullet'] = any(abs(bx - (r['x0'] - 18)) < 10 and abs(by - r['y0']) < 10 for bx, by in bullets)

    # header/footer removal
    rows = [r for r in rows if not (r['y1'] < 62 or r['y0'] > 712)]

    elems = []
    i = 0
    nrows = len(rows)
    last_table_anchors = None

    def row_is(r):
        cs = r['cells']
        return len(cs) >= 2 and any(b['x0'] - a['x1'] >= 18 for a, b in zip(cs, cs[1:]))

    def anchor_of(x, anchors):
        for a in anchors:
            if abs(x - a) <= 8:
                return a
        return None

    while i < nrows:
        r = rows[i]
        txt = r['text']
        if TAB_CAP_PAT.match(txt) and (r['bold'] or 'continued' in txt):
            elems.append(dict(type='table_caption', text=txt))
            # collect table region after the caption
            j = i + 1
            region = []
            prose_x = None
            while j < nrows:
                rr = rows[j]
                if (rr['bold'] and (TAB_CAP_PAT.match(rr['text']) or FIG_CAP_PAT.match(rr['text']))) \
                        or rr['size'] >= 12.0:
                    break
                region.append(rr)
                j += 1
            # classify region lines by column anchors
            row_lines = [rr for rr in region if row_is(rr)]
            anchors = cluster([c['x0'] for rr in row_lines for c in rr['cells']], 7) if row_lines else []
            if anchors:
                a0 = anchors[0]
                # rows before the first col-0 row belong to the header band
                first_row_idx = None
                for idx, rr in enumerate(region):
                    if any(abs(c['x0'] - a0) <= 6 for c in rr['cells']):
                        first_row_idx = idx
                        break
                if first_row_idx is None:
                    first_row_idx = 0
                tbl_rows = []
                header_cells = {}
                for rr in region[:first_row_idx]:
                    for c in rr['cells']:
                        k = min(range(len(anchors)), key=lambda t: abs(c['x0'] - anchors[t]))
                        header_cells[k] = (header_cells.get(k, '') + ' ' + c['text']).strip()
                region = region[first_row_idx:]
                cur = None
                tail_consumed = 0
                for idx_t, rr in enumerate(region):
                    cs = rr['cells']
                    if row_is(rr):
                        is_new = any(abs(c['x0'] - a0) <= 6 for c in cs)
                        if is_new or cur is None:
                            cur = ['' for _ in anchors]
                            for c in cs:
                                k = min(range(len(anchors)), key=lambda t: abs(c['x0'] - anchors[t]))
                                cur[k] = (cur[k] + ' ' + c['text']).strip() if cur[k] else c['text']
                            tbl_rows.append(cur)
                        else:
                            allin = all(anchor_of(c['x0'], anchors) is not None for c in cs)
                            if not allin:
                                break
                            for c in cs:
                                k = min(range(len(anchors)), key=lambda t: abs(c['x0'] - anchors[t]))
                                cur[k] = (cur[k] + ' ' + c['text']).strip() if cur[k] else c['text']
                    else:
                        # single-cell line: assign by anchor or prose or header band
                        if tbl_rows and abs(rr['x0'] - a0) <= 6:
                            cur = ['' for _ in anchors]
                            cur[0] = rr['text']
                            tbl_rows.append(cur)
                        elif anchor_of(rr['x0'], anchors) is not None:
                            k = min(range(len(anchors)), key=lambda t: abs(rr['x0'] - anchors[t]))
                            if tbl_rows:
                                cur[k] = (cur[k] + ' ' + rr['text']).strip() if cur[k] else rr['text']
                            else:
                                header_cells[k] = (header_cells.get(k, '') + ' ' + rr['text']).strip()
                        elif rr['x0'] > a0 + 25 and not rr['bold'] and len(rr['text']) > 40:
                            break  # prose paragraph after table
                        else:
                            if tbl_rows:
                                cur[0] = (cur[0] + ' ' + rr['text']).strip() if cur[0] else rr['text']
                            else:
                                header_cells[0] = (header_cells.get(0, '') + ' ' + rr['text']).strip()
                    tail_consumed = idx_t + 1
                if header_cells and tbl_rows:
                    for k, v in header_cells.items():
                        if k < len(tbl_rows[0]):
                            if k == 0:
                                tbl_rows[0][0] = (v + ' ' + tbl_rows[0][0]).strip()
                            elif tbl_rows[0][k]:
                                tbl_rows[0][k] = (v + ' ' + tbl_rows[0][k]).strip()
                            else:
                                tbl_rows[0][k] = v
                if len(tbl_rows) >= 2:
                    maxc = max(len(x) for x in tbl_rows)
                    elems.append(dict(type='table', rows=tbl_rows))
                    last_table_anchors = anchors
                    i = i + 1 + first_row_idx + tail_consumed
                    continue
            i += 1
            continue
        if FIG_CAP_PAT.match(txt) and r['size'] < 11:
            elems.append(dict(type='fig_caption', text=txt))
            for a, b, name, cap_y, cap_text in fig_imgs:
                if abs(cap_y - r['y0']) < 3:
                    elems.append(dict(type='figure', image=name))
                    break
            i += 1
            continue
        if r['size'] >= 30:
            i += 1
            continue
        if r['size'] >= 14.5 and r['bold']:
            elems.append(dict(type='h1', text=txt))
            i += 1
            continue
        if 12.0 <= r['size'] < 14.5 and r['bold']:
            j = i + 1
            while j < nrows and abs(rows[j]['size'] - r['size']) < 0.6 and rows[j]['bold'] \
                    and rows[j]['y0'] - rows[j - 1]['y1'] < 16:
                txt += ' ' + rows[j]['text']
                j += 1
            elems.append(dict(type='h2', text=txt))
            i = j
            continue
        if 9.4 <= r['size'] < 12.0 and r['bold'] and re.match(r'^\d+(\.\d+)+\s', txt):
            j = i + 1
            while j < nrows and abs(rows[j]['size'] - r['size']) < 0.6 and rows[j]['bold'] \
                    and rows[j]['y0'] - rows[j - 1]['y1'] < 16:
                txt += ' ' + rows[j]['text']
                j += 1
            elems.append(dict(type='h3', text=txt))
            i = j
            continue
        # table continuation without caption
        if row_is(r) and cont_anchors:
            cs = r['cells']
            if all(anchor_of(c['x0'], cont_anchors) is not None for c in cs):
                a0 = cont_anchors[0]
                tbl = []
                cur = None
                while i < nrows:
                    rr = rows[i]
                    cs2 = rr['cells']
                    if rr['size'] >= 12 or (rr['bold'] and (TAB_CAP_PAT.match(rr['text']) or FIG_CAP_PAT.match(rr['text']))):
                        break
                    if row_is(rr) and all(anchor_of(c['x0'], cont_anchors) is not None for c in cs2):
                        is_new = any(abs(c['x0'] - a0) <= 6 for c in cs2)
                        if is_new or cur is None:
                            cur = ['' for _ in cont_anchors]
                            for c in cs2:
                                k = min(range(len(cont_anchors)), key=lambda t: abs(c['x0'] - cont_anchors[t]))
                                cur[k] = (cur[k] + ' ' + c['text']).strip() if cur[k] else c['text']
                            tbl.append(cur)
                        else:
                            for c in cs2:
                                k = min(range(len(cont_anchors)), key=lambda t: abs(c['x0'] - cont_anchors[t]))
                                cur[k] = (cur[k] + ' ' + c['text']).strip() if cur[k] else c['text']
                        i += 1
                    elif len(cs2) == 1 and anchor_of(rr['x0'], cont_anchors) is not None:
                        k = min(range(len(cont_anchors)), key=lambda t: abs(rr['x0'] - cont_anchors[t]))
                        if cur is not None:
                            cur[k] = (cur[k] + ' ' + rr['text']).strip() if cur[k] else rr['text']
                        i += 1
                    elif len(cs2) == 1 and rr['x0'] <= a0 + 12:
                        cur[0] = (cur[0] + ' ' + rr['text']).strip() if cur[0] else rr['text']
                        i += 1
                    else:
                        break
                if len(tbl) >= 1:
                    elems.append(dict(type='table', rows=tbl, cont=True))
                continue
        # merge figure images that come before this element position
        # (figures rendered above were removed; re-add them when passing their y)
        # paragraphs
        para_cells = [txt]
        j = i + 1
        while j < nrows:
            nxt = rows[j]
            if nxt['bold'] or nxt['size'] >= 12.0 or row_is(nxt) or nxt.get('bullet') \
                    or TAB_CAP_PAT.match(nxt['text']) or FIG_CAP_PAT.match(nxt['text']):
                break
            if nxt['y0'] - rows[j - 1]['y1'] > 6 or abs(nxt['x0'] - r['x0']) > 40:
                break
            para_cells.append(nxt['text'])
            j += 1
        text = ''
        for ln in para_cells:
            if text.endswith('-'):
                text = text[:-1] + ln
            else:
                text = (text + ' ' + ln) if text else ln
        elems.append(dict(type='bullet' if r.get('bullet') else 'para', text=text))
        i = j
    return elems, last_table_anchors


def main():
    start = int(sys.argv[1])
    end = int(sys.argv[2])
    out = sys.argv[3]
    img_dir = os.path.join(os.path.dirname(out), 'img')
    os.makedirs(img_dir, exist_ok=True)
    doc = pymupdf.open(PDF)
    pages = []
    cont = None
    nfig = 0
    for pno in range(start, end + 1):
        elems, cont = page_elements(doc[pno - 1], pno, img_dir, cont)
        nfig += sum(1 for e in elems if e['type'] == 'figure')
        pages.append(dict(pno=pno, elems=elems))
    with open(out, 'w', encoding='utf-8') as f:
        json.dump(pages, f, ensure_ascii=False, indent=1)
    total = sum(len(p['elems']) for p in pages)
    print(f'pages {start}-{end}: {total} elements, {nfig} figures -> {out}')


if __name__ == '__main__':
    main()
