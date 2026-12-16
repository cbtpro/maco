#!/usr/bin/env python3
"""Read-only checks for an AppStore archive or exported .app. Never signs or uploads."""
import argparse
import json
import plistlib
import re
import subprocess
from pathlib import Path


def run(*args):
    return subprocess.check_output(args, stderr=subprocess.STDOUT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', type=Path)
    parser.add_argument('--require-distribution', action='store_true')
    args = parser.parse_args()
    root = args.path.resolve()
    app = root / 'Products/Applications/Maco.app' if root.suffix == '.xcarchive' else root
    if app.suffix != '.app' or not app.is_dir():
        parser.error('Expected a .xcarchive containing Maco.app or an exported .app')
    run('/usr/bin/codesign', '--verify', '--deep', '--strict', '--verbose=2', str(app))
    bundles = [app] + sorted(p for p in app.rglob('*') if p.suffix in ('.app', '.appex', '.xpc') and p.is_dir())
    problems, report = [], []
    parent = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    version = parent['CFBundleVersion']
    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', version):
        problems.append('CFBundleVersion must contain one to three dot-separated integers')
    team = None
    bundled_executables = set()
    for bundle in bundles:
        info = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
        identifier = info['CFBundleIdentifier']
        bundled_executables.add(bundle / 'Contents/MacOS' / info['CFBundleExecutable'])
        if bundle != app and not identifier.startswith(parent['CFBundleIdentifier'] + '.'):
            problems.append(f'{identifier}: identifier is not prefixed by parent app')
        if info.get('CFBundleVersion') != version or info.get('CFBundleShortVersionString') != parent['CFBundleShortVersionString']:
            problems.append(f'{identifier}: embedded version differs from app')
        manifest = bundle / 'Contents/Resources/PrivacyInfo.xcprivacy'
        if not manifest.is_file():
            problems.append(f'{identifier}: privacy manifest missing')
        else:
            privacy = plistlib.loads(manifest.read_bytes())
            if privacy.get('NSPrivacyTracking') is not False:
                problems.append(f'{identifier}: unexpected tracking declaration')
    for path in sorted(app.rglob('*')):
        if not path.is_file() or path.is_symlink():
            continue
        # Check executable magic rather than traversing enormous resource files with `file`.
        with path.open('rb') as stream:
            magic = stream.read(4)
        if magic not in (b'\xcf\xfa\xed\xfe', b'\xce\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf'):
            continue
        description = run('/usr/bin/file', '-b', str(path)).decode()
        if 'executable' not in description and 'bundle' not in description:
            continue
        signature = run('/usr/bin/codesign', '-d', '--entitlements', ':-', str(path))
        start = signature.find(b'<?xml')
        end = signature.find(b'</plist>', start)
        entitlements = plistlib.loads(signature[start:end + 8]) if start >= 0 and end >= 0 else {}
        details = run('/usr/bin/codesign', '-dvv', str(path)).decode()
        relative = str(path.relative_to(app))
        if not entitlements.get('com.apple.security.app-sandbox'):
            problems.append(f'{relative}: sandbox disabled')
        if any(entitlements.get(key) for key in ('com.apple.security.get-task-allow', 'get-task-allow', 'com.apple.security.cs.disable-library-validation')):
            problems.append(f'{relative}: debug or library-validation bypass entitlement')
        if 'runtime' not in details:
            problems.append(f'{relative}: hardened runtime missing')
        found = re.search(r'^TeamIdentifier=(.+)$', details, re.MULTILINE)
        current_team = found.group(1) if found else None
        if team is None:
            team = current_team
        if current_team != team or not current_team:
            problems.append(f'{relative}: signing team missing or inconsistent')
        if path not in bundled_executables:
            sandbox_keys = {key for key in entitlements if key.startswith('com.apple.security.')}
            if sandbox_keys != {'com.apple.security.app-sandbox', 'com.apple.security.inherit'} or not entitlements.get('com.apple.security.inherit'):
                problems.append(f'{relative}: command-line tool must inherit sandbox with exactly two sandbox entitlements')
        if args.require_distribution and not re.search(r'^Authority=(Apple Distribution:|3rd Party Mac Developer Application:)', details, re.MULTILINE):
            problems.append(f'{relative}: not signed for App Store distribution')
        report.append({'executable': relative, 'sandbox': entitlements.get('com.apple.security.app-sandbox', False),
                       'inherit': entitlements.get('com.apple.security.inherit', False), 'team': current_team})
    if not report:
        problems.append('No Mach-O executables inspected')
    print(json.dumps({'app': str(app), 'version': version, 'bundles': len(bundles), 'executables': report,
                      'distributionRequired': args.require_distribution, 'problems': problems}, indent=2, ensure_ascii=False))
    return bool(problems)


if __name__ == '__main__':
    raise SystemExit(main())
