#!/usr/bin/env bash
set -uo pipefail

# ==============================================================================
# NovaSeek IPA Comprehensive Validator (12 Mandatory Checks — Sideloadly Ready)
# Returns:
#   PASS    (exit 0) — All mandatory checks succeeded without warnings
#   WARNING (exit 0) — All mandatory checks succeeded, non-fatal warnings noted
#   FAIL    (exit 1) — Structural, plist, extension, or signature defect found
# ==============================================================================

IPA_PATH="${1:-Build/IPA/NovaSeek.ipa}"
FAIL_COUNT=0
WARN_COUNT=0
PASS_COUNT=0

log_pass() {
    echo "[PASS] $1"
    PASS_COUNT=$((PASS_COUNT + 1))
}

log_warn() {
    echo "[WARNING] $1"
    WARN_COUNT=$((WARN_COUNT + 1))
}

log_fail() {
    echo "[FAIL] $1"
    FAIL_COUNT=$((FAIL_COUNT + 1))
}

plist_val() {
    local plist_file="$1"
    local key_path="$2"
    /usr/libexec/PlistBuddy -c "Print :${key_path}" "$plist_file" 2>/dev/null || true
}

echo "=================================================================="
echo "NovaSeek IPA Automated Validator"
echo "Target IPA: ${IPA_PATH}"
echo "Timestamp:  $(date -u +"%Y-%m-%dT%H:%M:%SZ")"
echo "=================================================================="

# ------------------------------------------------------------------------------
# CHECK 1: Verify IPA exists and is non-empty
# ------------------------------------------------------------------------------
echo "--- [Check 1/12] IPA File Presence & Size ---"
if [[ ! -f "$IPA_PATH" ]]; then
    log_fail "IPA file does not exist at '${IPA_PATH}'."
    echo "FINAL VERDICT: FAIL"
    exit 1
fi

IPA_SIZE=$(stat -f%z "$IPA_PATH" 2>/dev/null || stat -c%s "$IPA_PATH" 2>/dev/null || echo 0)
if [[ "$IPA_SIZE" -lt 102400 ]]; then
    log_fail "IPA file size (${IPA_SIZE} bytes) is suspiciously small (< 100 KB)."
else
    log_pass "IPA exists and is ${IPA_SIZE} bytes."
fi

# ------------------------------------------------------------------------------
# CHECK 2: Verify ZIP archive integrity
# ------------------------------------------------------------------------------
echo "--- [Check 2/12] ZIP Archive Integrity ---"
if unzip -t "$IPA_PATH" >/dev/null 2>&1; then
    log_pass "ZIP archive CRC and structure test passed."
else
    log_fail "IPA ZIP archive is corrupted (unzip -t failed)."
    echo "FINAL VERDICT: FAIL"
    exit 1
fi

# ------------------------------------------------------------------------------
# CHECK 3: Unpack IPA into temporary directory
# ------------------------------------------------------------------------------
echo "--- [Check 3/12] Temporary Extraction ---"
WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/novaseek_ipa_validate.XXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT

if unzip -q "$IPA_PATH" -d "$WORK_DIR"; then
    log_pass "Extracted IPA cleanly into temporary inspection directory."
else
    log_fail "Failed to unpack IPA into temporary directory."
    echo "FINAL VERDICT: FAIL"
    exit 1
fi

# ------------------------------------------------------------------------------
# CHECK 4: Verify Payload/NovaSeek.app exists
# ------------------------------------------------------------------------------
echo "--- [Check 4/12] Main App Bundle Presence ---"
APP_BUNDLE="${WORK_DIR}/Payload/NovaSeek.app"
if [[ -d "$APP_BUNDLE" ]]; then
    log_pass "Found Payload/NovaSeek.app bundle."
else
    log_fail "Payload/NovaSeek.app directory is missing inside IPA."
    echo "FINAL VERDICT: FAIL"
    exit 1
fi

# ------------------------------------------------------------------------------
# CHECK 5: Validate Main App Info.plist
# ------------------------------------------------------------------------------
echo "--- [Check 5/12] Main App Info.plist Validation ---"
MAIN_PLIST="${APP_BUNDLE}/Info.plist"
if [[ ! -f "$MAIN_PLIST" ]]; then
    log_fail "Payload/NovaSeek.app/Info.plist is missing."
else
    if plutil -lint "$MAIN_PLIST" >/dev/null 2>&1; then
        log_pass "Main Info.plist passed plutil syntax lint."
    else
        log_fail "Main Info.plist is malformed."
    fi

    MAIN_BUNDLE_ID=$(plist_val "$MAIN_PLIST" "CFBundleIdentifier")
    MAIN_EXEC=$(plist_val "$MAIN_PLIST" "CFBundleExecutable")
    MAIN_PKG_TYPE=$(plist_val "$MAIN_PLIST" "CFBundlePackageType")
    MAIN_SHORT_VER=$(plist_val "$MAIN_PLIST" "CFBundleShortVersionString")
    MAIN_BUILD_VER=$(plist_val "$MAIN_PLIST" "CFBundleVersion")
    MAIN_MIN_OS=$(plist_val "$MAIN_PLIST" "MinimumOSVersion")
    MAIN_FACEID_DESC=$(plist_val "$MAIN_PLIST" "NSFaceIDUsageDescription")
    HAS_LAUNCH=$(/usr/libexec/PlistBuddy -c "Print :UILaunchScreen" "$MAIN_PLIST" 2>/dev/null || echo "")

    if [[ -z "$MAIN_BUNDLE_ID" || "$MAIN_BUNDLE_ID" == *'$('* ]]; then
        log_fail "Invalid or unexpanded main CFBundleIdentifier: '${MAIN_BUNDLE_ID}'."
    elif [[ "$MAIN_PKG_TYPE" != "APPL" ]]; then
        log_fail "Main CFBundlePackageType must be 'APPL', got '${MAIN_PKG_TYPE}'."
    elif [[ -z "$MAIN_EXEC" || -z "$MAIN_SHORT_VER" || -z "$MAIN_BUILD_VER" || -z "$MAIN_MIN_OS" ]]; then
        log_fail "Main Info.plist is missing required executable/version/MinimumOSVersion keys."
    elif [[ -z "$HAS_LAUNCH" || -z "$MAIN_FACEID_DESC" ]]; then
        log_fail "Main Info.plist is missing UILaunchScreen or NSFaceIDUsageDescription (XcodeGen overwrite regression!)."
    else
        log_pass "Main Info.plist complete (ID=${MAIN_BUNDLE_ID}, v${MAIN_SHORT_VER} [${MAIN_BUILD_VER}], iOS ${MAIN_MIN_OS}+)."
    fi
fi

# ------------------------------------------------------------------------------
# CHECK 6 & 7: Inspect Nested App Extensions & NSExtension Placeholder Attributes
# ------------------------------------------------------------------------------
echo "--- [Check 6/12] Nested App Extensions Discovery (PlugIns/) ---"
PLUGINS_DIR="${APP_BUNDLE}/PlugIns"
APPEX_LIST=()
if [[ -d "$PLUGINS_DIR" ]]; then
    while IFS= read -r -d '' appex; do
        APPEX_LIST+=("$appex")
    done < <(find "$PLUGINS_DIR" -maxdepth 1 -name "*.appex" -print0)
fi

if [[ "${#APPEX_LIST[@]}" -eq 0 ]]; then
    log_fail "No App Extensions (.appex) found in Payload/NovaSeek.app/PlugIns/ (expected NovaSeekShareExtension.appex)."
else
    log_pass "Found ${#APPEX_LIST[@]} embedded App Extension(s) in PlugIns/."
fi

echo "--- [Check 7/12] NSExtension & Placeholder Attributes Check (Sideloadly IXErrorDomain Guard) ---"
SEEN_BUNDLE_IDS=("$MAIN_BUNDLE_ID")

for appex in "${APPEX_LIST[@]}"; do
    APPEX_NAME=$(basename "$appex")
    EXT_PLIST="${appex}/Info.plist"

    if [[ ! -f "$EXT_PLIST" ]]; then
        log_fail "${APPEX_NAME}: Info.plist is missing."
        continue
    fi
    if ! plutil -lint "$EXT_PLIST" >/dev/null 2>&1; then
        log_fail "${APPEX_NAME}: Info.plist failed plutil syntax validation."
        continue
    fi

    EXT_PKG_TYPE=$(plist_val "$EXT_PLIST" "CFBundlePackageType")
    if [[ "$EXT_PKG_TYPE" != "XPC!" ]]; then
        log_fail "${APPEX_NAME}: CFBundlePackageType must be 'XPC!', got '${EXT_PKG_TYPE}'."
    fi

    NS_EXT_CHECK=$(/usr/libexec/PlistBuddy -c "Print :NSExtension" "$EXT_PLIST" 2>/dev/null || echo "")
    EXT_POINT=$(plist_val "$EXT_PLIST" "NSExtension:NSExtensionPointIdentifier")
    EXT_CLASS=$(plist_val "$EXT_PLIST" "NSExtension:NSExtensionPrincipalClass")
    EXT_STORYBOARD=$(plist_val "$EXT_PLIST" "NSExtension:NSExtensionMainStoryboard")
    EXT_ACT_RULE=$(/usr/libexec/PlistBuddy -c "Print :NSExtension:NSExtensionAttributes:NSExtensionActivationRule" "$EXT_PLIST" 2>/dev/null || echo "")

    if [[ -z "$NS_EXT_CHECK" ]]; then
        log_fail "${APPEX_NAME}: CRITICAL — 'NSExtension' dictionary is MISSING (causes IXErrorDomain Code=2 / Code=17!)."
    elif [[ -z "$EXT_POINT" ]]; then
        log_fail "${APPEX_NAME}: 'NSExtensionPointIdentifier' is missing inside NSExtension."
    elif [[ -z "$EXT_CLASS" && -z "$EXT_STORYBOARD" ]]; then
        log_fail "${APPEX_NAME}: Neither NSExtensionPrincipalClass nor NSExtensionMainStoryboard is set."
    elif [[ "$EXT_POINT" == "com.apple.share-services" && -z "$EXT_ACT_RULE" ]]; then
        log_fail "${APPEX_NAME}: Share Extension is missing NSExtensionAttributes:NSExtensionActivationRule."
    else
        log_pass "${APPEX_NAME}: NSExtension dictionary valid (Point=${EXT_POINT}, PrincipalClass=${EXT_CLASS})."
    fi
done

# ------------------------------------------------------------------------------
# CHECK 8: Bundle Identifiers & Version Synchronization
# ------------------------------------------------------------------------------
echo "--- [Check 8/12] Bundle Identifiers & Version Hierarchy ---"
BUNDLE_HIERARCHY_OK=1
for appex in "${APPEX_LIST[@]}"; do
    APPEX_NAME=$(basename "$appex")
    EXT_PLIST="${appex}/Info.plist"
    EXT_ID=$(plist_val "$EXT_PLIST" "CFBundleIdentifier")
    EXT_SHORT_VER=$(plist_val "$EXT_PLIST" "CFBundleShortVersionString")
    EXT_BUILD_VER=$(plist_val "$EXT_PLIST" "CFBundleVersion")

    if [[ "$EXT_ID" != "${MAIN_BUNDLE_ID}."* ]]; then
        log_fail "${APPEX_NAME}: Bundle ID '${EXT_ID}' is NOT prefixed by host '${MAIN_BUNDLE_ID}.'"
        BUNDLE_HIERARCHY_OK=0
    fi
    for existing_id in "${SEEN_BUNDLE_IDS[@]}"; do
        if [[ "$existing_id" == "$EXT_ID" ]]; then
            log_fail "${APPEX_NAME}: Duplicate CFBundleIdentifier '${EXT_ID}'."
            BUNDLE_HIERARCHY_OK=0
        fi
    done
    SEEN_BUNDLE_IDS+=("$EXT_ID")

    if [[ "$EXT_SHORT_VER" != "$MAIN_SHORT_VER" || "$EXT_BUILD_VER" != "$MAIN_BUILD_VER" ]]; then
        log_fail "${APPEX_NAME}: Version mismatch (${EXT_SHORT_VER}/${EXT_BUILD_VER}) vs host app (${MAIN_SHORT_VER}/${MAIN_BUILD_VER})."
        BUNDLE_HIERARCHY_OK=0
    fi
done

if [[ "$BUNDLE_HIERARCHY_OK" -eq 1 ]]; then
    log_pass "All Bundle Identifiers and CFBundleShortVersionString/CFBundleVersion match hierarchy rules."
fi

# ------------------------------------------------------------------------------
# CHECK 9: Required Executables, Frameworks & arm64 Slices
# ------------------------------------------------------------------------------
echo "--- [Check 9/12] Required Mach-O Binaries & Frameworks ---"
BINARIES_OK=1
MAIN_BIN="${APP_BUNDLE}/${MAIN_EXEC}"
if [[ ! -f "$MAIN_BIN" ]]; then
    log_fail "Main executable '${MAIN_BIN}' is missing."
    BINARIES_OK=0
else
    ARCHS=$(lipo -archs "$MAIN_BIN" 2>/dev/null || echo "")
    if [[ "$ARCHS" != *"arm64"* ]]; then
        log_fail "Main executable does not contain an arm64 slice (archs='${ARCHS}')."
        BINARIES_OK=0
    fi
fi

for appex in "${APPEX_LIST[@]}"; do
    EXT_EXEC=$(plist_val "${appex}/Info.plist" "CFBundleExecutable")
    EXT_BIN="${appex}/${EXT_EXEC}"
    if [[ ! -f "$EXT_BIN" ]]; then
        log_fail "Extension executable '${EXT_BIN}' is missing."
        BINARIES_OK=0
    else
        EXT_ARCHS=$(lipo -archs "$EXT_BIN" 2>/dev/null || echo "")
        if [[ "$EXT_ARCHS" != *"arm64"* ]]; then
            log_fail "Extension '${EXT_EXEC}' missing arm64 slice (archs='${EXT_ARCHS}')."
            BINARIES_OK=0
        fi
    fi
done

if [[ -d "${APP_BUNDLE}/Frameworks" ]]; then
    while IFS= read -r -d '' fw; do
        FW_NAME=$(basename "$fw")
        FW_EXEC=$(plist_val "${fw}/Info.plist" "CFBundleExecutable")
        if [[ -z "$FW_EXEC" || ! -f "${fw}/${FW_EXEC}" ]]; then
            log_fail "Embedded framework '${FW_NAME}' is missing its binary '${FW_EXEC}'."
            BINARIES_OK=0
        fi
    done < <(find "${APP_BUNDLE}/Frameworks" -maxdepth 1 -name "*.framework" -print0)
fi

if [[ "$BINARIES_OK" -eq 1 ]]; then
    log_pass "All main, extension, and framework arm64 Mach-O binaries verified."
fi

# ------------------------------------------------------------------------------
# CHECK 10: Code Signatures (Frameworks -> PlugIns -> Host App)
# ------------------------------------------------------------------------------
echo "--- [Check 10/12] Code Signature Integrity ---"
SIGN_OK=1
if [[ -d "${APP_BUNDLE}/Frameworks" ]]; then
    while IFS= read -r -d '' fw; do
        FW_NAME=$(basename "$fw")
        if ! codesign --verify --strict "$fw" >/dev/null 2>&1; then
            log_fail "Embedded framework '${FW_NAME}' has invalid or missing code signature."
            SIGN_OK=0
        fi
    done < <(find "${APP_BUNDLE}/Frameworks" -maxdepth 1 -name "*.framework" -print0)
fi

for appex in "${APPEX_LIST[@]}"; do
    APPEX_NAME=$(basename "$appex")
    if [[ ! -f "${appex}/_CodeSignature/CodeResources" ]]; then
        log_fail "${APPEX_NAME} is missing _CodeSignature/CodeResources."
        SIGN_OK=0
    elif ! codesign --verify --strict "$appex" >/dev/null 2>&1; then
        log_fail "${APPEX_NAME} failed codesign --verify --strict."
        SIGN_OK=0
    fi
done

if ! codesign --verify --deep --strict "$APP_BUNDLE" >/dev/null 2>&1; then
    log_fail "Payload/NovaSeek.app failed codesign --verify --deep --strict."
    SIGN_OK=0
fi

if [[ "$SIGN_OK" -eq 1 ]]; then
    log_pass "Host app, all App Extensions, and embedded Frameworks have valid strict code signatures."
fi

# ------------------------------------------------------------------------------
# CHECK 11: Provisioning Profiles & Entitlements Compatibility
# ------------------------------------------------------------------------------
echo "--- [Check 11/12] Entitlements & Sideloadly Provisioning Compatibility ---"
ENT_XML=$(codesign -d --entitlements :- "$APP_BUNDLE" 2>/dev/null || true)
if [[ -n "$ENT_XML" ]]; then
    ENT_FILE="${WORK_DIR}/extracted_entitlements.plist"
    printf "%s" "$ENT_XML" > "$ENT_FILE"
    if ! plutil -lint "$ENT_FILE" >/dev/null 2>&1; then
        log_fail "Embedded entitlements on NovaSeek.app are malformed XML."
    elif grep -q "extended-virtual-addressing" "$ENT_FILE"; then
        log_fail "Forbidden restricted entitlement 'extended-virtual-addressing' present (breaks Sideloadly Free Apple IDs)."
    else
        log_pass "Embedded entitlements XML is valid and free of Sideloadly-breaking restricted keys."
    fi
else
    log_pass "Clean ad-hoc signature without restricted entitlements (ready for Sideloadly Apple ID signing)."
fi

if [[ ! -f "${APP_BUNDLE}/embedded.mobileprovision" ]]; then
    log_warn "No embedded.mobileprovision bundled (expected for Sideloadly distribution: Sideloadly injects your Apple ID profile during install)."
else
    log_pass "embedded.mobileprovision present."
fi

# ------------------------------------------------------------------------------
# CHECK 12: Clean IPA Directory Structure
# ------------------------------------------------------------------------------
echo "--- [Check 12/12] IPA Archive Cleanliness ---"
STRUCT_OK=1
TOP_ENTRIES=$(find "$WORK_DIR" -mindepth 1 -maxdepth 1 -not -name "extracted_entitlements.plist")
for entry in $TOP_ENTRIES; do
    base_entry=$(basename "$entry")
    if [[ "$base_entry" != "Payload" ]]; then
        log_fail "Unexpected root entry '${base_entry}' in IPA (only 'Payload/' allowed)."
        STRUCT_OK=0
    fi
done

if unzip -l "$IPA_PATH" | grep -E "(__MACOSX|\.DS_Store)" >/dev/null 2>&1; then
    log_fail "IPA contains macOS metadata junk (__MACOSX or .DS_Store)."
    STRUCT_OK=0
fi

if grep -rn '\$(' "${APP_BUNDLE}/Info.plist" "${APP_BUNDLE}/PlugIns" >/dev/null 2>&1; then
    log_fail "Found unexpanded Xcode build variable '\$(...)' inside compiled Info.plist."
    STRUCT_OK=0
fi

if [[ "$STRUCT_OK" -eq 1 ]]; then
    log_pass "IPA root layout is clean (Payload/NovaSeek.app only, zero __MACOSX/.DS_Store/unexpanded vars)."
fi

echo "=================================================================="
echo "SUMMARY: PASS=${PASS_COUNT} | WARNING=${WARN_COUNT} | FAIL=${FAIL_COUNT}"
if [[ "$FAIL_COUNT" -gt 0 ]]; then
    echo "FINAL VERDICT: FAIL"
    exit 1
elif [[ "$WARN_COUNT" -gt 0 ]]; then
    echo "FINAL VERDICT: WARNING (All mandatory Sideloadly & App Extension checks PASSED)"
    exit 0
else
    echo "FINAL VERDICT: PASS"
    exit 0
fi
