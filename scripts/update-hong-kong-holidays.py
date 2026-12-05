#!/usr/bin/env python3
"""Merge Hong Kong government's official 1823 public holidays into the offline table.
Public Sundays follow weekend highlighting; never infer make-up workdays.
"""
import datetime
import json
from pathlib import Path
import subprocess

URL = 'https://www.1823.gov.hk/common/ical/sc.json'


def parse(data):
    calendars = json.loads(data.decode('utf-8-sig'))['vcalendar']
    if len(calendars) != 1 or calendars[0]['calscale'] != 'GREGORIAN':
        raise ValueError('Expected one Gregorian calendar')
    years = {}
    for event in calendars[0]['vevent']:
        for field in ['dtstart', 'dtend']:
            if event[field][1] != {'value': 'DATE'}:
                raise ValueError('Expected civil dates')
        start = datetime.datetime.strptime(event['dtstart'][0], '%Y%m%d').date()
        end = datetime.datetime.strptime(event['dtend'][0], '%Y%m%d').date()
        if end - start != datetime.timedelta(days=1) or not 1901 <= start.year <= 2100:
            raise ValueError('Invalid holiday range')
        name = event['summary']
        record = years.setdefault(str(start.year), {'source': URL, 'days': {}})
        if not name or len(name) > 40 or start.isoformat() in record['days']:
            raise ValueError('Invalid or duplicate holiday')
        record['days'][start.isoformat()] = {'kind': 'rest', 'name': name}
    if not years or any(not 17 <= len(record['days']) <= 30 for record in years.values()):
        raise ValueError('Incomplete yearly list')
    return years


if __name__ == '__main__':
    data = subprocess.check_output(['curl', '--fail', '--silent', '--show-error', '--max-time', '15', URL])
    years = parse(data)
    destination = Path(__file__).resolve().parents[1] / 'Maco/Resources/hong-kong-holidays.json'
    existing = json.loads(destination.read_text()) if destination.exists() else {}
    existing.update(years)
    temporary = destination.with_suffix('.tmp')
    temporary.write_text(json.dumps(dict(sorted(existing.items())), ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    temporary.replace(destination)
    print('Updated official Hong Kong public holidays:', ', '.join(sorted(years)))
