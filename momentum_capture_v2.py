"""Capture actual Momentum screens over USB, reject duplicates, preserve evidence.
No app data writes, no automated tapping. Python 3.9+; run from any folder.
"""
import argparse, collections, hashlib, json, os, pathlib, re, subprocess, tempfile, uuid, xml.etree.ElementTree as ET
from datetime import datetime
PACKAGE='com.example.momentum'
SECTIONS=('tasks','journals','rewards','productivity','instructions','settings')
KEYS=('text','content-desc','bounds','class','checked','selected','scrollable')
def load(p): return json.loads(p.read_text(encoding='utf-8-sig'))
def save(p,d):
    p.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(mode='w',encoding='utf-8',dir=p.parent,delete=False) as f:
        t=pathlib.Path(f.name); json.dump(d,f,ensure_ascii=False,indent=2); f.write('\n')
    try: os.replace(t,p)
    finally: t.unlink(missing_ok=True)
def digest(v): return hashlib.sha256(json.dumps(v,sort_keys=True,ensure_ascii=False).encode()).hexdigest()
def label(n): return n.get('content-desc') or n.get('text') or ''
def selected_tab(nodes):
    return next((label(n).split('\n')[0] for n in nodes if n.get('selected')=='true' and re.search(r'Tab \d of \d',label(n))),None)
def classify(nodes):
    labels=[label(n) for n in nodes]
    if 'Tasks' in labels and any(x.startswith('Task filters') for x in labels): return 'tasks'
    if 'Today' in labels and 'Next up' in labels and 'Add task' in labels: return 'today'
    if 'Plan' in labels and 'Agenda' in labels: return 'plan'
    if 'Productivity Trend Graph' in labels: return 'productivity'
    return 'unclassified'
def read_dates(nodes):
    dates=[]
    for n in nodes:
        try: dates.append(datetime.strptime(label(n),'%A, %B %d, %Y').date().isoformat())
        except ValueError: pass
    return sorted(set(dates))
def empty(s): return {'schema':1,'section':s,'captures':[],'records':[]}
def all_captures(folder):
    for s in SECTIONS:
        p=folder/(s+'.json')
        if p.exists():
            for c in load(p)['captures']: yield s,c
def audit(folder):
    groups=collections.defaultdict(list)
    for s,c in all_captures(folder): groups[digest(c['nodes'])].append((s,c['context'],c['id']))
    print('Captures:',sum(map(len,groups.values())),'Distinct:',len(groups))
    for items in groups.values():
        if len(items)>1: print('Duplicate group:',len(items),[(s,ctx) for s,ctx,_ in items])
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--out',type=pathlib.Path,required=True); p.add_argument('--adb',default='adb'); p.add_argument('--serial'); p.add_argument('--audit',action='store_true'); a=p.parse_args(); a.out=a.out.resolve()
    if a.audit: audit(a.out); return
    if (a.out/'.git').exists() or any((x/'.git').exists() for x in a.out.parents): p.error('Use an output folder outside your Git repository.')
    def adb(*args): return subprocess.run([a.adb]+(['-s',a.serial] if a.serial else [])+list(args),check=True,capture_output=True,timeout=60).stdout
    if not a.serial:
        ds=[x.split()[0] for x in adb('devices').decode().splitlines()[1:] if len(x.split())>=2 and x.split()[1]=='device']
        if len(ds)!=1: p.error('Connect exactly one authorized device or supply --serial.')
        a.serial=ds[0]
    if a.serial.startswith('emulator-'): p.error('Use original physical device.')
    for s in SECTIONS:
        f=a.out/(s+'.json')
        if not f.exists(): save(f,empty(s))
    print('Keep original Momentum open. Navigate manually; no taps are sent by this script.')
    while True:
        choice=input('\nSection (tasks/journals/rewards/productivity/instructions/settings), or q: ').strip().lower()
        if choice=='q': break
        if choice not in SECTIONS: continue
        input('Open the ACTUAL screen or detail page on phone, then press Enter: ')
        remote='/data/local/tmp/momentum-'+uuid.uuid4().hex+'.xml'
        try:
            adb('shell','uiautomator','dump',remote); raw=adb('exec-out','cat',remote)
            nodes=[{k:n.get(k,'') for k in KEYS} for n in ET.fromstring(raw).iter('node') if n.get('package')==PACKAGE and (n.get('text') or n.get('content-desc'))]
            if not nodes: print('REJECTED: No original Momentum UI labels.'); continue
            known=classify(nodes); tab=selected_tab(nodes); dates=read_dates(nodes)
            print('Detected:',known,'Tab:',tab,'Full date labels:',dates)
            if known in ('today','plan','tasks') and choice!='tasks' or known=='productivity' and choice!='productivity':
                print('REJECTED: wrong screen for selected section. Open actual section/details.'); continue
            h=digest(nodes); matches=[(s,c['context']) for s,c in all_captures(a.out) if digest(c['nodes'])==h]
            if matches: print('REJECTED: identical screen already captured:',matches); continue
            print('\n'.join(label(n) for n in nodes[:20]))
            ctx=input('Actual screen description/date (blank cancels): ').strip()
            if not ctx: continue
            expected=re.search(r'\b\d{4}-\d{2}-\d{2}\b',ctx)
            if expected and dates and expected.group() not in dates: print('REJECTED: supplied date disagrees with visible date.'); continue
            if expected and not dates: print('WARNING: date not verified from full date label. Check manually.')
            if input('Confirm screen and date match what you see [y/N]: ').lower()!='y': continue
            body={'context':ctx,'nodes':nodes}; ident=digest(body)
            # Keep original branch JSON schema; raw screenshots and XML are separate evidence.
            png=adb('exec-out','screencap','-p')
            if not png.startswith(b'\x89PNG\r\n\x1a\n'): raise ValueError('Invalid PNG from ADB')
            ev=a.out/'evidence'/ident; ev.mkdir(parents=True,exist_ok=True); (ev/'screen.xml').write_bytes(raw); (ev/'screen.png').write_bytes(png)
            file=a.out/(choice+'.json'); d=load(file); d['captures'].append({'id':ident,**body}); save(file,d)
            print('Saved',len(nodes),'nodes. Records still require verification/mapping.')
        except (OSError,subprocess.SubprocessError,ValueError,ET.ParseError) as e: print('Capture failed:',e)
        finally:
            try: adb('shell','rm','-f',remote)
            except (OSError,subprocess.SubprocessError): pass
    audit(a.out)
if __name__=='__main__': main()
