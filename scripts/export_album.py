"""Single-preset mastering from explicit local files. Never modifies a previous export."""
from datetime import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from concurrent.futures import ThreadPoolExecutor
from threading import Lock
from finishing import FORMATS as OUTPUTS, deliver, highpass, resolve_target
from ingest import FORMATS, Stopped, digest, emit, decode
from master import controls, render, windows
from measure import ROOT, probe

PRESETS = {'natural': ('自然補正', 1.0), 'strong': ('強め補正', 1.75), 'maximum': ('最高補正', 2.5)}

def allocate(parent, label):
    if not parent.is_dir():
        raise ValueError('アウトプット先のフォルダを選び直してください')
    stem = datetime.now().strftime('%Y-%m-%d %H%M%S') + ' ' + label
    for i in range(10000):
        directory = parent / (stem if not i else f'{stem} ({i+1})')
        try:
            directory.mkdir()
            return directory
        except FileExistsError:
            continue
    raise ValueError('新しい保存フォルダを作成できません')

def leaf(name):
    name = re.sub(r'[/\\:\x00-\x1f]', '_', name).strip(' .')
    return name.encode('utf-8')[:192].decode('utf-8','ignore') or 'Track'

def library_tags():
    # Local comparison catalogs can supply missing music tags.
    path = ROOT / 'analysis/library.json'
    if not path.exists():
        return {}
    return {t['sha']:t for t in json.loads(path.read_text())}

def source_for(path, work, catalog):
    info=probe(path)
    tags={k.lower():str(v) for k,v in info.get('format',{}).get('tags',{}).items()}
    _,x,cover=decode(path,work,info)
    if catalog and (not tags.get('album') or not tags.get('artist')):
        record=catalog.get(digest(path))
        if record:
            tags.setdefault('album',record['album'])
            tags.setdefault('title',record['title'])
            if record.get('track'): tags.setdefault('track',str(record['track']))
            fallback=ROOT/record['outputs'][0]['path']
            if fallback.is_file() and not tags.get('artist'):
                tags['artist']=probe(fallback)['format'].get('tags',{}).get('artist','')
            art=ROOT/record.get('cover','')
            if cover is None and art.is_file(): cover=art
    tags.setdefault('title',path.stem)
    tags.setdefault('album',path.parent.name or 'Music')
    return x,tags,cover

def export_one(path, dest, preset, catalog, stage, target, hpf, fmt, reference_lufs):
    if not path.is_file() or path.suffix.lower() not in FORMATS:
        raise ValueError('ファイルが見つからないか、未対応の形式です')
    label,strength=PRESETS[preset]
    with tempfile.TemporaryDirectory(dir=dest.parent,prefix='.working-') as tmp:
        stage('音源を読み込み中',.03)
        x,tags,artwork=source_for(path,Path(tmp),catalog)
        stage('高域と低域を調整中',.24)
        if hpf: x=highpass(x)
        y=render(x,controls(windows(x)),strength)
        del x
        stage('音量調整・書き出し・検証中',.55)
        tags['album']+=' ['+label+']'
        track=Path(tmp)/('render'+dest.suffix)
        stats,_,reduction,_=deliver(y,track,tags,artwork,target,fmt,reference_lufs)
        stage('保存中',.97)
        dest.touch(exist_ok=False)
        try: os.replace(track,dest)
        except Exception:
            dest.unlink(missing_ok=True)
            raise
        return stats,reduction

def workers(files):
    # Budget for the decoded source, overlapping FFT windows, peak envelope and re-decode.
    available=os.sysconf('SC_PHYS_PAGES')*os.sysconf('SC_PAGE_SIZE') if 'SC_PHYS_PAGES' in os.sysconf_names else 0
    if available<=0:
        try: available=int(subprocess.check_output(['sysctl','-n','hw.memsize']))
        except (OSError,ValueError,subprocess.CalledProcessError): available=8*1024**3
    return min(len(files),max(1,min(4,(os.cpu_count() or 2)//2,available//(6*1024**3))))

def export(paths,destination,preset,cancel=None,*,target=-17.5,hpf=False,fmt='alac',jobs=None,reference_lufs=None):
    goal=resolve_target(target,reference_lufs)
    if preset not in PRESETS or not paths or fmt not in OUTPUTS:
        raise ValueError('曲と書き出し設定を確認してください')
    files=list(dict.fromkeys(Path(f).resolve() for f in paths))
    catalog=library_tags()
    folder=allocate(Path(destination).resolve(),f"{PRESETS[preset][0]} {goal:g} LUFS {fmt.upper()}")
    total=len(files)
    names=set()
    destinations=[]
    import unicodedata
    for path in files:
        stem=leaf(path.stem)
        number=1
        while True:
            name=stem+('' if number==1 else f' ({number})')+'.'+OUTPUTS[fmt][0]
            key=unicodedata.normalize('NFC',name).casefold()
            if key not in names: break
            number+=1
        names.add(key)
        destinations.append(folder/name)
    fractions=[0.]*total
    lock=Lock()
    count=min(workers(files),jobs or 4)
    emit('start',total=total,key=str(folder))
    def cancelled(): return cancel and cancel.exists()
    def worker(i):
        path=files[i]
        def report(kind,fraction,message,**extra):
            with lock:
                fractions[i]=fraction
                emit(kind,index=i+1,total=total,name=path.name,message=message,
                     progress=sum(fractions)/total,**extra)
        def stage(message,fraction):
            if cancelled(): raise Stopped()
            report('progress',fraction,message)
        try:
            if cancelled(): return
            m,reduction=export_one(path,destinations[i],preset,catalog,stage,target,hpf,fmt,reference_lufs)
            report('saved',1.,f"{m['lufs']:.1f} LUFS · {m['tp']:.1f} dBTP",key=str(destinations[i]),
                   lufs=m['lufs'],peak=m['tp'],reduction=round(reduction,2))
        except Stopped: return
        except Exception as error:
            reason='音源形式・FFmpegの対応・空き容量を確認してください' if isinstance(error,subprocess.CalledProcessError) else str(error)
            report('failed',1.,reason[:200])
    try:
        with ThreadPoolExecutor(count) as pool: list(pool.map(worker,range(total)))
    finally:
        try: folder.rmdir()
        except OSError: pass
    emit('stopped' if cancelled() else 'done')

if __name__=='__main__':
    req=Path(sys.argv[1])
    try:
        data=json.loads(req.read_text())
        export(data['paths'],data['destination'],data['preset'],req.with_suffix('.cancel'),
               target=data.get('target',-17.5),hpf=data.get('highpass',False),fmt=data.get('format','alac'),
               reference_lufs=data.get('referenceLUFS'))
    except Exception as error:
        emit('failed',message=str(error)[:200])
        emit('done')
