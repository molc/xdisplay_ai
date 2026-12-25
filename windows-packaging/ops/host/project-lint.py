#!/usr/bin/env python3
"""Common-sense lint of a decoded Xdisplay project (.json, decrypted).

usage: project-lint.py <project.json> [--images <dir with page bg pngs>]   (prints a markdown report)
       project-lint.py --selftest

Checks: dead pages (unreachable from the start page), dead-end pages, dead buttons,
jumps whose button text names a different page / jump to self, widget types against
common sense (live readings frozen in static text, displays bound to nothing),
text contrast (WCAG), alignment / out-of-bounds / overlapping keys.
ponytail: heuristics only; the report is a list of things to look at in the simulator, not verdicts.
"""
import json, re, sys
from collections import defaultdict

BUTTONS = ('funcbutton', 'setbutton')
DISPLAYS = ('numerictext', 'progressbar', 'arc', 'status_graphictext', 'wordtext')
NAV_BACK = ('返回', '上一页', '后退')
NAV_HOME = ('主页', '首页', '主界面', '回到主页')


def widgets(page):
    for w in page.get('widget', []):
        for t, a in w.items():
            yield t, a


def label(a):
    return (a.get('it_map_up_text_context') or a.get('text_string') or a.get('text') or '').strip()


def wname(t, a):
    txt = label(a)
    return f"{t}「{a.get('name', '')}」" + (f"（字「{txt}」）" if txt else '') + f" @{a.get('x')},{a.get('y')} {a.get('width')}×{a.get('height')}"


def is_auto_row(a):  # 1×1 invisible key = auto page switch / condition row, not a user key
    return (a.get('width', 0) <= 2 and a.get('height', 0) <= 2) or a.get('effective_condition_switch') == 1


def does_something(t, a):
    if a.get('function_page_switch') == 1: return True
    if a.get('VAR_ID_WRITE', -1) not in (-1, None): return True
    if a.get('custom_setting_en') == 1 and a.get('custom_setting_content'): return True
    if a.get('function_key_switch') == 1 or a.get('function_var_transf_switch') == 1: return True
    if a.get('content_keyboard_bool_en') == 1: return True
    if t == 'setbutton' and (a.get('VAR_NAME_WRITE') or a.get('set_var_id', -1) not in (-1, None)): return True
    return False


def hex2rgb(c):
    c = (c or '').lstrip('#')
    if len(c) == 8: c = c[2:]  # ARGB
    return tuple(int(c[i:i + 2], 16) for i in (0, 2, 4)) if re.fullmatch(r'[0-9a-fA-F]{6}', c) else None


def contrast(c1, c2):
    def lum(rgb):
        ch = [v / 255 for v in rgb]
        ch = [v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4 for v in ch]
        return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2]
    a, b = sorted((lum(c1), lum(c2)), reverse=True)
    return (a + 0.05) / (b + 0.05)


def image_mean(images, name, box):
    if not images or not name: return None
    try:
        from PIL import Image  # optional; without it image backgrounds are just reported as unchecked
        im = Image.open(f'{images}/{name}').convert('RGB')
        x, y, w, h = box
        reg = im.crop((max(0, x), max(0, y), min(im.width, x + w), min(im.height, y + h)))
        px = [reg.getpixel((i, j)) for i in range(reg.width) for j in range(reg.height)][::max(1, reg.width * reg.height // 64)]
        return tuple(sum(p[i] for p in px) // len(px) for i in range(3))
    except Exception:
        return None


def lint(d, images=None):
    out = defaultdict(list)
    pages = {s['page']['id']: s['page'] for s in d['screen']}
    names = {pid: p.get('name', str(pid)) for pid, p in pages.items()}
    start = min(pages, key=lambda i: pages[i].get('pageid', i))
    edges = defaultdict(set)
    written = {a.get('VAR_ID_WRITE') for p in pages.values() for _, a in widgets(p)} - {-1, None}
    for pid, p in pages.items():
        if p.get('KEYBOARD') or pid >= 1000: continue  # ponytail: built-in keyboard templates (ids 1000+) are not generated content
        W, H = p.get('width', 0), p.get('height', 0)
        keys = []
        for t, a in widgets(p):
            where = f"「{names[pid]}」{wname(t, a)}"
            if t in BUTTONS:
                tgt = a.get('function_page_id') if a.get('function_page_switch') == 1 else None
                if tgt is not None:
                    if tgt not in pages: out['跳转'].append(f"{where} 跳到不存在的页 {tgt}")
                    else:
                        edges[pid].add(tgt)
                        txt, tname = label(a), names[tgt]
                        if tgt == pid and not is_auto_row(a): out['跳转'].append(f"{where} 跳回本页")
                        other = [n for q, n in names.items() if q != tgt and n and len(n) >= 2 and n in txt]
                        if other: out['跳转'].append(f"{where} 字里写的是「{other[0]}」，却跳到「{tname}」")
                        if any(k in txt for k in NAV_BACK) and pid == start:
                            out['跳转'].append(f"{where} 开机页上放了「返回」键（无处可返回），它跳到「{tname}」")
                        elif any(k in txt for k in NAV_BACK) and tgt == start:
                            out['跳转'].append(f"{where} 「返回」跳回开机页「{tname}」")
                        if any(k in txt for k in NAV_HOME) and tgt != start and not any(k in tname for k in NAV_HOME):
                            out['跳转'].append(f"{where} 写着回主页，却跳到「{tname}」")
                elif not is_auto_row(a) and not does_something(t, a):
                    out['死按钮'].append(f"{where} 按下什么都不做（不跳页、不写量、不发指令）")
                if not is_auto_row(a): keys.append(a)
            # widget type vs common sense
            txt = label(a)
            if t == 'statictext' and re.search(r'\d+(\.\d+)?\s*(℃|°C|%|％|bar|kPa|MPa|rpm|RPM|ml|mL|L|V|A|W|kW|Hz|秒|分钟|杯)(?![A-Za-z])', txt):
                out['控件类型'].append(f"{where} 像会变的读数，却是静态文本（不随变量变）")
            if t == 'statictext' and re.fullmatch(r'\d{1,2}:\d{2}(:\d{2})?', txt):
                out['控件类型'].append(f"{where} 像时间，却是静态文本")
            if t in DISPLAYS and a.get('VAR_ID_READ', -1) in (-1, None) and not a.get('VAR_NAME_READ'):
                out['控件类型'].append(f"{where} 显示件没接任何变量（永远不变）")
            if t == 'progressbar' and pid == start and a.get('VAR_ID_READ', -1) not in written:
                out['控件类型'].append(f"{where} 开机页进度条没有任何东西推它（没有计时器或键写这个量），永远是空的")
            if t == 'statictext' and txt and txt in {b.get('VAR_NAME_READ') for u, b in widgets(p) if u == 'wordtext'}:
                out['控件类型'].append(f"{where} 字就是旁边文字件的变量名「{txt}」，像把变量名当成了说明")
            # contrast
            fg = hex2rgb(a.get('it_map_up_text_color') or a.get('text_color'))
            if fg and txt:
                bg = hex2rgb(a.get('bg_color')) if a.get('bg_color') and a.get('fill_type', 1) != 0 else None
                if bg is None and t in BUTTONS and a.get('it_map_up_bg_fill_type') == 0: bg = hex2rgb(a.get('it_map_up_bg_fill_color'))
                if bg is None and t in BUTTONS and a.get('it_map_up_bg_fill_img_name'):
                    bg = image_mean(images, a['it_map_up_bg_fill_img_name'], (0, 0, a.get('width', 0), a.get('height', 0)))
                if bg is None:
                    bg = image_mean(images, p.get('BG_IMG_NAME'), (a.get('x', 0), a.get('y', 0), a.get('width', 0), a.get('height', 0))) if p.get('BG_MODE') == 1 else hex2rgb(p.get('BG_COLOR'))
                if bg is None:
                    out['对比度(未查)'].append(f"{where} 底是图，没给 --images，未量")
                else:
                    r = contrast(fg, bg); need = 3.0 if a.get('font_size', 0) >= 24 else 4.5
                    if r < need: out['对比度'].append(f"{where} 字色对底色 {r:.1f}:1（低于 {need}:1）")
            # bounds
            x, y, w, h = (a.get(k, 0) for k in ('x', 'y', 'width', 'height'))
            if W and (x < 0 or y < 0 or x + w > W or y + h > H):
                out['出界'].append(f"{where} 超出页面 {W}×{H}")
        # alignment among user keys: near-equal but not equal edges, uneven gaps, overlaps
        for i, a in enumerate(keys):
            for b in keys[i + 1:]:
                ax, ay, aw, ah = (a[k] for k in ('x', 'y', 'width', 'height'))
                bx, by, bw, bh = (b[k] for k in ('x', 'y', 'width', 'height'))
                same_row = abs((ay + ah / 2) - (by + bh / 2)) < min(ah, bh) / 2
                same_col = abs((ax + aw / 2) - (bx + bw / 2)) < min(aw, bw) / 2
                pair = f"「{names[pid]}」{wname('键', a)} 与 {wname('键', b)}"
                if same_row and 0 < abs(ay - by) <= 6: out['对齐'].append(f"{pair} 同一行，上沿差 {abs(ay - by)} 像素")
                if same_row and 0 < abs(ah - bh) <= 8: out['对齐'].append(f"{pair} 同一行，高度差 {abs(ah - bh)} 像素")
                if same_col and 0 < abs(ax - bx) <= 6: out['对齐'].append(f"{pair} 同一列，左沿差 {abs(ax - bx)} 像素")
                if ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah and not (aw >= W - 2 and ah >= H - 2) and not (bw >= W - 2 and bh >= H - 2):
                    out['重叠'].append(f"{pair} 两个键叠在一起")
        rows = defaultdict(list)
        for a in keys: rows[(round(a['y'] / 8), a['height'])].append(a)
        for row in rows.values():
            if len(row) >= 3:
                row.sort(key=lambda a: a['x']); gaps = [b['x'] - (a['x'] + a['width']) for a, b in zip(row, row[1:])]
                if max(gaps) - min(gaps) > 6: out['对齐'].append(f"「{names[pid]}」一行 {len(row)} 个键（{'、'.join(label(a) or a.get('name', '') for a in row)}）间距不等：{gaps}")
    # dead pages / dead ends
    seen, todo = {start}, [start]
    while todo:
        for q in edges[todo.pop()]:
            if q not in seen: seen.add(q); todo.append(q)
    for pid, p in pages.items():
        if p.get('KEYBOARD'): continue
        if pid not in seen: out['死页'].append(f"「{names[pid]}」从开机页「{names[start]}」点不到")
        elif not edges[pid] and len(pages) > 1: out['无出口页'].append(f"「{names[pid]}」进去后没有键能离开")
    return out


def report(out):
    order = ['死页', '无出口页', '死按钮', '跳转', '控件类型', '对比度', '对比度(未查)', '对齐', '重叠', '出界']
    lines = []
    for k in order:
        if out.get(k):
            lines.append(f"### {k}（{len(out[k])}）")
            lines += [f"- {m}" for m in out[k]]
    return '\n'.join(lines) or '（没查到问题）'


def selftest():
    def key(x, y, w, h, **kw): return {'funcbutton': dict(x=x, y=y, width=w, height=h, name='k', **kw)}
    pg = lambda i, n, ws, **kw: {'page': dict(id=i, pageid=i - 1, name=n, width=800, height=480, BG_MODE=0, BG_COLOR='#FFFFFF', widget=ws, **kw)}
    d = {'screen': [
        pg(1, '主页', [key(10, 10, 100, 40, function_page_switch=1, function_page_id=2, it_map_up_text_context='设置'),
                       key(120, 13, 100, 40, it_map_up_text_context='没用', text_color='#EEEEEE'),
                       {'statictext': dict(x=10, y=100, width=80, height=30, name='t', text_string='26 ℃', text_color='#000000')}]),
        pg(2, '设置', [key(10, 10, 100, 40, function_page_switch=1, function_page_id=1, it_map_up_text_context='返回')]),
        pg(3, '孤页', []),
        pg(4, '死胡同', [])]}
    d['screen'][0]['page']['widget'] += [{'progressbar': dict(x=0, y=400, width=800, height=20, name='pb', VAR_ID_READ=9)},
                                         {'wordtext': dict(x=300, y=200, width=200, height=40, name='w', VAR_ID_READ=1, VAR_NAME_READ='品牌名')},
                                         {'statictext': dict(x=300, y=250, width=200, height=30, name='s', text_string='品牌名')}]
    d['screen'][1]['page']['widget'].append(key(200, 10, 100, 40, function_page_switch=1, function_page_id=4, it_map_up_text_context='去设置'))
    out = lint(d)
    assert any('孤页' in m for m in out['死页']), out
    assert any('死胡同' in m for m in out['无出口页']), out
    assert any('没用' in m for m in out['死按钮']), out
    assert any('字里写的是「设置」' in m for m in out['跳转']), out
    assert any('26 ℃' in m for m in out['控件类型']), out
    assert any('上沿差 3' in m for m in out['对齐']), out
    assert any('没用' in m for m in out['对比度']), out
    assert any('进度条没有任何东西推它' in m for m in out['控件类型']), out
    assert any('变量名当成了说明' in m for m in out['控件类型']), out
    print('selftest ok')


if __name__ == '__main__':
    if sys.argv[1:] == ['--selftest']: selftest(); sys.exit(0)
    img = sys.argv[sys.argv.index('--images') + 1] if '--images' in sys.argv else None
    print(report(lint(json.load(open(sys.argv[1], encoding='utf-8')), img)))
