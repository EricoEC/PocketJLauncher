#!/bin/zsh
set -euo pipefail

# Xcode launched from Finder does not inherit the interactive shell PATH.
# upstream Makefile requires these Homebrew-provided build tools.
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

SOURCE_ROOT="${SRCROOT}"
WORKSPACE_NAME="${SOURCE_ROOT:t}"
WORKSPACE_NAME="${WORKSPACE_NAME//[^A-Za-z0-9._-]/_}"
WORK_ROOT="/tmp/PocketJLauncher-${WORKSPACE_NAME}-XcodeBuild"
SOURCE_PARENT="${SOURCE_ROOT%/*}"
SHARED_DEPENDENCIES="${POCKETJ_SHARED_DEPENDENCIES:-${SOURCE_PARENT}/SharedDependencies/PocketJ}"
BOOT_JDK_CACHE="${SHARED_DEPENDENCIES}/BootJDK8"
RUNTIME_CACHE="${SHARED_DEPENDENCIES}/Runtimes"
PRODUCT_APP="${TARGET_BUILD_DIR}/${WRAPPER_NAME}"
PAYLOAD_APP="${WORK_ROOT}/artifacts/Payload/PocketJLauncher.app"
COORDINATOR_FRAMEWORK="${BUILT_PRODUCTS_DIR}/PocketJJITCoordinator.framework"
JIT_HELPER="${BUILT_PRODUCTS_DIR}/PocketJJITHelper.appex"
PAIRING_SOURCE="${SHARED_DEPENDENCIES}/Vendor/PocketJPairing"
PAIRING_CACHE="${POCKETJ_PAIRING_CACHE:-${HOME}/Library/Caches/PocketJPairing/target}"

# Build the additive host module with its pinned lockfile. The existing StikJIT
# static library and computer pairing workflow are not replaced or upgraded.
/bin/zsh "${PAIRING_SOURCE}/build-ios.sh"

mkdir -p "${WORK_ROOT}" "${SHARED_DEPENDENCIES}" "${RUNTIME_CACHE}"
rsync -a --delete \
  --exclude ".git" \
  --exclude "artifacts" \
  --exclude "depends" \
  --exclude "JavaApp/build" \
  --exclude "Natives/build" \
  "${SOURCE_ROOT}/" "${WORK_ROOT}/"

# Downloaded Minecraft runtimes are version-independent build inputs. Keep
# them beside all launcher versions so copied v1.x folders reuse one cache.
rm -rf "${WORK_ROOT}/depends"
ln -s "${RUNTIME_CACHE}" "${WORK_ROOT}/depends"

# Versions link the shared dependencies with relative symlinks such as
# "../../../SharedDependencies/PocketJ/Natives/Frameworks-C-v1.4-1.7". rsync
# copies those links verbatim, so inside WORK_ROOT they resolve to the parent
# of WORK_ROOT instead of the source tree and every link dangles. Bridge that
# one path so the copied links keep working without rewriting project files.
SHARED_BRIDGE="$(dirname "${WORK_ROOT}")/SharedDependencies"
if [[ -d "${SOURCE_PARENT}/SharedDependencies" ]]; then
  [[ -L "${SHARED_BRIDGE}" ]] && rm -f "${SHARED_BRIDGE}"
  if [[ ! -e "${SHARED_BRIDGE}" ]]; then
    ln -s "${SOURCE_PARENT}/SharedDependencies" "${SHARED_BRIDGE}"
  fi
fi

# Natives/build is intentionally excluded from rsync because it is large.
# Remove the staged app explicitly so an old Assets.car or AppIcon PNG can
# never survive into a new install.
rm -rf "${WORK_ROOT}/Natives/build/PocketJLauncher.app"

BOOT_JDK=""
if [[ -x "${BOOT_JDK_CACHE}/Contents/Home/bin/javac" ]]; then
  BOOT_JDK="${BOOT_JDK_CACHE}/Contents/Home/bin"
elif JDK_JAVAC=$(find "${BOOT_JDK_CACHE}" -path "*/Contents/Home/bin/javac" -type f -print -quit 2>/dev/null) &&
     [[ -n "${JDK_JAVAC}" && -x "${JDK_JAVAC}" ]]; then
  BOOT_JDK="${JDK_JAVAC%/javac}"
else
  echo "Shared Boot JDK 8 not found; downloading it into ${BOOT_JDK_CACHE}"
  mkdir -p "${BOOT_JDK_CACHE}"
  ARCHIVE="${BOOT_JDK_CACHE}/jdk8.tar.gz"
  curl -L --fail --retry 3 \
    "https://api.adoptium.net/v3/binary/latest/8/ga/mac/x64/jdk/hotspot/normal/eclipse" \
    -o "${ARCHIVE}"
  tar -xzf "${ARCHIVE}" -C "${BOOT_JDK_CACHE}"
  rm -f "${ARCHIVE}"
  JDK_JAVAC=$(find "${BOOT_JDK_CACHE}" -path "*/Contents/Home/bin/javac" -type f -print -quit)
  if [[ -z "${JDK_JAVAC}" || ! -x "${JDK_JAVAC}" ]]; then
    echo "error: Downloaded Boot JDK 8 does not contain an executable javac"
    exit 1
  fi
  BOOT_JDK="${JDK_JAVAC%/javac}"
fi

# The upstream Makefile expands BOOTJDK as an unquoted shell command. The
# shared dependency directory may contain spaces, so expose the selected JDK
# through one stable, space-free bridge used by both Xcode GUI and CLI builds.
BOOT_JDK_BRIDGE="/tmp/PocketJLauncher-BootJDK8-bin"
rm -f "${BOOT_JDK_BRIDGE}"
ln -s "${BOOT_JDK}" "${BOOT_JDK_BRIDGE}"
BOOT_JDK="${BOOT_JDK_BRIDGE}"

cd "${WORK_ROOT}"
NAMESPACE_STAMP="${WORK_ROOT}/.namespace-com.erico.pocketj-v1"
if [[ ! -f "${NAMESPACE_STAMP}" ]]; then
  # Only regenerable, version-local staging outputs. Never clear shared JREs.
  /opt/homebrew/bin/gmake -C JavaApp clean
  rm -rf "${WORK_ROOT}/Natives/build"
fi
/opt/homebrew/bin/gmake payload \
  JOBS=8 \
  PLATFORM=2 \
  RELEASE=$([[ "${CONFIGURATION}" == "Release" ]] && echo 1 || echo 0) \
  BRANCH=main \
  COMMIT=local \
  BOOTJDK="${BOOT_JDK}" \
  VERBOSE=0
touch "${NAMESPACE_STAMP}"

if [[ ! -x "${PAYLOAD_APP}/PocketJLauncher" ]]; then
  echo "error: PocketJ Launcher payload was not generated"
  exit 1
fi

# A valid Info.plist alone is insufficient: a directory named assets used to
# suppress make's asset catalog target, producing an app with a blank icon.
for icon in Assets.car AppIcon-{Light,Dark,White}{60x60@2x,76x76@2x~ipad}.png; do
  if [[ ! -s "${PAYLOAD_APP}/${icon}" ]]; then
    echo "error: Missing compiled app icon resource: ${icon}"
    exit 1
  fi
done

# Check the executable that is actually embedded. A successful wrapper build
# alone cannot prove Java 25's dlsym(main) contract survives Release linking.
# Drain all output: grep -q can close the pipe early and make dyld_info exit
# with SIGPIPE under pipefail, falsely reporting a missing symbol.
if ! /usr/bin/xcrun dyld_info -exports "${PAYLOAD_APP}/PocketJLauncher" | /usr/bin/grep -E '[[:space:]]_main$' >/dev/null; then
  echo "error: Native launcher does not export _main (required by Java 25 libjli)"
  exit 1
fi

# Do not ship a stale renderer library without the checked ANGLE startup path.
if ! /usr/bin/xcrun dyld_info -exports "${PAYLOAD_APP}/Frameworks/libmobileglues.dylib" | /usr/bin/grep -E '[[:space:]]_pocketj_mobileglues_ready$' >/dev/null; then
  echo "error: Bundled MobileGlues is missing its ANGLE readiness check"
  exit 1
fi

# The Swift compiler generates the host extension-point definition directly
# in the wrapper's Extensions directory. Preserve it while the native payload
# replaces that wrapper; without it ExtensionFoundation reports
# "Failed to add observer".
APPEXT_BACKUP="${WORK_ROOT}/host-extension-points"
rm -rf "${APPEXT_BACKUP}"
mkdir -p "${APPEXT_BACKUP}"
find "${PRODUCT_APP}/Extensions" -maxdepth 1 -type f -name "*.appexpt" \
  -exec cp -p {} "${APPEXT_BACKUP}/" \; 2>/dev/null || true

rsync -a --delete \
  --exclude "_CodeSignature" \
  --exclude "embedded.mobileprovision" \
  "${PAYLOAD_APP}/" "${PRODUCT_APP}/"

mkdir -p "${PRODUCT_APP}/Extensions"
if find "${APPEXT_BACKUP}" -maxdepth 1 -type f -name "*.appexpt" -print -quit | /usr/bin/grep -q .; then
  cp -p "${APPEXT_BACKUP}"/*.appexpt "${PRODUCT_APP}/Extensions/"
else
  echo "error: host extension-point definition (.appexpt) was not generated"
  exit 1
fi

# Restore Xcode-built helper products after the native payload replaces the
# wrapper. Generic ExtensionFoundation extensions live in Extensions/.
mkdir -p "${PRODUCT_APP}/Frameworks" "${PRODUCT_APP}/Extensions"
cp -p "${PAIRING_CACHE}/aarch64-apple-ios/release/libpocketj_pairing.dylib" \
  "${PRODUCT_APP}/Frameworks/libpocketj_pairing.dylib"
cp -p "${PAIRING_SOURCE}/THIRD-PARTY-NOTICES.txt" \
  "${PRODUCT_APP}/PocketJPairing-THIRD-PARTY-NOTICES.txt"
rsync -a --delete "${COORDINATOR_FRAMEWORK}/" \
  "${PRODUCT_APP}/Frameworks/PocketJJITCoordinator.framework/"
rsync -a --delete "${BUILT_PRODUCTS_DIR}/StikJIT.framework/" \
  "${PRODUCT_APP}/Frameworks/StikJIT.framework/"
rsync -a --delete "${JIT_HELPER}/" \
  "${PRODUCT_APP}/Extensions/PocketJJITHelper.appex/"

/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier ${PRODUCT_BUNDLE_IDENTIFIER}" \
  "${PRODUCT_APP}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :BGTaskSchedulerPermittedIdentifiers:0 ${PRODUCT_BUNDLE_IDENTIFIER}.download.*" \
  "${PRODUCT_APP}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable ${EXECUTABLE_NAME}" \
  "${PRODUCT_APP}/Info.plist"

if [[ "${EXECUTABLE_NAME}" != "PocketJLauncher" ]]; then
  mv "${PRODUCT_APP}/PocketJLauncher" "${PRODUCT_APP}/${EXECUTABLE_NAME}"
fi

SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
# Shared build products may inherit Finder/File Provider metadata on the
# enclosing app and nested extension bundles. Apple codesign rejects resource
# forks/Finder info, so strip only metadata from this regenerable product tree.
/usr/bin/xattr -cr "${PRODUCT_APP}"
find "${PRODUCT_APP}" -type f | while IFS= read -r ITEM; do
  if file "${ITEM}" | /usr/bin/grep -q "Mach-O"; then
    # Keep the Xcode-signed helper executable intact until its bundle is
    # re-signed below; signing the bare executable would discard entitlements.
    if [[ "${ITEM}" == "${PRODUCT_APP}/Extensions/PocketJJITHelper.appex/PocketJJITHelper" ]]; then
      continue
    fi
    # File Provider can reattach metadata while the generated app is scanned.
    # Clear the binary and its containing directories immediately before signing.
    SIGN_PATH="${ITEM}"
    while [[ "${SIGN_PATH}" == "${PRODUCT_APP}"* ]]; do
      /usr/bin/xattr -c "${SIGN_PATH}" 2>/dev/null || true
      [[ "${SIGN_PATH}" == "${PRODUCT_APP}" ]] && break
      SIGN_PATH="${SIGN_PATH:h}"
    done
    /usr/bin/codesign --force --sign "${SIGN_IDENTITY}" \
      --timestamp=none "${ITEM}"
  fi
done

# Re-seal nested bundles after their Mach-O files have been signed.
/usr/bin/xattr -cr "${PRODUCT_APP}/Frameworks/PocketJJITCoordinator.framework"
/usr/bin/codesign --force --sign "${SIGN_IDENTITY}" --timestamp=none \
  "${PRODUCT_APP}/Frameworks/PocketJJITCoordinator.framework"
/usr/bin/xattr -cr "${PRODUCT_APP}/Frameworks/StikJIT.framework"
/usr/bin/codesign --force --sign "${SIGN_IDENTITY}" --timestamp=none \
  "${PRODUCT_APP}/Frameworks/StikJIT.framework"
if [[ -d "${PRODUCT_APP}/Extensions/PocketJJITHelper.appex/Frameworks/StikJIT.framework" ]]; then
  /usr/bin/xattr -cr "${PRODUCT_APP}/Extensions/PocketJJITHelper.appex/Frameworks/StikJIT.framework"
  /usr/bin/codesign --force --sign "${SIGN_IDENTITY}" --timestamp=none \
    "${PRODUCT_APP}/Extensions/PocketJJITHelper.appex/Frameworks/StikJIT.framework"
fi
/usr/bin/xattr -cr "${PRODUCT_APP}/Extensions/PocketJJITHelper.appex"
/usr/bin/codesign --force --sign "${SIGN_IDENTITY}" --preserve-metadata=entitlements --timestamp=none \
  "${PRODUCT_APP}/Extensions/PocketJJITHelper.appex"

echo "PocketJ Launcher engine embedded into ${PRODUCT_APP}"
