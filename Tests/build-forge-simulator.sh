#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$HOME/Library/Caches/PocketJ-QA"
seed="$qa/fixtures/clean/61.2.5"
test -f "$seed/versions/1.21.11-forge-61.2.5/1.21.11-forge-61.2.5.json" || { echo 'Run Tests/run-forge-integration.sh first'; exit 1; }
app=$(mktemp -d "$qa/runs/host.XXXXXX")/ForgeQA.app
mkdir "$app"
xcrun --sdk iphonesimulator clang -target arm64-apple-ios16.0-simulator -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" -fobjc-arc -framework UIKit -framework Foundation -INatives/installer Tests/forge-simulator.m Natives/installer/PJLoaderInstallCoordinator.m -o "$app/ForgeQA"
cat >"$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.erico.pocketj.forgeqa</string>
<key>CFBundleExecutable</key><string>ForgeQA</string>
<key>CFBundleName</key><string>ForgeQA</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST
cp -cR "$seed" "$app/fixture"
codesign --force -s - "$app"
echo "$app"
