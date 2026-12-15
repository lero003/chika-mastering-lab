"""Stereo-linked, phase-preserving attenuation. Independent renders from the same source."""
from measure import RATE, db
import numpy as np
from scipy import fft
from scipy.ndimage import gaussian_filter1d as blur
N,H=2048,512
W=np.hanning(N+1)[:-1].astype('f')
F=fft.rfftfreq(N,1/RATE).astype('f')
def ramp(x,lo,hi):
    u=np.clip((x-lo)/(np.asarray(hi)-lo),0,1)
    return u*u*(3-2*u)
def regions():
    cross=np.array([ramp(F,a,b) for a,b in [(1800,3800),(3800,5600),(6800,9400),(10600,14100)]])
    return np.vstack((cross[:-1]-cross[1:],cross[-1]))
BANDS=regions()
VERSIONS=[('B 自然',1.),('C しっかり',1.75),('D 最高補正',2.5)]
def windows(x):
    pad=np.pad(x,((N,N+(-len(x))%H),(0,0)),mode='reflect')
    return np.lib.stride_tricks.sliding_window_view(pad,N,axis=0)[::H]
def spectrum(chunk):
    return fft.rfft(chunk*W,axis=-1)
def energy(z):
    return (z.real**2+z.imag**2).sum(axis=1)/(N*(W@W))
def controls(frames):
    # Short-time band power in 4 overlapping regions plus overall level.
    rows=[]
    for start in range(0,len(frames),256):
        p=energy(spectrum(frames[start:start+256]))
        rows.append(np.column_stack((p.sum(1),*[np.sum(p*b,axis=1) for b in BANDS])))
    p=np.concatenate(rows)
    slow=db(blur(p,6,axis=0))
    live=slow[:,0]>-55
    if not live.any(): return np.zeros((len(p),4),dtype='f')
    balance=slow[:,1:]-slow[:,:1]
    med=np.median(balance[live],axis=0)
    # Adjust the hinge for each track, while treating unusually bright tracks more gently than a fixed EQ.
    hinge=np.clip(med,[-25,-28,-31,-39],[-15,-18,-21,-26])+2.5
    excess=ramp(balance,hinge-2,hinge+9)*ramp(slow[:,1:],-58,-32)
    shelf=ramp(med,[-18,-23,-26,-34],[-9,-13,-14,-19])
    harsh=excess*[.48,1.45,1.85,1.75]+shelf*[.12,.46,.80,1.15]
    # Attenuate low-level, sustained upper bands. No extraction of a presumed noise-only interval.
    floor=np.minimum(np.percentile(slow[live,1:],12,axis=0),[-46,-48,-49,-54])
    quiet=1-ramp(slow[:,1:],floor+1,floor+17)
    bed=quiet*(1-ramp(slow[:,:1],-42,-21))*[.55,1.35,2.05,2.6]
    return blur((harsh+bed).astype('f'),4,axis=0)
def render(x,levels,strength):
    frames=windows(x)
    y=np.zeros((len(frames)*H+N,2),'f')
    for start in range(0,len(frames),192):
        chunk=frames[start:start+192]
        mask=sum(levels[start:start+len(chunk),i,None]*b for i,b in enumerate(BANDS))
        gain=np.exp((-np.log(10.)/20*strength)*mask).astype('f')
        z=spectrum(chunk)
        # Synthesize only the delta so an inactive mask is an exact bypass.
        delta=fft.irfft(z*(gain[:,None,:]-1),axis=-1)*(W/1.5)
        for i in range(N//H):
            block=delta[:, :, i*H:(i+1)*H].transpose(0,2,1).reshape(-1,2)
            offset=(start+i)*H
            y[offset:offset+len(block)]+=block
    return x+y[N:N+len(x)]
