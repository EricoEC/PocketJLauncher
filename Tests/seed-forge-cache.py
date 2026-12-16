"""Build a minimal cache from a successful official 61.2.5 installation."""
from pathlib import Path
import hashlib, json, shutil, sys, tempfile, zipfile

source, installer = map(Path, sys.argv[1:])
qa = Path.home() / 'Library/Caches/PocketJ-QA'
for folder in ('artifacts','fixtures/clean','fixtures/incomplete','fixtures/corrupted','reports','runs'):
    (qa / folder).mkdir(parents=True, exist_ok=True)
known = {'74513382a8b92ca003530a4300318d355132b0e1':'61.2.5',
         'd110e0020d37995f8d7bf92fb6b90b0aa34ec4c2':'61.2.4'}
installer_sha = hashlib.sha1(installer.read_bytes()).hexdigest()
cache = qa / ('artifacts/forge-' + known[installer_sha])
if cache.exists():
    sys.exit('Cache already exists: ' + str(cache))

def checked(path, sha):
    if hashlib.sha1(path.read_bytes()).hexdigest() != sha:
        raise ValueError('Bad SHA-1: ' + str(path))

with tempfile.TemporaryDirectory(dir=qa) as tmp:
    stage = Path(tmp) / 'seed'
    def put(path, rel, sha):
        dst = stage / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dst)
        checked(dst, sha)
        dst.chmod(0o444)
    put(installer, 'installer.jar', installer_sha)
    with zipfile.ZipFile(stage / 'installer.jar') as z:
        profiles = [json.loads(z.read(k)) for k in ('install_profile.json','version.json')]
        for profile in profiles:
            for lib in profile['libraries']:
                a = lib['downloads']['artifact']
                if a['url'] and 'maven/'+a['path'] not in z.namelist():
                    rel = 'libraries/'+a['path']
                    if not (stage / rel).exists():
                        put(source / rel, rel, a['sha1'])
    base = 'versions/1.21.11/1.21.11'
    put(source / (base+'.jar'), base+'.jar', 'ba2df812c2d12e0219c489c4cd9a5e1f0760f5bd')
    meta = json.loads((source / (base+'.json')).read_bytes())
    if meta['downloads']['client']['sha1'] != 'ba2df812c2d12e0219c489c4cd9a5e1f0760f5bd':
        raise ValueError('Wrong Minecraft metadata')
    (stage / (base+'.json')).write_text(json.dumps(meta))
    maps = 'libraries/net/minecraft/client/1.21.11/client-1.21.11-mappings.tsrg'
    put(source / maps, maps, 'f9240aaa50a06c04d8e285772ba16a340ddc5aef')
    stage.rename(cache)
print(cache)
