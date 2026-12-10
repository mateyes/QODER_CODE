# -*- coding: utf-8 -*-
"""Pretty-print extracted elements of a page range for translation."""
import json
import sys

path = sys.argv[1]
start = int(sys.argv[2])
end = int(sys.argv[3])
maxlen = int(sys.argv[4]) if len(sys.argv) > 4 else 100000

pages = json.load(open(path, encoding='utf-8'))
buf = []
for p in pages:
    if not (start <= p['pno'] <= end):
        continue
    buf.append(f"## PAGE {p['pno']}")
    for e in p['elems']:
        t = e['type']
        if t == 'table':
            buf.append('[TABLE]' + ('(续)' if e.get('cont') else ''))
            for row in e['rows']:
                buf.append('  | ' + ' | '.join(c.replace('\n', ' ') for c in row))
        elif t == 'figure':
            buf.append(f"[FIGURE img/{e['image']}]")
        elif t == 'fig_caption':
            buf.append(f"[FIG_CAPTION] {e['text']}")
        elif t == 'table_caption':
            buf.append(f"[TABLE_CAPTION] {e['text']}")
        elif t in ('h1', 'h2', 'h3'):
            buf.append(f"[{t.upper()}] {e['text']}")
        elif t == 'bullet':
            buf.append(f"[BULLET] {e['text']}")
        else:
            buf.append(f"[PARA] {e['text']}")
out = '\n'.join(buf)
if len(out) > maxlen:
    out = out[:maxlen] + '\n...[TRUNCATED]'
print(out)
