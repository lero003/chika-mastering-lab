"""Generate local test audio. This script never scans the user's music library."""
from pathlib import Path
import json,sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import numpy as np
from measure import RATE,ROOT,run
from ingest import batch
base=ROOT/'.build/fixtures'
base.mkdir(parents=True,exist_ok=True)
t=np.arange(31*RATE)/RATE
rng=np.random.default_rng(42)
for i in (1,2):
    level=.4+.5*np.sin(.6*t)**2
    tone=.17*np.sin(2*np.pi*(200+i*40)*t)+.08*np.sin(2*np.pi*7500*t)*np.sin(t*4)**4
    samples=(tone+.014*rng.normal(size=len(t)))*level
    samples[RATE::2*RATE]=.92
    x=np.column_stack((samples,.85*samples)).astype('<f4')
    run('ffmpeg','-v','error','-f','f32le','-ar',str(RATE),'-ac','2','-i','pipe:0',
        '-c:a','pcm_s24le','-y',base/f'{i}.wav',data=x.tobytes())
store=base/'Library'
batch([base/'1.wav'],store)
run('ffmpeg','-v','error','-f','f32le','-ar',str(RATE),'-ac','2','-i','pipe:0',
    '-c:a','pcm_s24le','-y',base/'apollo5.wav',data=x[:5*RATE].tobytes())
catalog=[json.loads(file.read_text()) for file in store.glob('*/song.json')]
assert catalog and all(len(t['outputs'])==3 for t in catalog)
(base/'library.json').write_text(json.dumps(catalog))
