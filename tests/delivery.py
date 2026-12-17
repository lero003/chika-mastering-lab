from pathlib import Path
from contextlib import redirect_stdout
from io import StringIO
import json,sys,tempfile
import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from export_album import export,ROOT
from finishing import highpass,limit,deliver,FORMATS,measure_pcm
from measure import RATE,pcm,probe,meter

t=np.arange(2*RATE)/RATE
x=np.column_stack([np.sin(t*2*np.pi*f) for f in (10,1000)]).astype('f')
ratio=np.std(highpass(x)[RATE:],axis=0)/np.std(x[RATE:],axis=0)
assert ratio[0]<.12 and abs(ratio[1]-1)<.001
x*=.07
x[RATE,0]=.98
y,gain,red=limit(x,6,-1.2)
assert 0<red<=3.01 and measure_pcm(y)['tp']<=-1.1 and x.shape==y.shape
print('PASS HPF',ratio,'linked limiter',gain,red)
with tempfile.TemporaryDirectory(dir=ROOT/'.build') as tmp:
    out=Path(tmp)
    tone=np.repeat((.08*np.sin(t*2*np.pi*440)).astype('f')[:,None],2,axis=1)
    for target in (-17.5,-14.,-10.):
        m,_,reduction,actual=deliver(tone,out/'tone.m4a',{},target=target)
        assert abs(m['lufs']-target)<=.11 and m['tp']<=-1 and reduction==0
        assert actual.shape==tone.shape
        print('PASS target',target,m)
    tracks=[ROOT/'.build/fixtures'/f'{n}.wav' for n in (1,2)]
    for fmt in FORMATS:
        events=StringIO()
        with redirect_stdout(events): export(tracks,out,'strong',target=-14.,fmt=fmt,hpf=True)
        rows=[json.loads(line) for line in events.getvalue().splitlines()]
        assert not [r for r in rows if r['kind']=='failed'],rows[-5:]
        done=[r for r in rows if r['kind']=='saved']
        assert sorted(r['index'] for r in done)==[1,2]
        numbers=[e['progress'] for e in rows if 'progress' in e]
        assert numbers==sorted(numbers) and numbers[-1]==1
        for row in done:
            f=Path(row['key'])
            a=probe(f)['streams'][0]
            m=meter(f)
            assert a['codec_name']==FORMATS[fmt][1] and m['tp']<=-1 and m['lufs']<=-13.8
            assert len(pcm(f))==31*RATE
            print(fmt,m,row['reduction'],flush=True)
