#!/usr/bin/env python3
"""Build an offline solar-term date table from Hong Kong Observatory's calendar tables.
Dates are civil dates in UTC+8; no runtime network access is needed.
"""
import concurrent.futures
import json
from pathlib import Path
import re
import subprocess

TERMS = '小寒 大寒 立春 雨水 驚蟄 春分 清明 穀雨 立夏 小滿 芒種 夏至 小暑 大暑 立秋 處暑 白露 秋分 寒露 霜降 立冬 小雪 大雪 冬至'.split()
CACHE = Path('/tmp/maco-hko-calendars')
CACHE.mkdir(exist_ok=True)

def fetch(year):
    path = CACHE / f'{year}.txt'
    url = f'https://www.hko.gov.hk/tc/gts/time/calendar/text/files/T{year}c.txt'
    if path.exists():
        text = path.read_text(encoding='utf-8-sig')
    else:
        text = subprocess.check_output(['curl', '--fail', '--silent', '--show-error', '--retry', '3',
                                        '--max-time', '30', url]).decode('utf-8-sig')
        path.write_text(text, encoding='utf-8')
    found = {}
    for line in text.splitlines():
        match = re.match(r'(\d{4})年(\d+)月(\d+)日\s+\S+\s+星期\S+\s+(\S+)\s*$', line)
        if match and match[4] in TERMS:
            found[match[4]] = f'{int(match[2]):02}-{int(match[3]):02}'
    if set(found) != set(TERMS):
        raise ValueError(f'{year}: expected 24 terms, found {len(found)} at {url}')
    return str(year), [found[term] for term in TERMS]

if __name__ == '__main__':
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as executor:
        values = dict(executor.map(fetch, range(1901, 2101)))
    destination = Path(__file__).resolve().parents[1] / 'Maco/Resources/solar-terms.json'
    destination.write_text('{\n' + ',\n'.join('  ' + json.dumps(year) + ': ' + json.dumps(dates) for year, dates in sorted(values.items())) + '\n}\n', encoding='utf-8')
    print(f'Wrote 24 terms × {len(values)} years to {destination}')
