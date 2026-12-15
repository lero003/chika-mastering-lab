from contextlib import redirect_stdout
from pathlib import Path
from io import StringIO
import json, sys, tempfile
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from ingest import batch, run, digest, probe, pcm, RATE, ROOT
def invoke(paths,store,**kwargs):
    buf=StringIO()
    with redirect_stdout(buf): batch(paths,store,**kwargs)
    events=[json.loads(line) for line in buf.getvalue().splitlines()]
    print([(e['kind'],e.get('name'),e.get('message')) for e in events if e['kind']!='progress'])
    return events
with tempfile.TemporaryDirectory(dir=ROOT/'.build') as tmp:
    base=Path(tmp)
    src=base/'素材 1'
    src.mkdir()
    store=base/'Library'
    def tone(name,duration,channels):
        path=src/name
        path.parent.mkdir(exist_ok=True)
        run('ffmpeg','-v','error','-f','lavfi','-i',f'sine=frequency=746:sample_rate=44100:duration={duration}','-ac',str(channels),path)
        return path
    p=tone('01 夕暮れ.wav',5,1)
    tone('02/夕暮れ.flac',14,2)
    tone('03.mp3',35,2)
    tone('04.aiff',12,1)
    (src/'壊れた.m4a').write_bytes(b'not an audio file')
    first=base/'test.m4a'
    run('ffmpeg','-v','error','-i',p,'-c:a','alac',first)
    before=digest(p)
    events=invoke([src,p,first],store)
    assert sum(e['kind']=='added' for e in events)==5 and sum(e['kind']=='failed' for e in events)==1
    assert digest(p)==before
    assert any(e['kind']=='skip' for e in invoke([p],store))
    for meta in store.glob('*/song.json'):
        t=json.loads(meta.read_text())
        assert t['cues'] and len(t['outputs'])==3
        for entry in [t]+t['outputs']:
            assert len(pcm(base/entry['path']))==t['frames']
        for cue in t['cues']:
            assert len(pcm(base/cue['sample']))==min(t['frames'],10*RATE)*4+RATE*3//2
    marker=base/'cancel'
    marker.touch()
    assert invoke([p],store,cancel=marker)[-1]['kind']=='stopped'
    assert not list(store.glob('.stage-*'))
    print('PASS formats, import, source integrity, sample length, deduplication, cancellation')
