#!/usr/bin/env bash
# scripts/make-ipa.sh — unsigned iOS 15 IPA, ready for TrollStore
# Runs on macOS with Xcode + XcodeGen. Produces build/AntiGem.ipa with
# Payload/AntiGem.app and the TrollStore entitlement set applied by ldid.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT}/build"
APP_NAME="AntiGem"
ENTITLEMENTS="${ROOT}/scripts/trollstore-entitlements.plist"
SCHEME="AntiGem"
PROJECT="${ROOT}/ios/${APP_NAME}.xcodeproj"

log() { printf '\033[1;36m[ipa]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[ipa] %s\033[0m\n' "$*" >&2; exit 1; }

# ---- 0. Prerequisites -------------------------------------------------------
command -v xcodebuild >/dev/null || die "xcodebuild not found (need macOS + Xcode)"
command -v xcodegen   >/dev/null || die "xcodegen not found (brew install xcodegen)"

# ldid is preferred: TrollStore reads ldid-style ad-hoc signatures and honours
# the injected entitlements. codesign is the fallback and works, but AMFI is
# pickier about a -s - signature that carries platform-application.
LDID="$(command -v ldid || true)"
if [[ -z "${LDID}" ]]; then
  log "ldid missing — falling back to codesign -s - (install ldid: brew install ldid)"
fi

# ---- 1. Generate the Xcode project -----------------------------------------
log "generating project"
rm -rf "${PROJECT}"
( cd "${ROOT}/ios" && xcodegen generate --spec project.yml --quiet ) || die "xcodegen failed"
[[ -d "${PROJECT}" ]] || die "xcodegen produced no project at ${PROJECT}"

# ---- 2. Build unsigned ------------------------------------------------------
log "building (Release, iphoneos, unsigned)"
xcodebuild \
  -project "${PROJECT}" \
  -scheme "${SCHEME}" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "${BUILD_DIR}/dd" \
  IPHONEOS_DEPLOYMENT_TARGET=15.0 \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  build | tee "${BUILD_DIR}/xcodebuild.log" | grep -E "error:|warning: .*(deprecated|unavailable)|BUILD" || true

APP_PATH="$(find "${BUILD_DIR}/dd/Build/Products/Release-iphoneos" -maxdepth 1 -name '*.app' -print -quit)"
[[ -d "${APP_PATH:-/nonexistent}" ]] || die "build produced no .app (see ${BUILD_DIR}/xcodebuild.log)"

# ---- 3. Verify the binary really targets iOS 15 -----------------------------
BIN="${APP_PATH}/${APP_NAME}"
if command -v otool >/dev/null; then
  MINOS="$(otool -l "${BIN}" | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; exit}')"
  log "binary minos: ${MINOS:-unknown}"
  case "${MINOS}" in
    15.*|1[0-4].*|"") : ;;
    *) die "minos ${MINOS} > 15.0 — an iOS 15 device will refuse this IPA" ;;
  esac
fi

# ---- 4. Package Payload/ ----------------------------------------------------
log "packaging"
rm -rf "${BUILD_DIR}/Payload" "${BUILD_DIR}/${APP_NAME}.ipa"
mkdir -p "${BUILD_DIR}/Payload"
cp -R "${APP_PATH}" "${BUILD_DIR}/Payload/"
# Strip anything Xcode left behind that a device build never loads.
rm -rf "${BUILD_DIR}/Payload/${APP_NAME}.app/_CodeSignature" \
       "${BUILD_DIR}/Payload/${APP_NAME}.app/SC_Info"

# ---- 5. Sign ad-hoc with TrollStore entitlements ---------------------------
if [[ -n "${LDID}" ]]; then
  log "ldid -S${ENTITLEMENTS}"
  "${LDID}" -S"${ENTITLEMENTS}" "${BUILD_DIR}/Payload/${APP_NAME}.app/${APP_NAME}"
else
  log "codesign ad-hoc"
  codesign --force --sign - \
    --entitlements "${ENTITLEMENTS}" \
    --timestamp=none \
    "${BUILD_DIR}/Payload/${APP_NAME}.app"
fi

# ---- 6. Zip ----------------------------------------------------------------
( cd "${BUILD_DIR}" && zip -qry "${APP_NAME}.ipa" Payload )
SIZE="$(du -h "${BUILD_DIR}/${APP_NAME}.ipa" | cut -f1)"
log "done → ${BUILD_DIR}/${APP_NAME}.ipa (${SIZE})"
log "transfer to device, open in TrollStore, install"
