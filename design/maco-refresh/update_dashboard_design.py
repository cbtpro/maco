#!/usr/bin/env python3
"""Editable light/dark dashboards and layout-editing handoff, with sample data only."""
import copy
import json
from pathlib import Path
import build_design as d


def edit_board(source, slug, section):
    b = d.Board(slug, '编辑布局', section, subtitle='网格吸附 · 调整顺序、宽度与显示状态 · 自动保存在本机')
    b.root['children'] = [node for node in b.root['children'] if node.get('name') not in ('Button/刷新', 'Button/⌘ K')]
    b.button(1190, 49, '完成布局', True, 198, source.slug)
    with b.card('Layout editor', 260, 142, 1136, 130):
        b.text(20, 16, '拖动卡片标题调整顺序，也可使用前后移动按钮。', 13, w=1080)
        for i, label in enumerate(['单列', '双列', '三列']):
            b.rect(20+i*80, 50, 76, 32, b.c['blueSoft'] if i == 1 else b.c['soft'], 8)
            b.text(20+i*80, 57, label, 12, w=76, align='center')
        b.text(284, 57, '□ 紧凑间距', 12, w=220)
        b.button(910, 48, '恢复默认布局', w=204)
        b.text(20, 98, '已隐藏的卡片：', 11, b.c['sub'], 160)
        b.text(180, 98, '+ '+('AI 额度与余额' if section == 'overview' else '资源概况'), 11, b.c['blue'], 500)
    cards = [n for n in source.root['children'] if n.get('name', '').startswith(('Storage volume / ', 'Disk / '))]
    for i, card in enumerate(cards):
        x = 260+i*578
        b.rect(x, 292, 558, 40, b.c['blueSoft'], 10, b.c['blue'])
        for yy in (305, 309, 313): b.line(x+12, yy, x+25, yy, b.c['sub'])
        b.text(x+34, 303, 'Macintosh HD' if i == 0 else 'WD_BLACK', 12, w=200)
        b.text(x+258, 303, '↑   ↓    整行宽度    隐藏', 12, b.c['blue'], 290)
        clone = copy.deepcopy(card)
        clone.update(x=x, y=344)
        def reseed(node):
            if node.get('id'): node['id'] = d.uid(slug+'/'+node['id'])
            for child in node.get('children', []): reseed(child)
        reseed(clone)
        b.root['children'].append(clone)
    return b


def main():
    d.OUT = Path(__file__).resolve().parent/'output/custom-dashboards'
    d.OUT.mkdir(parents=True, exist_ok=True)
    d.BASENAME = 'Maco-Custom-Dashboards'
    d.ARTS.clear()
    overview = d.overview()
    monitor = d.monitor()
    edit_board(overview, 'overview-edit', 'overview')
    edit_board(monitor, 'monitor-edit', 'monitor')
    dark = d.overview('16-dark-overview', True); dark.page = '04 · 深色与小组件'
    dark_monitor = d.monitor('dark-monitor', True); dark_monitor.page = '04 · 深色与小组件'
    for board in [overview, dark]: board.button(1040, 49, '编辑布局', w=136, action='overview-edit')
    for board in [monitor, dark_monitor]: board.button(1040, 49, '编辑布局', w=136, action='monitor-edit')
    slugs = {b.slug for b in d.ARTS}
    def valid_links(node):
        if node.get('action') not in slugs: node.pop('action', None)
        for child in node.get('children', []): valid_links(child)
    for board in d.ARTS: valid_links(board.root)
    d.generate_previews(); d.write_sketch()
    path = d.OUT/'manifest.json'
    manifest = json.loads(path.read_text())
    manifest.update(revision='2026-12-16', productionCodeChanged=True, scope='Shared editable dashboard grid',
                    priorNativeJSDUnchanged=True, prototypeScope='Board navigation only; sample data, no live operations')
    path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2))


if __name__ == '__main__': main()
