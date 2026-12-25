#!/usr/bin/env python3
"""Common-sense lint of a decoded Xdisplay project (.json, decrypted).

usage: project-lint.py <project.json> [--images <dir with page bg pngs>] [--vars <decoded var/data_var.json>]   (prints a markdown report)
       project-lint.py --selftest

Checks: dead pages (unreachable from the start page), dead-end pages, dead buttons,
jumps whose button text names a different page / jump to self, widget types against
common sense (live readings frozen in static text, displays bound to nothing),
whole-project wiring (orphan variables, keys whose value nobody shows, the same quantity on two pages
on two different variables, values that overflow a 16-bit signed display),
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


def text_width(txt, fs, ls=0):  # ponytail: CJK ≈ 1 em, others ≈ 0.5 em; real font metrics would need the font file
    return sum(fs if ord(c) >= 0x2E80 else fs * 0.5 for c in txt) + ls * max(0, len(txt) - 1)


def choose_groups(page):
    """keys on one page writing the same variable with different values = a choose-one group"""
    g = defaultdict(list)
    for t, a in widgets(page):
        if t in BUTTONS and a.get('VAR_ID_WRITE', -1) not in (-1, None) and a.get('touch_write_value') is not None and a.get('assign_type') != 'assign_step':
            g[a['VAR_ID_WRITE']].append(a)
    return {v: ks for v, ks in g.items() if len(ks) >= 2 and len({k['touch_write_value'] for k in ks}) >= 2}


def overlaps(a, b):
    return a['x'] < b['x'] + b['width'] and b['x'] < a['x'] + a['width'] and a['y'] < b['y'] + b['height'] and b['y'] < a['y'] + a['height']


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


def near_label(page, a):
    """the static caption closest above / left of a widget (within one card)"""
    best = None
    for u, b in widgets(page):
        if u != 'statictext' or not re.search(r'[\u4e00-\u9fff]{2}', label(b)) or b is a: continue  # units like 「%」「℃」 are not captions
        dx, dy = a.get('x', 0) - b.get('x', 0), a.get('y', 0) - b.get('y', 0)
        if -40 <= dy <= 90 and -60 <= dx <= 260:
            d = abs(dx) + abs(dy)
            if best is None or d < best[0]: best = (d, label(b))
    return best and best[1]


def wiring(pages, names, vars_, out):
    reads, writes, label_vars = defaultdict(list), defaultdict(list), defaultdict(set)
    for pid, p in pages.items():
        if p.get('KEYBOARD') or pid >= 1000: continue
        for t, a in widgets(p):
            r, w = a.get('VAR_ID_READ', -1), a.get('VAR_ID_WRITE', -1)
            if r not in (-1, None): reads[r].append((pid, t, a))
            if w not in (-1, None): writes[w].append((pid, t, a))
            if t in ('numerictext', 'progressbar', 'arc') and r not in (-1, None):
                cap = near_label(p, a)
                if cap: label_vars[cap].add((r, names[pid]))
            # 16-bit signed overflow: 40000 in a 2-byte signed display shows as -25536
            if a.get('READWRITE_VAR_DECL_SIZE') == 2 and a.get('READWRITE_VAR_DECL_TYPE') == 2 and t == 'numerictext':
                v = vars_.get(r, {})
                big = [x for x in (v.get('VAR_DEF_VALUE'), a.get('content_value')) if str(x or '').lstrip('-').isdigit() and int(x) > 32767]
                big += [k['step_max'] for _, kt, k in writes.get(r, []) if str(k.get('step_max', '')).isdigit() and int(k['step_max']) > 32767]
                if big: out['数值范围'].append(f"「{names[pid]}」{wname(t, a)} 按 16 位有符号显示，但值会到 {max(int(x) for x in big)}，超过 32767 会显示成负数")
    for vid, v in vars_.items():
        if vid not in reads and vid not in writes:
            out['孤立变量'].append(f"变量「{v.get('VAR_NAME')}」({v.get('VAR_ADDR')}) 没有任何控件读或写它")
    for vid, ws in writes.items():
        if vid not in reads and any(t in BUTTONS and not is_auto_row(a) for _, t, a in ws):
            keys = '、'.join(label(a) or a.get('name', '') for _, t, a in ws if t in BUTTONS)
            out['各自为营'].append(f"键（{keys}）写变量「{(vars_.get(vid) or {}).get('VAR_NAME') or ws[0][2].get('VAR_NAME_WRITE') or vid}」，但哪一页都没有控件显示它，按了看不到回应")
    for cap, vs in label_vars.items():
        if len({v for v, _ in vs}) > 1 and len({pg for _, pg in vs}) > 1:
            out['各自为营'].append(f"「{cap}」在 {'、'.join(sorted({pg for _, pg in vs}))} 各用了不同的变量，同一个量没关联起来")


def lint(d, images=None, vars_=None):
    out = defaultdict(list)
    pages = {s['page']['id']: s['page'] for s in d['screen']}
    names = {pid: p.get('name', str(pid)) for pid, p in pages.items()}
    start = min(pages, key=lambda i: pages[i].get('pageid', i))
    edges = defaultdict(set)
    navs, titles = {}, {}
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
            if t == 'statictext' and re.fullmatch(r'-?\d{2,}(\.\d+)?|\d+\.\d+', txt):
                out['控件类型'].append(f"{where} 是一个数，却是静态文本（该是值的要绑变量）")
            if t == 'statictext' and re.fullmatch(r'\d{1,2}:\d{2}(:\d{2})?', txt):
                out['控件类型'].append(f"{where} 像时间，却是静态文本")
            if t in DISPLAYS and a.get('VAR_ID_READ', -1) in (-1, None) and not a.get('VAR_NAME_READ'):
                out['控件类型'].append(f"{where} 显示件没接任何变量（永远不变）")
            if t == 'progressbar' and pid == start and a.get('VAR_ID_READ', -1) not in written:
                out['控件类型'].append(f"{where} 开机页进度条没有任何东西推它（没有计时器或键写这个量），永远是空的")
            if t == 'statictext' and txt and (txt in {b.get('VAR_NAME_READ') for u, b in widgets(p) if u == 'wordtext'}
                                              or re.fullmatch(r'(进度条|文本|文字|按钮|按键|数字|图片|控件|标签|变量)\d*', txt)):
                out['控件类型'].append(f"{where} 字「{txt}」是变量名或控件名，像占位说明没换成真内容")  # numeric labels (设定温度 over its number) are fine, so only text displays / bars
            fs = a.get('font_size', 0)
            if txt and fs and t in ('statictext',) + BUTTONS and a.get('width', 0) > 2:
                if text_width(txt, fs, a.get('text_letter_space', 0)) > a['width'] * 1.1:
                    out['截断'].append(f"{where} 字约 {text_width(txt, fs, a.get('text_letter_space', 0)):.0f} 像素宽，框只有 {a['width']}，可能被截断")
                if a.get('height', 0) and a['height'] < fs * 0.95:
                    out['截断'].append(f"{where} 字高 {fs}，框只有 {a['height']} 高")
            if txt and fs and fs < 14 and W >= 480:
                out['字号'].append(f"{where} 字号 {fs}，在 {W}×{H} 屏上太小")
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
        for var, ks in choose_groups(p).items():
            faces = [a for u, a in widgets(p) if u == 'status_graphictext' and a.get('VAR_ID_READ') == var]
            vals = {k['touch_write_value'] for k in ks}
            for k in ks:
                face = next((f for f in faces if overlaps(f, k)), None)
                kw = f"「{names[pid]}」{wname('键', k)}"
                if not face:
                    out['互斥'].append(f"{kw} 是几选一（写同一个量）的一颗，但没有状态显示，按下后不会亮")
                    continue
                look = {str(e.get('STATUSIMGTXT_VALUE')): (e.get('STATUSIMGTXT_BG_NAME'), e.get('STATUSIMGTXT_BG_COLOR'), e.get('STATUSIMGTXT_FT_COLOR')) for e in face.get('m_maptable_arry', [])}
                me = look.get(str(k['touch_write_value']))
                if me is None or any(look.get(str(v)) == me for v in vals - {k['touch_write_value']}):
                    out['互斥'].append(f"{kw} 选中和没选中时长得一样（状态显示没给它单独的样子）")
            if any(ks):
                hits = []
                for u, a in widgets(p):
                    near = ' '.join(label(b) for v, b in widgets(p) if v == 'statictext' and abs(b.get('y', 0) - a.get('y', 0)) < 60 and abs(b.get('x', 0) - a.get('x', 0)) < 200)
                    if re.search(r'当前|实时|剩余|累计|已用|状态|读数', near): continue  # ponytail: wording guess for device-fed readings; report-only heuristic
                    if u == 'numerictext' and a.get('VAR_ID_READ', -1) not in written: hits.append(a)
                if 0 < len(hits) <= 3:
                    out['联动'] += [f"「{names[pid]}」{wname('numerictext', a)} 这页有几选一，但这个数没有任何东西改它（选项→数值没联动？）" for a in hits]
                elif hits:  # many fixed numbers on one page reads like a price list, so one line
                    out['联动'].append(f"「{names[pid]}」这页有几选一，{len(hits)} 个数都没有东西改它（像固定价目 / 参数，确认该不该随选项变）")
                break
        navs[pid] = {k: (a['x'], a['y']) for k, a in ((label(a), a) for a in keys) if any(n in k for n in NAV_BACK + NAV_HOME)}
        heads = [a for u, a in widgets(p) if u == 'statictext' and a.get('y', 99) < 70 and label(a)]
        if heads: titles[pid] = max(heads, key=lambda a: a.get('font_size', 0))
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
                levels = sorted({round(g / 4) for g in gaps})  # two gap sizes = keys grouped in cards, that is a layout, not a slip
                if max(gaps) - min(gaps) > 6 and len(levels) > 2: out['对齐'].append(f"「{names[pid]}」一行 {len(row)} 个键（{'、'.join(label(a) or a.get('name', '') for a in row)}）间距不等：{gaps}")
    spots = defaultdict(dict)
    for pid, nv in navs.items():
        for k, xy in nv.items(): spots[k][pid] = xy
    for k, per in spots.items():
        if len(per) >= 2 and max(abs(a[0] - b[0]) + abs(a[1] - b[1]) for a in per.values() for b in per.values()) > 8:
            out['风格'].append(f"「{k}」键在各页位置不一：" + '，'.join(f"{names[q]} @{x},{y}" for q, (x, y) in per.items()))
    if len(titles) >= 2:
        fz = {names[q]: (a.get('font_size'), a.get('x')) for q, a in titles.items()}
        if len({v[0] for v in fz.values()}) > 1 or max(v[1] for v in fz.values()) - min(v[1] for v in fz.values()) > 8:
            out['风格'].append('各页标题字号 / 位置不一：' + '，'.join(f"{n} 字号{f} @x{x}" for n, (f, x) in fz.items()))
    wiring(pages, names, {int(v['VAR_ID']): v for v in (vars_ or []) if str(v.get('VAR_ID', '')).isdigit()}, out)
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
    order = ['死页', '无出口页', '死按钮', '跳转', '互斥', '联动', '各自为营', '孤立变量', '数值范围', '控件类型', '对比度', '对比度(未查)', '截断', '字号', '对齐', '重叠', '出界', '风格']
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
                                         {'statictext': dict(x=300, y=250, width=200, height=30, name='s', text_string='品牌名')},
                                         {'statictext': dict(x=16, y=20, width=80, height=36, name='h', text_string='主页', font_size=28)}]
    opt = lambda x, v, **kw: key(x, 300, 100, 40, VAR_ID_WRITE=7, touch_write_value=v, **kw)
    d['screen'][1]['page']['widget'] += [opt(10, 0, it_map_up_text_context='甲'), opt(120, 1, it_map_up_text_context='乙'),
                                         {'status_graphictext': dict(x=10, y=300, width=100, height=40, name='f', VAR_ID_READ=7, m_maptable_arry=[
                                             {'STATUSIMGTXT_VALUE': '0', 'STATUSIMGTXT_BG_NAME': 'on.png'}, {'STATUSIMGTXT_VALUE': '1', 'STATUSIMGTXT_BG_NAME': 'on.png'}])},
                                         {'numerictext': dict(x=300, y=360, width=80, height=30, name='n', VAR_ID_READ=8)},
                                         {'statictext': dict(x=300, y=420, width=40, height=30, name='long', text_string='很长很长的字', font_size=20)},
                                         {'statictext': dict(x=20, y=20, width=80, height=30, name='tiny', text_string='小', font_size=10)},
                                         {'statictext': dict(x=20, y=440, width=80, height=30, name='num', text_string='25.0')}]
    d['screen'][1]['page']['widget'].append(key(200, 10, 100, 40, function_page_switch=1, function_page_id=4, it_map_up_text_context='去设置'))
    d['screen'][0]['page']['widget'] += [
        {'statictext': dict(x=500, y=100, width=80, height=26, name='c1', text_string='目标温度')},
        {'numerictext': dict(x=500, y=130, width=80, height=30, name='n1', VAR_ID_READ=20, READWRITE_VAR_DECL_SIZE=2, READWRITE_VAR_DECL_TYPE=2, content_value='40000')},
        key(600, 300, 80, 40, VAR_ID_WRITE=21, it_map_up_text_context='启动')]
    d['screen'][1]['page']['widget'] += [
        {'statictext': dict(x=500, y=100, width=80, height=26, name='c2', text_string='目标温度')},
        {'numerictext': dict(x=500, y=130, width=80, height=30, name='n2', VAR_ID_READ=22)}]
    out = lint(d, vars_=[{'VAR_ID': '30', 'VAR_NAME': '没人用', 'VAR_ADDR': '0030'}])
    assert any('25.0' in m and '静态文本' in m for m in out['控件类型']), out
    assert any('没人用' in m for m in out['孤立变量']), out
    assert any('启动' in m and '看不到回应' in m for m in out['各自为营']), out
    assert any('「目标温度」' in m and '没关联' in m for m in out['各自为营']), out
    assert any('40000' in m for m in out['数值范围']), out
    assert any('孤页' in m for m in out['死页']), out
    assert any('死胡同' in m for m in out['无出口页']), out
    assert any('没用' in m for m in out['死按钮']), out
    assert any('字里写的是「设置」' in m for m in out['跳转']), out
    assert any('26 ℃' in m for m in out['控件类型']), out
    assert any('上沿差 3' in m for m in out['对齐']), out
    assert any('没用' in m for m in out['对比度']), out
    assert any('乙' in m and '不会亮' in m for m in out['互斥']), out
    assert any('甲' in m and '长得一样' in m for m in out['互斥']), out
    assert any('没联动' in m for m in out['联动']), out
    assert any('很长很长' in m for m in out['截断']), out
    assert any('字号 10' in m for m in out['字号']), out
    assert any('标题' in m for m in out['风格']), out
    assert any('进度条没有任何东西推它' in m for m in out['控件类型']), out
    assert any('像占位说明' in m for m in out['控件类型']), out
    print('selftest ok')


if __name__ == '__main__':
    if sys.argv[1:] == ['--selftest']: selftest(); sys.exit(0)
    arg = lambda f: sys.argv[sys.argv.index(f) + 1] if f in sys.argv else None
    vs = json.load(open(arg('--vars'), encoding='utf-8')) if arg('--vars') else None
    print(report(lint(json.load(open(sys.argv[1], encoding='utf-8')), arg('--images'), vs)))
