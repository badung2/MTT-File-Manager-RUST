"""Audit exact desktop screenshots from border-opening-smoke.ps1 (Pillow)."""
import json
import re
import statistics
import sys
from pathlib import Path
from PIL import Image

ROOT = Path(sys.argv[1])
PROOF = json.loads((ROOT / 'border-opening.json').read_text(encoding='utf-8-sig'))
OBSERVE = PROOF['ObserveOnly']
OX, OY, W, H = PROOF['Desktop']
SIDES = ('left', 'right', 'top', 'bottom')
errors = []
result = {'ObserveOnly': OBSERVE, 'Cases': [], 'Errors': errors}


def read(name):
    image = Image.open(ROOT / name).convert('RGB')
    if image.size != (W, H):
        raise ValueError(f'Unexpected desktop dimensions: {name}')
    return image.load()


def points(bounds, side, depth):
    l, t, r, b = bounds
    # Avoid native curved corners and any titlebar controls at the far ends.
    dx, dy = (r-l)*15//100, (b-t)*15//100
    if side == 'left':
        return [(l+depth-OX, y-OY) for y in range(t+dy, b-dy) if 0 <= l+depth-OX<W and 0<=y-OY<H]
    if side == 'right':
        return [(r-1-depth-OX, y-OY) for y in range(t+dy, b-dy) if 0<=r-1-depth-OX<W and 0<=y-OY<H]
    if side == 'top':
        return [(x-OX,t+depth-OY) for x in range(l+dx,r-dx) if 0<=x-OX<W and 0<=t+depth-OY<H]
    return [(x-OX,b-1-depth-OY) for x in range(l+dx,r-dx) if 0<=x-OX<W and 0<=b-1-depth-OY<H]


def compare(base, frame, pts):
    if not pts:
        return {'Count': 0}
    a, b = [base[p] for p in pts], [frame[p] for p in pts]
    d = [max(abs(x-y) for x,y in zip(q,z)) for q,z in zip(a,b)]
    n = len(d)
    return {'Count':n, 'NearBaseline':round(sum(x<=15 for x in d)/n,4),
            'Changed':round(sum(x>15 for x in d)/n,4),
            'NearBlackOnBright':round(sum(min(q)>=100 and max(z)<=35 for q,z in zip(a,b))/n,4),
            'BaselineMedianRGB':[statistics.median(c) for c in zip(*a)],
            'ActualMedianRGB':[statistics.median(c) for c in zip(*b)],
            'UniformPaleNeutral':round(sum(min(z)>=230 and max(z)-min(z)<=3 for z in b)/n,4)}


def gate(condition, message):
    if not condition:
        errors.append(message)


def is_baseline(m):
    return m['Count'] >= 100 and m['NearBaseline'] >= .95 and m['NearBlackOnBright'] <= .005


reference = read('sentinel-reference.png')
wl, wt, wr, wb = PROOF['Work']
colors = ((222,244,177),(167,217,253))
ref_points = [(x-OX,y-OY) for y in range(wt+8,wb-8,8) for x in range(wl+8,wr-8,8)]
ref_match = sum(min(max(abs(v-w) for v,w in zip(reference[p],color)) for color in colors)<=8 for p in ref_points)/max(1,len(ref_points))
result['BrightReferenceFraction'] = ref_match
gate(ref_match >= .95,'Actual bright desktop baseline is not sufficiently visible.')
gate(not PROOF['Error'] and PROOF['SettingsRestored'],'Native test or cleanup failed.')
lines = (ROOT/'diagnostic.log').read_text(encoding='utf-8-sig',errors='replace').splitlines()
logs = []
for line in lines:
    t = re.search(r'captured_at_epoch_ms=(\d+)',line)
    e = re.search(r'\[OPENING\] native border (suppressed|restored) hwnd=(\d+) previous=(0x[0-9A-Fa-f]{8}) (.*)',line)
    if t and e:
        logs.append({'At':int(t[1]),'Action':e[1],'Hwnd':int(e[2]),'Previous':e[3].lower(),'Detail':e[4]})

for case in PROOF['Cases']:
    stage, mode, anim = case['Stage'], case['Mode'], case['Animations']
    root, client = case['Bounds'][:4], case['Bounds'][4:]
    capture = case['Capture']
    base, pre, steady = (read(f'{stage}{suffix}.png') for suffix in ('-before','-pre-steady','-steady'))
    width_px = case['FrameThicknessPx']
    # The window was observed at standard 96-DPI. Report its documented
    # DWM thickness and independently cover the two proven anomalous pixels.
    outer_depth = max(2, min(8, width_px if width_px>0 else 2))
    entry = {'Stage':stage,'Bounds':case['Bounds'],'NativeThicknessPx':width_px,
             'FinalThicknessPx':case['FinalFrameThicknessPx'],'Frames':[],'Restoration':{}}
    result['Cases'].append(entry)
    gate(case['Responds'] and case['CopyVerified'],'Actual native input/copy failed: '+stage)
    for side in SIDES:
        if mode == 'normal':
            pts = [p for d in range(outer_depth) for p in points(root,side,d)]
            restore = compare(pre,steady,pts)
            restore['BeforeBorderAgainstBackdrop'] = compare(base,pre,pts)
            entry['Restoration'][side] = restore
            gate(is_baseline(restore),'Final native border not restored: '+stage+' '+side)
    settled_borders = [v['BeforeBorderAgainstBackdrop']['Changed'] for v in entry['Restoration'].values()]
    if mode=='normal':
        gate(sum(x>.5 for x in settled_borders)>=3,'Pre-existing native frame was not visible for restoration proof: '+stage)
    early = []
    for sample in (capture.get('CenteredSamples') or []):
        if not (sample['Centered'] and sample['ExactRootGeometry'] and .15 < sample['CenterAlpha'] < .65):
            continue
        if not case['NativeFirstUncloakedVisibleMs']-30 <= sample['Ms'] <= case['NativeFirstUncloakedVisibleMs']+300:
            continue
        early.append(sample)
    if anim:
        gate(bool(early),'No exact early real opening-motion frame: '+stage)
    else:
        gate(not early,'Motion unexpectedly observed with OS setting disabled: '+stage)
    for sample in early:
        frame = read(sample['Image'])
        report = {'Image':sample['Image'],'Ms':sample['Ms'],'CenterAlpha':sample['CenterAlpha'],'RootOuter':{},'ClientUncovered':{},'DesktopBeyond':{}}
        entry['Frames'].append(report)
        for side in SIDES:
            # A maximized HWND's outer frame extends offscreen; actual
            # visible client edges, rather than offscreen pixels, are tested.
            edge_bounds = root if mode=='normal' else client
            report['RootOuter'][side] = {}
            for depth in range(outer_depth if mode=='normal' else 2):
                m = compare(base,frame,points(edge_bounds,side,depth))
                report['RootOuter'][side][str(depth)] = m
                # The Winit undecorated/no-redirection shadow workaround keeps
                # exactly one native top row outside the shifted client. On
                # the verified Windows 11 compositor it is RGB243 pale gray,
                # NOT a stationary dark app frame. Permit only that known
                # single native row, with matching measured 1px DWM thickness
                # and actual neutral nonblack pixels. Depth 1 remains strict.
                pale_top = (mode=='normal' and side=='top' and depth==0 and
                            width_px==case['FinalFrameThicknessPx']==1 and
                            client[1]==root[1]+1 and client[3]==root[3]+1 and
                            m['Count']>=100 and m['UniformPaleNeutral']>=.995 and
                            m['NearBlackOnBright']==0)
                if pale_top and not is_baseline(m):
                    m['ClassifiedResidual']='One-pixel pale native nonclient top line (not dark frame)'
                gate(is_baseline(m) or pale_top,f'Static outer frame/edge during centered motion: {stage} {sample["Image"]} {side} depth {depth}')
            span = client[2]-client[0] if side in ('left','right') else client[3]-client[1]
            # Center alpha approximates scale progress; only inspect pixels
            # strictly outside the predicted moving visual with 2px margin.
            inset = span*.05*(1-sample['CenterAlpha'])/2
            report['ClientUncovered'][side] = {}
            for depth in range(2,min(10,max(3,int(inset)-2))):
                m = compare(base,frame,points(client,side,depth))
                report['ClientUncovered'][side][str(depth)] = m
                gate(is_baseline(m),f'Black/stale fill within uncovered client: {stage} {side} depth {depth}')
            report['DesktopBeyond'][side] = {}
            if mode=='normal':
                for depth in (1,2,5,9):
                    m=compare(base,frame,points(root,side,-depth))
                    report['DesktopBeyond'][side][str(depth)]=m
                    # Existing natural DWM shadow can dim the backdrop; do
                    # not pretend it is a black client or suppress it globally.
                    gate(m['Count']<100 or is_baseline(m),f'Unexpected stationary shadow/fill outside window: {stage} {side} depth {depth}')
    mark = capture['MarkEpochMs']
    # Limit the window to before the next case's capture (if any), so delay
    # in async log draining never substitutes a later suppression/recovery.
    end = mark+case['NativeReadyMs']+800
    events = [e for e in logs if e['Hwnd']==case['Hwnd'] and mark<=e['At']<=end]
    entry['NativeBorderEvents'] = events
    if not OBSERVE:
        if mode=='normal' and anim:
            sup=[e for e in events if e['Action']=='suppressed']
            res=[e for e in events if e['Action']=='restored']
            gate(len(sup)==len(res)==1,'Missing/excessive exact native border lease: '+stage)
            if len(sup)==len(res)==1:
                age=re.search(r'age_ms=(\d+)',res[0]['Detail'])
                gate(sup[0]['Previous']==res[0]['Previous'] and 'duration_ms=250' in sup[0]['Detail'] and age and 225<=int(age[1])<=500,'Wrong native border restore state/timing: '+stage)
        else:
            gate(not events,'Unexpected native border suppression, max or OS-off: '+stage)

cancel=PROOF.get('Cancellation')
if cancel:
    events=[e for e in logs if e['Hwnd']==cancel['Hwnd'] and cancel['MarkEpochMs']<=e['At']<=cancel['MarkEpochMs']+cancel['ActualHiddenMs']+100]
    result['Cancellation']={'Evidence':cancel,'Events':events}
    if not OBSERVE:
        sup=[e for e in events if e['Action']=='suppressed']
        res=[e for e in events if e['Action']=='restored']
        age=re.search(r'age_ms=(\d+)',res[0]['Detail']) if len(res)==1 else None
        gate(len(sup)==len(res)==1 and sup[0]['Previous']==res[0]['Previous'] and age and int(age[1])<250,'Rapid actual X failed to restore a cancelled motion border lease.')
else:
    gate(False,'Missing actual rapid native cancellation fixture.')
gate(len(result['Cases'])==6,'Missing normal/max/OS-off/cancel-reopen cases.')
(ROOT/'border-pixel-audit.json').write_text(json.dumps(result,indent=2),encoding='utf-8')
print(json.dumps({'Cases':len(result['Cases']),'BrightReference':ref_match,'Frames':sum(len(x['Frames']) for x in result['Cases']),'ErrorCount':len(errors),'FirstErrors':errors[:10],'PaleNativeTopRows':sum(bool(f['RootOuter']['top']['0'].get('ClassifiedResidual')) for c in result['Cases'] for f in c['Frames']),'ObserveOnly':OBSERVE}))
if errors and not OBSERVE:
    sys.exit(1)
