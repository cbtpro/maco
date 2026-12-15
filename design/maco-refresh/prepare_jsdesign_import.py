#!/usr/bin/env python3
"""Create a separate, deterministic-ID Sketch edition for a new js.design import.

Geometry, text, styles, and prototype destinations remain unchanged. Every UUID
and page reference is rewritten consistently, including ZIP page filenames.
The initial full import produced an empty document; this edition imported all
ten pages. This is a compatibility workaround, not a diagnosis of vendor internals.
"""
import argparse
import json
import re
import uuid
import zipfile
from pathlib import Path

UUID = re.compile(r'^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$')


def convert(source: Path, target: Path):
    assert source.resolve() != target.resolve(), 'Use a separate output file'

    def remap(value):
        if isinstance(value, str):
            if UUID.fullmatch(value):
                return str(uuid.uuid5(uuid.NAMESPACE_URL, 'maco-complete-v2/' + value)).upper()
            if value.startswith('pages/') and UUID.fullmatch(value[6:]):
                return 'pages/' + remap(value[6:])
        if isinstance(value, list):
            return [remap(v) for v in value]
        if isinstance(value, dict):
            return {remap(k): remap(v) for k, v in value.items()}
        return value

    with zipfile.ZipFile(source) as incoming, zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED) as outgoing:
        for name in incoming.namelist():
            data = incoming.read(name)
            if name.endswith('.json'):
                data = json.dumps(remap(json.loads(data)), ensure_ascii=False, separators=(',', ':')).encode()
            if name.startswith('pages/') and name.endswith('.json'):
                name = 'pages/' + remap(Path(name).stem) + '.json'
            outgoing.writestr(name, data)
    with zipfile.ZipFile(target) as archive:
        assert archive.testzip() is None
        document = json.loads(archive.read('document.json'))
        for page in document['pages']:
            assert page['_ref'] + '.json' in archive.namelist()
    print(target)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('target', type=Path)
    args = parser.parse_args()
    convert(args.source, args.target)
