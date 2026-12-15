"""Local 48 kHz stereo album analysis. All times refer to decoded samples."""
from pathlib import Path
import json, re, subprocess as sp
import numpy as np
from scipy import fft
from scipy.ndimage import uniform_filter1d as avg
ROOT=Path(__file__).resolve().parents[1]
RATE=48000
AN=ROOT/'analysis'
def run(*args, data=None):
    return sp.run(args,input=data,stdout=sp.PIPE,check=True).stdout
def probe(path):
    return json.loads(run('ffprobe','-v','error','-of','json','-show_format','-show_streams','-protocol_whitelist','file,pipe',path))
def pcm(path):
    return np.frombuffer(run('ffmpeg','-v','error','-xerror','-nostdin','-protocol_whitelist','file,pipe','-i',path,'-map','0:a:0','-f','f32le','-'),'<f4').reshape(-1,2)
def meter(path,x=None):
    source=['-protocol_whitelist','file,pipe','-i',path] if x is None else ['-f','f32le','-ar',str(RATE),'-ac','2','-i','pipe:0']
    data=None if x is None else memoryview(np.ascontiguousarray(x,dtype='<f4')).cast('B')
    result=sp.run(['ffmpeg','-hide_banner','-nostats','-nostdin','-xerror',*source,'-map','0:a:0','-af','ebur128=peak=true:framelog=verbose','-f','null','-'],input=data,stderr=sp.PIPE,check=True).stderr.decode().split('Summary:')[-1]
    return {key:float(re.search(label+r':\s+([-\d.]+)',result).group(1)) for key,label in [('lufs','I'),('lra','LRA'),('tp','Peak')]}
def db(x):
    return 10*np.log10(np.maximum(x,1e-15))
def features(x):
    # 100 ms Hann windows. Sum both channels' power, preserving side information.
    n=RATE//10
    w=np.hanning(n).astype('f')
    edges=np.array([0,100,400,2000,4800,8000,12000,16000,20000,24000])//10
    frames=x[:len(x)//n*n].reshape(-1,n,2)
    parts=[]
    for chunk in np.array_split(frames,max(1,len(frames)//128)):
        p=np.square(np.abs(fft.rfft(chunk*w[None,:,None],axis=1))).sum(2)/(n*(w@w))
        parts.append(np.add.reduceat(p,edges[:-1],axis=1))
    power=np.concatenate(parts)
    rms=(frames**2).mean((1,2))
    peak=np.abs(frames).max((1,2))
    return power,rms,peak
