#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# NovaSeek Automated Clean IPA Builder & Validator (macOS / Xcode 16+)
# Produces:
#   Build/IPA/NovaSeek.ipa
#   Build/Logs/xcodegen.log
#   Build/Logs/xcodebuild.log
#   Build/Logs/codesign.log
#   Build/Logs/validate_ipa.log
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

mkdir -p Build/IPA Build/Logs
rm -rf Build/DerivedData Build/Staging Build/IPA/NovaSeek.ipa

echo "==> [1/5] Generating NovaSeek.xcodeproj via XcodeGen..."
xcodegen generate > Build/Logs/xcodegen.log 2>&1

echo "==> [2/5] Compiling Release arm64 iOS Application & Share Extension..."
xcodebuild build \
    -project NovaSeek.xcodeproj \
    -scheme NovaSeek \
    -configuration Release \
    -sdk iphoneos \
    -derivedDataPath Build/DerivedData \
    ARCHS="arm64" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    > Build/Logs/xcodebuild.log 2>&1

BUILT_APP="Build/DerivedData/Build/Products/Release-iphoneos/NovaSeek.app"
if [[ ! -d "$BUILT_APP" ]]; then
    echo "ERROR: Built NovaSeek.app not found at ${BUILT_APP}" >&2
    tail -n 50 Build/Logs/xcodebuild.log >&2
    exit 1
fi

echo "==> [3/5] Staging Payload & Performing Inside-Out Code Signing..."
mkdir -p Build/Staging/Payload
cp -R "$BUILT_APP" Build/Staging/Payload/NovaSeek.app
find Build/Staging/Payload -name ".DS_Store" -delete

STAGED_APP="Build/Staging/Payload/NovaSeek.app"
: > Build/Logs/codesign.log

# 1. Sign all embedded Frameworks first
if [[ -d "${STAGED_APP}/Frameworks" ]]; then
    for fw in "${STAGED_APP}/Frameworks/"*.framework; do
        [[ -e "$fw" ]] || continue
        echo "Signing framework: $fw" >> Build/Logs/codesign.log
        codesign --force --sign - --timestamp=none "$fw" >> Build/Logs/codesign.log 2>&1
    done
fi

# 2. Sign all embedded App Extensions (.appex) in PlugIns/ second
if [[ -d "${STAGED_APP}/PlugIns" ]]; then
    for appex in "${STAGED_APP}/PlugIns/"*.appex; do
        [[ -e "$appex" ]] || continue
        echo "Signing app extension: $appex" >> Build/Logs/codesign.log
        codesign --force --sign - --timestamp=none "$appex" >> Build/Logs/codesign.log 2>&1
    done
fi

# 3. Sign main NovaSeek.app bundle last (without restricted unprovisioned entitlements so Sideloadly signs cleanly)
echo "Signing host application: ${STAGED_APP}" >> Build/Logs/codesign.log
codesign --force --sign - --timestamp=none "$STAGED_APP" >> Build/Logs/codesign.log 2>&1

echo "==> [4/5] Packaging Clean Sideloadly-Compatible Build/IPA/NovaSeek.ipa..."
(
    cd Build/Staging
    zip -qryX "$ROOT_DIR/Build/IPA/NovaSeek.ipa" Payload
)
rm -rf Build/Staging Build/DerivedData

echo "==> [5/5] Running Mandatory 12-Point IPA Validation (Scripts/validate_ipa.sh)..."
bash Scripts/validate_ipa.sh Build/IPA/NovaSeek.ipa | tee Build/Logs/validate_ipa.log
