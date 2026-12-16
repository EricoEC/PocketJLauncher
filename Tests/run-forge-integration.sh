#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
repo=$PWD
qa="$HOME/Library/Caches/PocketJ-QA"
build=${1:-61.2.5}
case "$build" in
  61.2.5) sha=74513382a8b92ca003530a4300318d355132b0e1 ;;
  61.2.4) sha=d110e0020d37995f8d7bf92fb6b90b0aa34ec4c2 ;;
  *) echo "No trusted fixture for $build"; exit 2 ;;
esac
cache="$qa/artifacts/forge-$build"
[[ -f "$cache/installer.jar" ]] || { echo 'Run python3 Tests/seed-forge-cache.py GAME_ROOT INSTALLER_JAR first'; exit 1; }
run=$(mktemp -d "$qa/runs/forge.XXXXXX")
trap 'rm -rf "$run"' EXIT
clang -fobjc-arc -Wno-incompatible-pointer-types -framework Foundation -INatives/installer Tests/forge-integration.m Natives/installer/PJLoaderInstallCoordinator.m -o "$run/check"
root="$run/测试 实例"
cp -cR "$cache" "$root" || cp -R "$cache" "$root"
cd "$root"
echo "$sha  installer.jar" | shasum -c -
unzip -qo installer.jar install_profile.json version.json
unzip -Z1 installer.jar >entries
PJ_FORGE_FIXTURE="$root" node "$repo/Tests/v18-download-tests.mjs"
printf 'sentinel' >launcher_profiles.json
log="$qa/reports/${run##*/}.log"
run_patch() {
  local stage
  stage=$("$run/check" "$root" start)
  ln -sfn "$stage" "$run/target"
  "$(/usr/libexec/java_home -v 21)/bin/java" -Djava.awt.headless=true -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=1 -Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=1 -Xmx768m -jar installer.jar --installClient "$run/target" >>"$log" 2>&1 || { tail -30 "$log"; exit 1; }
  "$run/check" "$root" verify
  "$run/check" "$root" reuse
  test "$(cat launcher_profiles.json)" = sentinel
  echo "f2a31288eeb181a9004f90c8921fe76196e72bf1  $jar" | shasum -c -
}
jar=libraries/net/minecraftforge/forge/1.21.11-$build/forge-1.21.11-$build-client.jar
[[ ! -e "$jar" ]]
run_patch
fixture="$qa/fixtures/clean/$build"
if [[ ! -d "$fixture" ]]; then
  mkdir -p "$fixture"
  cp -cR versions libraries .pocketj-cache "$fixture/"
fi
printf X | dd of="$jar" bs=1 seek=100 conv=notrunc 2>/dev/null
"$run/check" "$root" reject
run_patch
mv "$jar" "$jar.hidden"
"$run/check" "$root" reject
echo "PASS: clean generation, interrupted checkpoint, reuse, same-size corruption repair, missing product. $log"
