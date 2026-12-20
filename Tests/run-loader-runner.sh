#!/bin/bash
# Supply a detached, fully seeded instance with installer.jar and client mappings.
# Never let the official processors write to the source fixture or linked folders.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
javac --release 8 -d "$work" JavaApp/src/launcher/com/erico/pocketj/Loader{Runner,Output}.java
clang -fobjc-arc -Wno-incompatible-pointer-types -framework Foundation -INatives/installer Tests/loader-output-check.m Natives/installer/PJLoaderInstallCoordinator.m -o "$work/check"
[[ $# -gt 0 ]] || exit 2
for source in "$@"; do
    root=$(mktemp -d "$work/loader.XXXXXX")
    cp -cR "$source/versions" "$source/libraries" "$source/installer.jar" "$root/"
    [[ -z $(find "$root" -type l -print -quit) ]] || exit 3
    (
        cd "$root"
        unzip -qo installer.jar install_profile.json version.json
        printf '{"profiles":{}}' > launcher_profiles.json
        mode=$(python3 - <<'PY'
import json,pathlib,hashlib
p=json.load(open('install_profile.json'))
v=json.load(open('version.json'))
g,a,b,*c=p['data']['PATCHED']['client'][1:-1].split(':')
assert all(x not in ('','.','..') and '/' not in x for x in [g,a,b]+c)
jar=pathlib.Path('libraries',*g.split('.'),a,b,'-'.join([a,b]+c)+'.jar')
jar.unlink(missing_ok=True)
if v['id'].startswith('neoforge-'):
    mc=p['minecraft']; version=p['data']['MOJMAPS']['client'].split(':')[2]
    mapping=pathlib.Path(f'libraries/net/minecraft/client/{version}/client-{version}-mappings.txt')
    assert hashlib.sha1(mapping.read_bytes()).hexdigest()==json.load(open(f'versions/{mc}/{mc}.json'))['downloads']['client_mappings']['sha1']
    print('mapped')
PY
)
        run() { java -Xmx768m -Djava.awt.headless=true -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=1 -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=1 -cp "installer.jar:$work" com.erico.pocketj.LoaderRunner "$root/installer.jar" "$root" "$mode"; }
        touch pause
        run >cancel.log 2>&1 & pid=$!
        for ((i=0;i<100;i++)); do [[ $(cat progress 2>/dev/null || :) == paused ]] && break; sleep .1; done
        touch cancel
        if wait "$pid"; then exit 4; fi
        grep -qx cancelled progress
        rm pause cancel progress
        touch pause
        run >run.log 2>&1 & pid=$!
        for ((i=0;i<100;i++)); do [[ $(cat progress 2>/dev/null || :) == paused ]] && break; sleep .1; done
        grep -qx paused progress || { rm pause; wait "$pid"; exit 5; }
        rm pause
        wait "$pid" || { tail -30 run.log; exit 6; }
        grep -qx verify progress
        grep -q 'MainClass:' run.log
        "$work/check" "$root"
    )
done
