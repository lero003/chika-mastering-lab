"""Probe LAME frame boundaries with tagged FLAC inputs and embedded artwork."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

tools = Path(sys.argv[1]).resolve() / 'Contents/MacOS'
with tempfile.TemporaryDirectory(prefix='mp3 boundary ') as directory:
    root = Path(directory)
    cover = root / 'cover.jpg'
    subprocess.run(['ffmpeg','-loglevel','error','-f','lavfi','-i','color=c=seagreen:s=120x120',
                    '-frames:v','1',cover], check=True)
    counts = [48000,48001,48127,48383,48384,48385,49535,49536,49537,133333,144001,144143,192019]
    paths = []
    for count in counts:
        source = root / f'{count}.flac'
        subprocess.run(['ffmpeg','-loglevel','error','-f','lavfi','-i','sine=frequency=330:sample_rate=48000:duration=5',
                        '-i',cover,'-filter:a',f'atrim=end_sample={count}','-map','0:a','-map','1:v',
                        '-c:v','copy','-disposition:v','attached_pic','-metadata','title=試験曲',source],check=True)
        paths.append(str(source))
    request = root / 'request.json'
    request.write_text(json.dumps(dict(paths=paths,root=directory,destination=directory,format='mp3',
                                       highpass=False,target=-14,preset='natural')))
    rows = [json.loads(line) for line in subprocess.check_output([tools/'ChikaEngine',request],text=True,
                                                                timeout=120).splitlines()]
    saved = [r for r in rows if r['kind']=='saved']
    assert len(saved)==len(counts),rows
    for row in saved:
        path = Path(row['key'])
        streams = json.loads(subprocess.check_output([tools/'ffprobe','-v','error','-of','json',
                                                     '-show_streams',path]))['streams']
        assert any(s['disposition']['attached_pic'] for s in streams)
        audio = subprocess.check_output([tools/'ffmpeg','-v','error','-i',path,'-map','0:a','-f','f32le','-'])
        assert len(audio)==8*int(path.stem)
    print('PASS exact MP3 duration and artwork for',len(counts),'frame counts')
