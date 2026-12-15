import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from master import RATE, BANDS, controls, render, windows
import numpy as np
rng=np.random.default_rng(27)
n=3*RATE+71
s=rng.normal(0,.06,(n,2)).astype('f')
assert np.all(BANDS.sum(axis=0)<=1.00001) and np.min(BANDS)>=0
assert np.array_equal(render(s,controls(windows(s)),0),s)
z=np.zeros_like(s)
assert np.array_equal(render(z,controls(windows(z)),1),z)
t=np.arange(n)/RATE
for hz in [440,6500,10000]:
    x=np.sin(2*np.pi*hz*t).astype('f')*.1
    samples=np.column_stack((x,-x))
    ctrl=controls(windows(samples))
    ratios=[]
    for strength in [1,1.75,2.5]:
        y=render(samples,ctrl,strength)
        assert y.shape==samples.shape and np.isfinite(y).all()
        assert np.max(np.abs(y[:,0]+y[:,1]))<1e-6
        ratios.append(float(10*np.log10(np.mean(y[4096:-4096]**2)/np.mean(samples[4096:-4096]**2))))
    if hz==440: assert max(map(abs,ratios))<.01
    else: assert ratios[2]<ratios[1]<ratios[0]<-.5
    print('PASS',hz,ratios)
