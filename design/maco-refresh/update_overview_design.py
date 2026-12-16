#!/usr/bin/env python3
"""Export the light/dark overview revision without overwriting prior native JSD exports."""
import json
from pathlib import Path
import build_design as design


def main():
    design.OUT = Path(__file__).resolve().parent / 'output/overview-storage'
    design.OUT.mkdir(parents=True, exist_ok=True)
    design.BASENAME = 'Maco-Overview-Unified-Storage'
    design.ARTS.clear()
    design.overview()
    dark = design.overview('16-dark-overview', True)
    dark.page = '04 · 深色与小组件'

    # This focused revision is a static handoff, not a partial working prototype.
    def remove_actions(node):
        node.pop('action', None)
        for child in node.get('children', []):
            remove_actions(child)
    for board in design.ARTS:
        remove_actions(board.root)
    design.generate_previews()
    design.write_sketch()
    manifest_path = design.OUT / 'manifest.json'
    manifest = json.loads(manifest_path.read_text())
    manifest.update(revision='2026-12-16', productionCodeChanged=True,
                    scope='Unified internal and external storage; aligned overview cards',
                    priorNativeJSDUnchanged=True, staticHandoff=True)
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
