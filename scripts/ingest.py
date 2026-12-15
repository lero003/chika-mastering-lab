"""One local batch per App invocation. The only stdout is a JSON event stream."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import sys
import tempfile
import time

import numpy as np
from measure import ROOT, RATE, avg, db, features, meter, pcm, probe, run
from master import VERSIONS, controls, render, windows
from finishing import deliver, highpass

FORMATS = {'.wav','.wave','.flac','.m4a','.mp3','.aif','.aiff','.aifc','.aac','.ogg','.opus','.caf'}
MAX_SECONDS = 1800
STORE = ROOT/'Library'
FF = ('ffmpeg','-nostdin','-v','error','-xerror')
def emit(kind, **fields):
    print(json.dumps(dict(kind=kind, **fields),ensure_ascii=False,allow_nan=False),flush=True)

def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f,'sha256').hexdigest()

def discover(paths, store):
    seen=set()
    for p in paths:
        p=Path(p).resolve()
        if p.is_relative_to(store):
            emit('failed',name=p.name,message='試聴ライブラリの外にある元ファイルを選んでください')
            continue
        if not p.exists():
            emit('failed',name=p.name,message='ファイルが見つかりません')
            continue
        def walk_error(err):
            emit('failed',name=Path(err.filename).name,message='フォルダを読み取れません')
        if p.is_dir():
            def files():
                for folder,dirs,names in os.walk(p,onerror=walk_error,followlinks=False):
                    dirs[:]=sorted(d for d in dirs if not d.startswith('.') and not d.endswith('.app')
                                   and Path(folder)/d not in {store,ROOT/'output',ROOT/'analysis'})
                    for name in sorted(names):
                        if not name.startswith('.') and Path(name).suffix.lower() in FORMATS:
                            yield Path(folder)/name
            items=files()
        else:
            items=[p]
        for f in items:
            if f not in seen and not f.is_symlink() and f.is_file() and not f.is_relative_to(store):
                seen.add(f)
                yield f

def automatic(power,rms,peak):
    # Use the available margins on very short clips. Keep distant, non-overlapping regions first.
    count=len(rms)
    if count<=102:
        return [dict(label='全体',time=count/20,delta=[])]
    index=np.arange(count)
    valid=(index>=50)&(index<count-50)
    level=db(avg(rms,10))
    hi=avg(power[:,4:7].sum(1),10)
    ratio=db(hi)-level
    active=valid & (level>max(-65,np.percentile(level,60)-12))
    if not active.any(): active=valid & (level>=np.max(level[valid])-6)
    crest=db(np.maximum.reduce([np.roll(peak,i) for i in range(-5,5)])**2)-level
    mid=avg(power[:,2:4].sum(1),5)
    color=db(avg(power[:,4:7].sum(1),5))-db(mid)
    loss=np.minimum(np.roll(color,-7),np.roll(color,7))-color
    candidates=[('高域が目立つ',ratio,active & (db(hi)>-75)),
                ('密度が高い',-crest,active & (level>=np.median(level[active]))),
                ('静かな部分',-level,valid & (level>-60) & (level<=np.percentile(level[valid],30))),
                ('高域の変化',loss,valid & (db(mid)>-45) & (loss>6))]
    out=[]
    for label,value,mask in candidates:
        for point in out:
            mask &= abs(index-point['time']*10)>=100
        if mask.any():
            i=int(np.argmax(np.where(mask,value,-np.inf)))
            out.append(dict(label=label,time=i/10,delta=[]))
    return out or [dict(label='中央',time=count/20,delta=[])]

def decode(path,work,info):
    audio=next((s for s in info['streams'] if s['codec_type']=='audio'),None)
    if not audio or audio.get('channels') not in (1,2):
        raise ValueError('モノラルまたはステレオの音源を指定してください')
    duration=float(audio.get('duration') or info.get('format',{}).get('duration') or 0)
    if duration>MAX_SECONDS+0.1: raise ValueError('30分以内の曲に分けてください')
    if shutil.disk_usage(work).free < max(100_000_000,duration*RATE*20):
        raise ValueError('保存先の空き容量が足りません')
    raw=run(*FF,'-protocol_whitelist','file,pipe','-i',path,'-t',str(MAX_SECONDS+1),
            '-map','0:a:0','-ar',str(RATE),'-ac','2','-f','f32le','-')
    x=np.frombuffer(raw,'<f4').reshape(-1,2)
    if not RATE<=len(x)<=RATE*MAX_SECONDS: raise ValueError('1秒〜30分の音源を選んでください')
    if not np.isfinite(x).all(): raise ValueError('音声に無効なサンプルがあります')
    peak=float(np.max(np.abs(x)))
    if peak<.0003: raise ValueError('無音または音量が小さすぎるため解析できません')
    # Prevent overshoots after resampling and decoding lossy audio.
    if peak>=1: raw=(x*np.float32(.999/peak)).tobytes()
    pic=next((s for s in info['streams'] if s.get('disposition',{}).get('attached_pic')),None)
    cover=work/'cover.jpg'
    if pic:
        try:
            run(*FF,'-protocol_whitelist','file,pipe','-i',path,'-map','0:'+str(pic['index']),'-frames:v','1','-vf','scale=480:-2',cover)
        except sp.CalledProcessError:
            cover.unlink(missing_ok=True)
    return audio,np.frombuffer(raw,'<f4').reshape(-1,2),cover if cover.exists() else None

def normalize(path,work,info):
    audio,x,cover=decode(path,work,info)
    from finishing import encode_audio
    tags={k.lower():str(v) for k,v in info['format'].get('tags',{}).items()}
    encode_audio(x,work/'A.m4a','alac',tags,cover)
    return audio

def make_samples(work,track,signals):
    sources=[track]+track['outputs']
    match=min(s['lufs'] for s in sources)
    for i,cue in enumerate(track['cues']):
        size=min(10*RATE,track['frames'])
        start=max(0,min(track['frames']-size,round(cue['time']*RATE)-size//2))
        clips=[]
        for s,x in zip(sources,signals):
            a=x[start:start+size].copy()
            a*=10**((match-s['lufs'])/20)
            fade=np.linspace(0,1,RATE//50)[:,None]
            a[:len(fade)]*=fade
            a[-len(fade):]*=fade[::-1]
            clips.extend([a,np.zeros((RATE//2,2),'f')])
        prefix=track.get('filename','')
        order='ABCD'[:len(signals)]
        name=f"{prefix}{i+1:02d} {cue['label']} {order}.wav"
        run(*FF,'-f','f32le','-ar',str(RATE),'-ac','2','-i','pipe:0','-c:a','pcm_s24le',
            work/name,data=np.concatenate(clips[:-1]).astype('<f4').tobytes())
        cue['sample']=str(Path(track['path']).parent/name)

def process(path,store,key,stage,versions=VERSIONS,target=-17.5,hpf=False):
    with tempfile.TemporaryDirectory(prefix='.stage-',dir=store) as tmp:
        work=Path(tmp)
        info=probe(path)
        audio=normalize(path,work,info)
        if key!=digest(path): raise ValueError('読み込み中にファイルが変更されました')
        tags={k.lower():str(v) for k,v in info.get('format',{}).get('tags',{}).items()}
        num=re.match(r'\d{1,5}',tags.get('track',''))
        folder=Path(store.name)/key
        stage('試聴区間を抽出',.23)
        source=work/'A.m4a'
        x=pcm(source)
        power,rms,peak=features(x)
        points=automatic(power,rms,peak)
        t=dict(sha=key,title=tags.get('title','').strip() or path.stem,
               album=tags.get('album','').strip() or path.parent.name or 'アルバム未設定',
               track=int(num[0]) if num else 0,frames=len(x),duration=len(x)/RATE,
               path=str(folder/'A.m4a'),cover=str(folder/'cover.jpg') if (work/'cover.jpg').exists() else '',
               sourceInfo=f"{audio['codec_name'].upper()}  ·  {int(audio['sample_rate'])/1000:g} kHz  ·  "+('Mono' if audio['channels']==1 else 'Stereo'),
               added=time.time(),wave=[round(float(v.max()),4) for v in np.array_split(peak,min(800,len(peak)))],
               cues=points,outputs=[],**meter(source))
        # Keep exports identifiable after a Finder copy. Only a short leaf name is derived from tags.
        safe=re.sub(r'[/\\:\x00-\x1f]', '_', t['title']).strip(' .')[:32] or 'Track'
        t['filename']=safe+' - '
        if t['lufs']<=-70: raise ValueError('音量を測定できませんでした')
        cleaned=highpass(x) if hpf else x
        env=controls(windows(cleaned))
        signals=[x]
        for j,(version,strength) in enumerate(versions):
            stage(version+' を作成',.35+j*.18)
            name=t['filename']+version+'.m4a'
            y=render(cleaned,env,strength)
            metadata=dict(tags,title=t['title'],album=t['album']+' ['+version+']')
            cover=work/'cover.jpg'
            m,gain,_,actual=deliver(y,work/name,metadata,cover if cover.exists() else None,target)
            del y
            after,_,_=features(actual)
            def change(section):
                a,b=[float(p[section,4:7].sum()) for p in (power,after)]
                return round(float(db(b/a))-gain,3) if a>1e-13 else 0.
            t['outputs'].append(dict(path=str(folder/name),high=change(slice(None)),**m))
            for cue in points:
                i=round(cue['time']*10)
                cue['delta'].append(change(slice(max(0,i-5),i+5)))
            signals.append(actual)
        original=t['filename']+'A.m4a'
        source.rename(work/original)
        t['path']=str(folder/original)
        stage('比較 WAV を保存',.92)
        make_samples(work,t,signals)
        (work/'song.json').write_text(json.dumps(t,ensure_ascii=False,allow_nan=False))
        stage('検証完了',.99)
        work.rename(store/key)

class Stopped(Exception): pass
def batch(paths,store=STORE,cancel=None,known=(),versions=VERSIONS):
    store.mkdir(exist_ok=True,parents=True)
    files=list(discover(paths,store))
    emit('start',total=len(files))
    for i,path in enumerate(files):
        def stage(message,fraction):
            if cancel and cancel.exists(): raise Stopped()
            emit('progress',name=path.name,message=message,progress=(i+fraction)/len(files),total=len(files),index=i+1)
        try:
            stage('読み込み',.02)
            if path.suffix.lower() not in FORMATS: raise ValueError('未対応の形式です')
            key=digest(path)
            if key in known or (store/key/'song.json').is_file():
                emit('skip',name=path.name,key=key)
                continue
            process(path,store,key,stage,versions)
            emit('added',key=key,name=path.name)
        except Stopped:
            emit('stopped')
            return
        except Exception as e:
            msg='形式、アクセス権、空き容量を確認してください' if isinstance(e,sp.CalledProcessError) else str(e)
            emit('failed',name=path.name,message=msg[:240])
    emit('done')

if __name__=='__main__':
    request=Path(sys.argv[1])
    params=json.loads(request.read_text())
    batch(params['paths'],cancel=request.with_suffix('.cancel'),known=set(params['known']),versions=VERSIONS if params.get('four') else VERSIONS[:2])
