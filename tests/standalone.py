"""Test the relocated app using only its private engine, with no search path."""
from pathlib import Path
import hashlib, json, math, os, plistlib, struct, subprocess, sys, tempfile, wave

app=Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix='Chika 移動 ') as tmp:
    root=Path(tmp)
    moved=root/'移動したアプリ.app'
    subprocess.run(['ditto',app,moved],check=True)
    subprocess.run(['codesign','--verify','--deep','--strict',moved],check=True)
    info=plistlib.loads((moved/'Contents/Info.plist').read_bytes())
    assert info['CFBundleShortVersionString']=='6.1.0'
    bundle=moved/'Contents'
    assert info['LSMinimumSystemVersion']=='15.0'
    assert info['CFBundleVersion']=='61001'
    assert info['ChikaReleaseVersion']=='6.1.0-beta.1'
    license_text=(Path(__file__).resolve().parents[1]/'LICENSE').read_bytes()
    assert (bundle/'Resources/LICENSE.txt').read_bytes()==license_text
    notices=(bundle/'Resources/THIRD_PARTY.txt').read_bytes()
    assert notices.startswith(license_text)
    for term in [b'GNU LIBRARY GENERAL PUBLIC LICENSE', b'GNU LESSER GENERAL PUBLIC LICENSE', b'FFmpeg 9.1', b'LAME 4.1',
                 b'audio.cpp 0.9.8', b'JusperLee/Apollo', b'CC BY-SA 4.0']:
        assert term in notices,term
    tools=bundle/'MacOS'
    assert (tools/'audiocpp_cli').is_file()
    engine_bytes=(tools/'ChikaEngine').read_bytes()
    for name in ('CHIKA_TEST_CAPTURE_AUDIO','CHIKA_TEST_RESTORE_FAIL','CHIKA_TEST_STANDARD_FAIL',
                 'CHIKA_TEST_INTRA_FAIL','CHIKA_TEST_INTRA_FAIL_INDEX',
                 'CHIKA_TEST_INTRA_DELAY_MS','CHIKA_TEST_INTRA_DELAY_INDEX'):
        assert name.encode() not in engine_bytes, name
    assert not (bundle/'Frameworks/libomp.dylib').exists(), 'unused libomp must not be bundled'
    assert not list(moved.rglob('*.gguf')), 'Apollo model must not be bundled'
    subprocess.run([tools/'audiocpp_cli','--version'],env={'PATH':''},check=True,capture_output=True,timeout=60)
    for path in moved.rglob('*'):
        assert not path.is_symlink()
        if not path.is_file(): continue
        assert path.suffix.lower() not in {'.m4a','.flac','.wav','.mp3','.py','.pyc','.json','.jpg','.png'}
        assert all(t not in path.read_bytes() for t in (b'/Users/',b'/opt/homebrew/',b'/.venv/',b'/tmp/chika-codec.',b'/tmp/chika-apollo.'))
        if path.parent.name in ('Frameworks','MacOS'):
            build=subprocess.check_output(['xcrun','vtool','-show-build',path],text=True)
            minimums=[line.split()[1] for line in build.splitlines() if line.strip().startswith('minos ')]
            assert minimums and all(tuple(map(int,v.split('.'))) <= (15,0,0) for v in minimums), (path,minimums)
            libs=subprocess.check_output(['otool','-L',path],text=True).splitlines()[1:]
            assert all(s.strip().startswith(('/usr/lib/','/System/Library/','@executable_path/../Frameworks/','@rpath/')) for s in libs),libs
    paths=[]
    for i in range(2):
        folder=root/str(i)
        folder.mkdir()
        path=folder/'曲.wav'
        with wave.open(str(path),'wb') as out:
            out.setparams((1,2,44100,0,'NONE',''))
            out.writeframes(b''.join(struct.pack('<h',int(4096*math.sin(2*math.pi*(500+i*6000)*k/44100))) for k in range(44100*3)))
        paths.append(str(path))
    damaged=root/'broken.mp3'
    damaged.write_bytes(b'broken')
    def digest():
        return [hashlib.sha256(Path(p).read_bytes()).hexdigest() for p in paths]
    hashes=digest()
    def invoke(**opts):
        data=dict(root=str(root),paths=paths+[str(damaged)],preset='maximum',format='alac',target=-14,highpass=True,destination=str(root))
        data.update(opts)
        req=root/'request.json'
        req.write_text(json.dumps(data))
        reply=subprocess.check_output([tools/'ChikaEngine',req],env={'PATH':'','HOME':tmp},cwd=root,text=True,timeout=120)
        rows=[json.loads(line) for line in reply.splitlines()]
        assert rows[-1]['kind']=='done',rows
        if opts.get('measureOnly'):
            assert [r['kind'] for r in rows]==['measured','done'],rows
            return rows
        progress=[r['progress'] for r in rows if 'progress' in r]
        assert progress==sorted(progress) and progress[-1]==1
        return rows
    for fmt,codec in [('alac','alac'),('wav','pcm_s24le'),('flac','flac'),('mp3','mp3')]:
        rows=invoke(format=fmt)
        saved=[r for r in rows if r['kind']=='saved']
        assert len(saved)==2 and saved[0]['key']!=saved[1]['key'],rows
        assert sum(r['kind']=='failed' for r in rows)==1
        manifest=json.loads((Path(saved[0]['key']).parent/'export.json').read_text())
        sources=[t['source'] for t in manifest['tracks']]
        assert sources==['曲.wav','曲.wav','broken.mp3'],sources
        assert all(not os.path.isabs(source) and source==Path(source).name for source in sources),sources
        for row in saved:
            f=Path(row['key'])
            assert f'最高補正 -14 LUFS {fmt.upper()}' in f.parent.name
            assert f.is_file() and f.is_relative_to(root)
            assert row['peak']<=-1 and abs(row['lufs']+14)<.21,row
            info=json.loads(subprocess.check_output([tools/'ffprobe','-v','error','-of','json','-show_streams',f],env={'PATH':''}))
            a=info['streams'][0]
            assert a['codec_name']==codec and int(a['sample_rate'])==48000 and a['channels']==2
            if fmt!='mp3': assert int(a.get('bits_per_raw_sample') or a['bits_per_sample'])==24
        print('PASS relocated',fmt,flush=True)
        cd=invoke(paths=paths[:1],format=fmt,target=-10)
        track=next(r for r in cd if r['kind']=='saved')
        assert abs(track['lufs']+10)<.21 and track['peak']<=-1.1,track
        assert f'-10 LUFS {fmt.upper()}' in Path(track['key']).parent.name
    match=invoke(paths=paths[:1],target=-10,referenceLUFS=-11.7)
    track=next(r for r in match if r['kind']=='saved')
    assert abs(track['lufs']+11.7)<.11 and '-11.7 LUFS ALAC' in Path(track['key']).parent.name
    measured=invoke(paths=[track['key']],measureOnly=True)[0]['lufs']
    assert measured==track['lufs']
    rows=invoke(paths=paths[:1],format='wav',intraTrackLevel=True)
    intra=next(r for r in rows if r['kind']=='saved')
    assert '曲内音量補正' in Path(intra['key']).parent.name, intra
    intra_manifest=json.loads((Path(intra['key']).parent/'export.json').read_text())
    assert intra_manifest['intraTrackLevel'] is True, intra_manifest
    intra_record=intra_manifest['tracks'][0]['intraTrackLevel']
    assert intra_record['requested'] is True and intra_record['applied'] is False, intra_record
    assert intra_record['skipReason']=='too-short' and intra_record['maxReductionDb']==0, intra_record
    print('PASS standalone OFF/ON intra-track request, folder suffix and per-track record')
    # Repeated transients require both limiting and loudness compensation.
    beats=root/'beats.wav'
    with wave.open(str(beats),'wb') as out:
        out.setparams((2,2,48000,0,'NONE',''))
        for k in range(3*48000):
            sample=20000 if k%7200==3600 else int(5000*math.sin(2*math.pi*500*k/48000))
            out.writeframesraw(struct.pack('<hh',sample,sample))
    cd=invoke(paths=[str(beats)],target=-10,preset='natural',highpass=False)
    limited=next(r for r in cd if r['kind']=='saved')
    assert 3<limited['reduction']<=8 and limited['peak']<=-1.1 and abs(limited['lufs']+10)<=.2,limited
    assert not (root/'Library').exists()
    print('PASS CD targets in four formats and fractional reference level')
    rows=invoke(paths=[str(damaged),str(damaged)],target=-14,matchSelection=True)
    kinds=[r['kind'] for r in rows]
    assert kinds.count('failed')==2 and 'matched' not in kinds and 'saved' not in kinds,rows
    assert not list(root.rglob('.working-*')), 'failed selection left temporary folders'
    print('PASS failed selection emits no matched event or shared loudness target')
    # Cancel restore after the first saved track: untouched tracks must still
    # carry the requested mode and Apollo flag in export.json.
    long=root/'long.wav'
    one=b''.join(struct.pack('<hh',int(4000*math.sin(2*math.pi*440*k/48000)),
                            int(4000*math.sin(2*math.pi*440*k/48000))) for k in range(48000))
    with wave.open(str(long),'wb') as out:
        out.setparams((2,2,48000,0,'NONE',''))
        out.writeframes(one*20)
    cancel_request=root/'cancel-request.json'
    cancel_request.write_text(json.dumps(dict(
        root=str(root),paths=[str(long)]*12,destination=str(root),preset='none',
        format='alac',target=-14,highpass=False,masteringMode='restore')))
    marker=cancel_request.with_suffix('.cancel')
    proc=subprocess.Popen([str(tools/'ChikaEngine'),str(cancel_request)],env={'PATH':'','HOME':tmp},
                          cwd=root,text=True,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
    rows=[]; cancelled=False
    for line in proc.stdout:
        row=json.loads(line); rows.append(row)
        if row['kind']=='saved' and not cancelled:
            marker.write_bytes(b'')
            cancelled=True
    assert proc.wait(timeout=120)==0 and cancelled, rows[-5:]
    assert rows[-1]['kind']=='stopped', rows[-5:]
    start=next(r for r in rows if r['kind']=='start')
    manifest=json.loads((Path(start['key'])/'export.json').read_text())
    not_processed=[t for t in manifest['tracks'] if t['status']=='notProcessed']
    assert not_processed, manifest
    assert all(t['masteringMode']=='restore' and t['apolloRequested'] is False for t in manifest['tracks']), manifest
    print('PASS canceled restore records requested mode for untouched tracks')
    rows=invoke(paths=[paths[0],paths[0]],destination='')
    assert [r['kind'] for r in rows if r['kind']!='progress']==['start','added','skip','done'],rows
    song=json.loads(next(root.glob('Library/*/song.json')).read_text())
    assert len(song['outputs'])==3 and all(abs(s['lufs']+17.5)<.15 for s in song['outputs'])
    assert all((root/q['sample']).is_file() for q in song['cues'])
    assert digest()==hashes
    print('PASS standalone four-way import, deduplication, damaged input, path and signature checks')
