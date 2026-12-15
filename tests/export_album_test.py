from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import json,sys,tempfile
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from export_album import export, digest, ROOT, PRESETS
from measure import run,meter,probe,pcm
from measure import features,db
def process(files,out,level,marker=None):
    sink=StringIO()
    with redirect_stdout(sink):
        export(files,out,level,marker)
    return [json.loads(s) for s in sink.getvalue().splitlines()]
with tempfile.TemporaryDirectory(dir=ROOT/'.build') as d:
    base=Path(d)
    src=base/'音源'; src.mkdir()
    out=base/'完成'; out.mkdir()
    a=src/'同名.wav'; b=src/'同名.flac'
    run('ffmpeg','-v','error','-i',ROOT/'.build/fixtures/1.wav','-t','10','-ar','44100',a)
    run('ffmpeg','-v','error','-i',a,'-ac','1',b)
    bad=src/'bad.mp3';bad.write_bytes(b'broken')
    hashes=[digest(p) for p in [a,b]]
    ratios=[]
    for preset in PRESETS:
        events=process([a,bad,b,a],out,preset)
        paths=[Path(e['key']) for e in events if e['kind']=='saved']
        assert len(paths)==2 and paths[0]!=paths[1] and len([e for e in events if e['kind']=='failed'])==1,events
        for path in paths:
            assert path.is_relative_to(out) and path.exists()
            m=meter(path)
            assert m['tp']<=-1.0 and m['lufs']<=-17.4 and len(pcm(path))==480000
        power=features(pcm(paths[0]))[0].sum(0)
        ratios.append(float(db(power[4:7].sum()/power[:3].sum())))
        print(preset,ratios[-1],flush=True)
    assert ratios[0]>ratios[1]>ratios[2]
    assert hashes==[digest(p) for p in [a,b]]
    stop=base/'stop'; stop.touch()
    assert process([a],out,'natural',stop)[-1]['kind']=='stopped'
    assert len(list(out.iterdir()))==3
    print('PASS three modes, damaged files, duplicate names, cancellation')
