"""Bundle the reviewed application resources, never external web pages at runtime."""
from pathlib import Path
import hashlib, json, re, os, subprocess, time, concurrent.futures, tempfile
here=Path(__file__).resolve().parent
out=here/'ios/Site'
manifest=json.loads((here/'assets.json').read_text('utf8'))
assert manifest['source']=='16d3be734ec72af518ba75b1ac79221e4b511bcc'
def sha(b):return hashlib.sha256(b).hexdigest()
def load(item):
    name,h=item
    assert re.fullmatch('[A-Za-z0-9_./-]+',name) and '..' not in name and not name.startswith('/')
    path=out/name
    path.parent.mkdir(parents=True,exist_ok=True)
    for d in [here/'beta',out,here.parent/'community/public',here.parent.parent/'site']:
        p=d/name
        if p.is_file() and sha(p.read_bytes())==h:
            blob=p.read_bytes()
            break
    else:
        url='https://www.helious.xyz/pro3/'+name
        with tempfile.TemporaryDirectory() as folder:
            partial=Path(folder)/'resource.part'
            for attempt in range(3):
                result=subprocess.run([
                    'curl','--proto','=https','-fSs','--connect-timeout','15',
                    '--max-time','180','--speed-limit','512','--speed-time','25',
                    '--max-filesize','16777216','--continue-at','-','--output',str(partial),
                    '-A','HeliousStudioBuild/1','--',url
                ],timeout=195)
                if result.returncode==0:
                    blob=partial.read_bytes()
                    if sha(blob)==h:
                        break
                if result.returncode in (0, 33, 36, 22):
                    partial.unlink(missing_ok=True)
                time.sleep(2)
            else:
                raise RuntimeError('Unable to verify resource: '+name)
    if name=='index.html':
        # Public site scripts and the store entry are not part of internal TestFlight.
        text=blob.decode('utf8')
        for src in ('./previous.js','./support-site.mjs'):
            text=re.sub(r'<script [^>]*src="'+re.escape(src)+r'"></script>', '',text)
        text=re.sub(r'<link rel="stylesheet" href="\./contact-v1\.css">', '', text)
        text=re.sub(r'(\./cdk\.(?:css|js))\?[^"]+', r'\1', text)
        assert all(s not in text for s in ('support-site.mjs','previous.js','contact-v1.css','goofish.com'))
        text=re.sub(r'<div id="flowChoice".+?</div>','',text,flags=re.S)
        blob=text.encode('utf-8')
    path.write_bytes(blob)
    return len(blob)
with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
    sizes=list(pool.map(load,manifest['checks'].items()))
assert {p.relative_to(out).as_posix()for p in out.rglob('*') if p.is_file()}==set(manifest['checks'])
pins=json.loads((here/'mobile-assets.json').read_text())
assert pins.keys()==manifest['checks'].keys() and all(sha((out/n).read_bytes())==h for n,h in pins.items())
print("Packaged",len(sizes),"files",sum(sizes),"bytes",manifest['source'])
