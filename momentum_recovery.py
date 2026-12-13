#!/usr/bin/env python3
"""Read-only UI evidence collector for Momentum via authorized USB ADB.
No app installation, uninstallation, reset, root, database access or automatic taps.
Only launches the app, captures the foreground UI and performs user-approved vertical swipes.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from datetime import datetime

PACKAGE = 'com.example.momentum'
SECTIONS = ['Dashboard', 'Year view', 'Month view', 'Week view', 'Day view',
            'Streak', 'Tasks', 'Daily Journal', 'Instructions', 'Goals',
            'Reward Money', 'Motivation', 'Productivity Timeline', 'Reports',
            'Log & Earn', 'Settings', 'Journeys', 'Attachments and other detail screens']
BOUNDS = re.compile(r'^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$')
PNG = b'\x89PNG\r\n\x1a\n'


def stamp():
    return datetime.now().astimezone().isoformat(timespec='seconds')


def slug(s):
    return re.sub(r'[^a-zA-Z0-9]+', '_', s).strip('_').lower() or 'screen'


def digest(b):
    return hashlib.sha256(b).hexdigest()


def write_json(path, value):
    temp = path.with_suffix(path.suffix + '.tmp')
    temp.write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding='utf-8')
    temp.replace(path)


def locate_adb():
    path = shutil.which('adb')
    if path:
        return path
    for base in (os.getenv('ANDROID_SDK_ROOT'), os.getenv('ANDROID_HOME'),
                 str(Path(os.getenv('LOCALAPPDATA', str(Path.home()))) / 'Android' / 'Sdk')):
        if base:
            for name in ('adb.exe', 'adb'):
                p = Path(base) / 'platform-tools' / name
                if p.is_file():
                    return str(p)
    raise RuntimeError('ADB not found. Add Android SDK platform-tools to PATH or use --adb.')


class ADB:
    def __init__(self, exe, serial=None):
        self.exe = exe
        result = self._run(['devices', '-l'], selected=False).decode(errors='replace')
        devices = [line.split()[:2] for line in result.splitlines()
                   if len(line.split()) >= 2 and line.split()[1] in ('device', 'unauthorized', 'offline')]
        ready = [x[0] for x in devices if x[1] == 'device']
        if serial and serial not in ready:
            raise RuntimeError('Requested device is not authorized/online. Check adb devices -l.')
        if not serial and len(ready) != 1:
            raise RuntimeError('Connect and authorize exactly one device, or pass --serial.\n' + result)
        self.serial = serial or ready[0]

    def _run(self, args, selected=True):
        cmd = [self.exe] + (['-s', self.serial] if selected else []) + args
        result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=45)
        if result.returncode:
            raise RuntimeError('ADB command failed: ' + ' '.join(args) + '\n' + result.stderr.decode(errors='replace'))
        return result.stdout

    def run(self, *args):
        return self._run(list(args))

    def hierarchy(self, package):
        remote = f'/data/local/tmp/momentum_recovery_{os.getpid()}_{time.time_ns()}.xml'
        try:
            self.run('shell', 'uiautomator', 'dump', remote)
            raw = self.run('exec-out', 'cat', remote)
        finally:
            try:
                self.run('shell', 'rm', '-f', remote)
            except Exception:
                print('Warning: temporary UI XML could not be removed from device.')
        root = ET.fromstring(raw)
        top = root.find('node')
        if top is None or top.get('package') != package:
            raise RuntimeError(f'Wrong foreground screen: {top.get("package") if top is not None else "unknown"}. Open original Momentum, close system popups, and retry.')
        return raw, root


def rows_from(root, package):
    rows = []
    for node in root.iter('node'):
        if node.get('package') != package or node.get('password') == 'true':
            continue
        rows.append({k: node.get(k, '') for k in ('text', 'content-desc', 'resource-id', 'class', 'bounds', 'clickable', 'scrollable', 'checked', 'selected')})
    return rows


def signature(rows):
    # Only use readable UI content and geometry; repeated pages are retained as evidence.
    values = [(r['text'], r['content-desc'], r['bounds']) for r in rows if r['text'] or r['content-desc']]
    return digest(json.dumps(values, ensure_ascii=False).encode('utf-8')) if values else None


def scroll_regions(rows):
    regions = []
    for r in rows:
        m = BOUNDS.fullmatch(r['bounds'])
        if r['scrollable'] != 'true' or not m:
            continue
        x1,y1,x2,y2 = map(int, m.groups())
        if x2-x1 >= 100 and y2-y1 >= 150:
            regions.append((x1,y1,x2,y2))
    return sorted(set(regions), key=lambda b: (b[2]-b[0])*(b[3]-b[1]), reverse=True)


class Collector:
    def __init__(self, adb, package, output, max_pages):
        self.adb, self.package, self.output, self.max_pages = adb, package, output, max_pages
        output.mkdir(parents=True, exist_ok=False)
        self.report = {'package': package, 'started_at': stamp(), 'limitations': 'UI evidence only; not a Hive backup. Hidden data and attachments may be missing. Coverage is user reviewed.', 'sections': {s: {'status': 'not_started', 'captures': []} for s in SECTIONS}}
        self.save()

    def save(self):
        write_json(self.output / 'recovery_report.json', self.report)

    def capture(self, section, label):
        raw, root = self.adb.hierarchy(self.package)
        rows = rows_from(root, self.package)
        screenshot = self.adb.run('exec-out', 'screencap', '-p')
        if not screenshot.startswith(PNG) or not screenshot.endswith(b'IEND\xaeB`\x82'):
            raise RuntimeError('Screenshot is not a complete PNG. Retry capture.')
        entry = self.report['sections'][section]
        folder = self.output / slug(section) / f'{len(entry["captures"])+1:04d}_{slug(label)[:64]}'
        folder.mkdir(parents=True, exist_ok=False)
        (folder / 'screen.xml').write_bytes(raw)
        (folder / 'screen.png').write_bytes(screenshot)
        write_json(folder / 'ui_records.json', rows)
        lines = [r[k] for r in rows for k in ('text', 'content-desc') if r[k].strip()]
        (folder / 'visible_text.txt').write_text('\n'.join(lines) + '\n', encoding='utf-8')
        sig = signature(rows)
        record = {'captured_at': stamp(), 'label': label, 'folder': str(folder.relative_to(self.output)), 'nodes': len(rows), 'text_entries': len(lines), 'ui_signature': sig, 'xml_sha256': digest(raw), 'png_sha256': digest(screenshot)}
        entry['captures'].append(record)
        entry['status'] = 'captured_needs_review'
        self.save()
        print(f'  Saved {folder.relative_to(self.output)} ({len(lines)} text entries)')
        return rows, sig

    def scroll(self, section, label):
        rows, sig = self.capture(section, label + '_page_01')
        regions = scroll_regions(rows)
        if not regions or sig is None:
            print('No usable accessible scroll region/text found. Scroll manually and use capture.')
            return
        print('Accessible scroll regions (x1, y1, x2, y2):')
        for i, b in enumerate(regions, 1):
            print(f'  {i}: {b}')
        choice = input('Select the CONTENT list region for vertical swipes (Enter cancels): ').strip()
        if not choice.isdigit() or not 1 <= int(choice) <= len(regions):
            return
        region = regions[int(choice)-1]
        if input('Confirm vertical scrolling only in this list, away from editable controls [y/N]: ').strip().lower() != 'y':
            return
        seen = {sig}
        for page in range(2, self.max_pages + 1):
            # Recheck the foreground UI and chosen region immediately before every swipe.
            _, root = self.adb.hierarchy(self.package)
            current = rows_from(root, self.package)
            if region not in scroll_regions(current):
                print('Scroll region changed; stopping automatic scroll. Continue manually.')
                break
            x1,y1,x2,y2 = region
            x = (x1+x2)//2
            start = y1 + int((y2-y1)*0.78)
            end = y1 + int((y2-y1)*0.30)
            self.adb.run('shell','input','swipe',str(x),str(start),str(x),str(end),'650')
            time.sleep(1)
            _, sig = self.capture(section, f'{label}_page_{page:02d}')
            if not sig or sig in seen:
                print('Repeated/no accessible text detected. Stopping; check for more records manually.')
                break
            seen.add(sig)
        else:
            print('Reached page limit. Use another scroll batch if more records remain.')

    def run(self):
        self.adb.run('shell', 'monkey', '-p', self.package, '-c', 'android.intent.category.LAUNCHER', '1')
        time.sleep(2)
        print('\nOriginal app launched. Navigate manually; no automatic taps or data edits.\n')
        for idx, section in enumerate(SECTIONS, 1):
            print(f'\n[{idx}/{len(SECTIONS)}] {section}')
            print('Open this section in Momentum. For calendars, visit each historical date/detail screen yourself.')
            while True:
                choice = input('  [c]apture current screen  [s]croll & capture  [n]ext section  [k]skip  [q]uit: ').strip().lower()
                if choice == 'q':
                    return
                if choice == 'k':
                    if not self.report['sections'][section]['captures']:
                        self.report['sections'][section]['status'] = 'skipped'
                    self.save()
                    break
                if choice == 'n':
                    self.save()
                    break
                if choice not in ('c','s'):
                    continue
                label = input('  Label/date/detail (optional): ').strip() or section
                try:
                    if choice == 'c':
                        self.capture(section, label)
                    else:
                        self.scroll(section, label)
                except (RuntimeError, ET.ParseError, subprocess.TimeoutExpired, OSError) as e:
                    print(f'Capture failed: {e}\nNo app data was cleared. Retry or move to another screen.')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--adb', help='Path to adb executable')
    p.add_argument('--serial', help='ADB device serial if multiple devices are connected')
    p.add_argument('--package', default=PACKAGE)
    p.add_argument('--output', type=Path, default=Path.home() / 'Momentum-Recovery')
    p.add_argument('--max-pages', type=int, default=25, help='Maximum captures per scroll batch (default: 25)')
    args = p.parse_args()
    if not 1 <= args.max_pages <= 250:
        p.error('--max-pages must be between 1 and 250')
    collector = None
    try:
        adb = ADB(args.adb or locate_adb(), args.serial)
        paths = adb.run('shell','pm','path',args.package).decode(errors='replace')
        if 'package:' not in paths:
            raise RuntimeError('Original app package not found on the selected phone.')
        output = args.output / datetime.now().strftime('session_%Y%m%d_%H%M%S_%f')
        collector = Collector(adb, args.package, output, args.max_pages)
        print('Recovery directory:', output)
        collector.run()
    except (KeyboardInterrupt, EOFError):
        print('\nStopped by user; existing captures remain saved.')
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as e:
        print('ERROR:', e, file=sys.stderr)
        return 1
    finally:
        if collector:
            collector.report['ended_at'] = stamp()
            collector.save()
            captured = sum(bool(s['captures']) for s in collector.report['sections'].values())
            print(f'\nSections with captures: {captured}/{len(SECTIONS)} (not proof of complete recovery)')
            print('Report:', collector.output / 'recovery_report.json')
            print('Keep the original app installed. These files contain private data; store securely.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
