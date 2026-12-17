"""PCM gain staging, stereo-linked intersample peak control and delivery checks."""

import numpy as np
from scipy.ndimage import maximum_filter1d, uniform_filter1d
from scipy.signal import butter, resample_poly, sosfilt

from measure import RATE, meter, pcm, probe, run

FORMATS = {
    'alac': ('m4a', 'alac', ['-c:a','alac','-sample_fmt','s32p','-movflags','+faststart']),
    'wav': ('wav', 'pcm_s24le', ['-c:a','pcm_s24le']),
    'flac': ('flac', 'flac', ['-c:a','flac','-sample_fmt','s32','-bits_per_raw_sample','24']),
    'mp3': ('mp3', 'mp3', ['-c:a','libmp3lame','-b:a','320k','-id3v2_version','3']),
}
PCM = ['-f','f32le','-ar',str(RATE),'-ac','2','-i','pipe:0']
BASE = ['ffmpeg','-nostdin','-v','error','-xerror']
TARGETS = (-17.5, -14., -10.)

def resolve_target(target,reference_lufs):
    if target not in TARGETS:
        raise ValueError("書き出し設定が不正です")
    if reference_lufs is None: return target
    if target != -10 or not -30 <= reference_lufs <= -8:
        raise ValueError("基準曲の音量が不正です")
    return reference_lufs

def measure_pcm(x):
    return meter(None, x)

def highpass(x):
    # Causal second-order Butterworth, -3 dB at 30 Hz. Keep frame alignment.
    sections=butter(2,30,btype='highpass',fs=RATE,output='sos')
    return sosfilt(sections,x,axis=0).astype('f')

def peak_envelope(y):
    # Overlap FIR boundaries. Only keep a common peak for every millisecond.
    block=RATE//1000
    result=np.zeros((len(y)+block-1)//block,dtype='f')
    for i in range(0,len(y),RATE*4):
        end=min(len(y),i+RATE*4)
        start=max(0,i-32)
        p=resample_poly(y[start:end+32],4,1,axis=0)
        p=np.abs(p[(i-start)*4:(end-start)*4])
        grouped=np.maximum.reduceat(p.max(axis=1),np.arange(0,len(p),block*4))
        result[i//block:i//block+len(grouped)]=grouped
    return result

def limit(x, gain, ceiling, cd=False, peaks=None):
    if peaks is None:
        peaks=20*np.log10(np.maximum(peak_envelope(x),1e-10))
    attack_ms,release_ms,decay_ms,cap=(3,12,24,8) if cd else (5,61,45,3)
    gain=min(gain,ceiling+cap-float(peaks.max()))
    need=np.maximum(peaks+gain-ceiling,0)
    # Hold over [i-release_ms-2,i+attack_ms+1], including interpolation.
    width=release_ms+attack_ms+4
    hold=maximum_filter1d(need,width,origin=release_ms+2-width//2,mode='nearest')
    attack=uniform_filter1d(hold,attack_ms,origin=(attack_ms-1)//2,mode='nearest')
    release=uniform_filter1d(hold,release_ms,origin=(release_ms-1)//2,mode='nearest')
    curve=np.maximum(attack,release)
    decay=np.exp(-1/decay_ms)
    for i in range(1,len(curve)):
        curve[i]=max(curve[i],curve[i-1]*decay)
    y=np.empty_like(x)
    for i in range(0,len(x),RATE*8):
        end=min(len(x),i+RATE*8)
        a=max(0,i//48-1)
        b=min(len(curve),end//48+2)
        gr=np.interp(np.arange(i,end)/48,np.arange(a,b),curve[a:b])
        y[i:end]=x[i:end]*np.exp((gain-gr[:,None])*(np.log(10)/20))
    return y,gain,float(curve.max())

def finish(x,target=-17.5,fmt='alac',reference_lufs=None):
    target=resolve_target(target,reference_lufs)
    if fmt not in FORMATS:
        raise ValueError('書き出し設定が不正です')
    stats=measure_pcm(x)
    if stats['lufs']<=-70 or not np.isfinite(x).all():
        raise ValueError('音量を測定できません')
    ceiling=-1.65 if fmt=='mp3' else -1.20
    gain=target-stats['lufs']
    reduction=0.
    if stats['tp']+gain>ceiling:
        cd=target>-14
        peaks=20*np.log10(np.maximum(peak_envelope(x),1e-10))
        for attempt in range(3):
            y,gain,reduction=limit(x,gain,ceiling,cd,peaks)
            stats=measure_pcm(y)
            deficit=target-stats['lufs']
            if not cd or attempt==2 or deficit<=.15 or reduction>=7.99: break
            gain+=1.5*deficit
        trim=min(target-stats['lufs'],ceiling-stats['tp'])
        y*=np.float32(10**(trim/20))
        gain+=trim
    else:
        y=x*np.float32(10**(gain/20))
    return y,gain,reduction

def encode_audio(x,path,fmt,tags,artwork=None):
    args=[*BASE,*PCM]
    if artwork and fmt!='wav':
        args+=['-i',artwork,'-map','0:a:0','-map','1:v:0','-c:v','copy','-disposition:v:0','attached_pic']
    else:
        args+=['-map','0:a:0']
    for key in ('artist','album_artist','title','album','track','disc','genre','date','composer','lyrics','copyright'):
        value=tags.get(key)
        if value and len(str(value).encode())<100000:
            args+=['-metadata',key+'='+str(value)]
    run(*args,*FORMATS[fmt][2],'-y',path,data=memoryview(np.ascontiguousarray(x,dtype='<f4')).cast('B'))

def deliver(x,path,tags,artwork=None,target=-17.5,fmt='alac',reference_lufs=None):
    y,gain,reduction=finish(x,target,fmt,reference_lufs)
    target=resolve_target(target,reference_lufs)
    # Lossless delivery uses one final encode. MP3 synthesis can introduce new
    # peaks, so a retry always starts from PCM, never from an encoded file.
    for attempt in range(3 if fmt=='mp3' else 1):
        encode_audio(y,path,fmt,tags,artwork)
        stats=meter(path)
        if stats['tp']<=-1.1 and stats['lufs']<=target+.15: break
        if fmt=='mp3':
            trim=min(-1.5-stats['tp'],target-stats['lufs'])
            y*=np.float32(10**(trim/20))
            gain+=trim
    a=next(s for s in probe(path)['streams'] if s['codec_type']=='audio')
    bits=int(a.get('bits_per_raw_sample') or a.get('bits_per_sample') or 0)
    if (a['codec_name']!=FORMATS[fmt][1] or int(a['sample_rate'])!=RATE or a['channels']!=2
        or (fmt!='mp3' and bits!=24)):
        raise ValueError('保存形式の検証に失敗しました')
    actual=pcm(path)
    if (actual.shape!=x.shape or not np.isfinite(actual).all() or stats['tp']>-1.1
        or not (-70<stats['lufs']<=target+.15)):
        raise ValueError('長さ・音量・ピークの検証に失敗しました')
    return stats,gain,reduction,actual
