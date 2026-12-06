#!/bin/bash
set -euo pipefail

# Reproducible local verification for HGD Link.
# Usage:
#   ./scripts/verify.sh             # tests, release build, artifact/docs consistency
#   ./scripts/verify.sh --ci        # same, no TCC-dependent checks
#   ./scripts/verify.sh --self-test # also build the .app and run the headless E2E test
#   ./scripts/verify.sh --encoder-bench
#
# TCC (Screen Recording/Accessibility), a second Mac, Windows, 4K and
# notarization are NOT verified by this script; see docs/VERIFICATION.md.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PASS=0
FAIL=0
SKIP=0

ok()   { PASS=$((PASS + 1)); printf '  ✅ %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  ❌ %s\n' "$1"; }
skip() { SKIP=$((SKIP + 1)); printf '  ⏭️  %s\n' "$1"; }

check() {
    local name="$1"; shift
    if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi
}

check_not() {
    local name="$1"; shift
    if "$@" >/dev/null 2>&1; then bad "$name"; else ok "$name"; fi
}

RUN_SELF_TEST=0
RUN_BENCH=0
CI=0
for arg in "$@"; do
    case "$arg" in
        --ci) CI=1 ;;
        --self-test) RUN_SELF_TEST=1 ;;
        --encoder-bench) RUN_BENCH=1 ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) echo "unknown argument: $arg" >&2; exit 2 ;;
    esac
done

echo "== HGD Link verification =="
echo "root: $ROOT"
echo

echo "[1/6] Unit tests"
(cd app && swift test 2>&1 | tail -3) || bad "swift test"
if (cd app && swift test >/dev/null 2>&1); then ok "22 protocol/file/clipboard tests"; else bad "swift test"; fi

echo "[2/6] Release build"
if (cd app && swift build -c release >/dev/null 2>&1); then ok "release build"; else bad "release build"; fi

echo "[3/6] Version/docs/site consistency"
APP_VERSION=$(sed -n 's/.*CFBundleShortVersionString<\/key><string>\(.*\)<\/string>.*/\1/p' app/build.sh | head -1)
SITE_VERSION=$(sed -n 's/.*"softwareVersion": "\(.*\)".*/\1/p' index.html | head -1)
README_ZIP=$(grep -o 'HGD-Link-macOS-[0-9.]*\.zip' README.md | head -1)
README_VERSION=${README_ZIP#HGD-Link-macOS-}; README_VERSION=${README_VERSION%.zip}
ZIP=$(ls downloads/HGD-Link-macOS-*.zip 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$ZIP" ]; then
    ZIP_VERSION=$(basename "$ZIP" .zip); ZIP_VERSION=${ZIP_VERSION#HGD-Link-macOS-}
else
    ZIP_VERSION="none"
fi

[ -n "$APP_VERSION" ] && ok "app version: $APP_VERSION" || bad "app version missing"
check "site version matches app ($SITE_VERSION)" test "$SITE_VERSION" = "$APP_VERSION"
check "README download matches app ($README_VERSION)" test "$README_VERSION" = "$APP_VERSION"
check "latest zip matches app ($ZIP_VERSION)" test "$ZIP_VERSION" = "$APP_VERSION"
check "README links latest zip" grep -q "HGD-Link-macOS-$APP_VERSION.zip" README.md
check "site links latest zip" grep -q "HGD-Link-macOS-$APP_VERSION.zip" index.html
check "acceptance header has version" grep -q "v$APP_VERSION" docs/ACCEPTANCE.md
check "changelog has version" grep -q "## v$APP_VERSION" CHANGELOG.md

echo "[4/6] Release artifact"
if [ -n "$ZIP" ]; then
    check "zip has LICENSE" sh -c "unzip -l '$ZIP' | LC_ALL=C grep -a -q 'Contents/Resources/LICENSE'"
    check "zip has THIRD_PARTY_NOTICES" sh -c "unzip -l '$ZIP' | LC_ALL=C grep -a -q 'Contents/Resources/THIRD_PARTY_NOTICES.txt'"
    check_not "zip has no __MACOSX" sh -c "unzip -l '$ZIP' | LC_ALL=C grep -a -q '__MACOSX'"
    check "SHA256SUMS exists" test -f downloads/SHA256SUMS
    if [ -f downloads/SHA256SUMS ]; then
        check "SHA256SUMS matches zip" sh -c "cd downloads && shasum -a 256 -c SHA256SUMS >/dev/null"
    fi
else
    bad "no macOS zip in downloads/"
fi
check_not "no Windows binary download link" grep -Eq 'href="[^"]*\.(exe|msi|msix)"' index.html

echo "[5/6] Repository hygiene"
check_not "no tracked .build/build artifacts" sh -c "git ls-files | grep -Eq '(^|/)(\.build|build)/'"
check_not "no obvious private keys/tokens" sh -c "grep -RInE --exclude-dir=.git --exclude-dir=.build --exclude-dir=downloads '(ghp_[A-Za-z0-9]{20,}|-----BEGIN (RSA|OPENSSH|EC) PRIVATE KEY-----|sk-[A-Za-z0-9]{20,})' ."
if [ -f scripts/check_site_links.py ]; then
    check "site local links" python3 -I scripts/check_site_links.py
fi

echo "[6/6] Optional hardware/TCC checks"
if [ "$RUN_BENCH" = "1" ]; then
    if [ -x "app/build/HGD远程.app/Contents/MacOS/HGDRemote" ]; then
        ok "encoder benchmark started (see output)"
        (cd app && "./build/HGD远程.app/Contents/MacOS/HGDRemote" --encoder-bench) || bad "encoder benchmark"
    else
        skip "encoder benchmark: build the app first"
    fi
else
    skip "encoder benchmark (use --encoder-bench)"
fi

if [ "$RUN_SELF_TEST" = "1" ]; then
    if [ "$CI" = "1" ]; then
        skip "self-test disabled in CI (TCC unavailable)"
    else
        echo "  building app for self-test..."
        if (cd app && ./build.sh >/dev/null 2>&1); then
            if (cd app && HGD_PASSWORD=123456 "./build/HGD远程.app/Contents/MacOS/HGDRemote" --self-test 2>&1 | tail -2); then
                ok "headless self-test"
            else
                bad "headless self-test (TCC or second-Mac limitation?)"
            fi
        else
            bad "app build for self-test"
        fi
    fi
else
    skip "headless self-test (use --self-test; needs TCC)"
fi

echo
echo "== Result: $PASS passed, $FAIL failed, $SKIP skipped =="
if [ "$FAIL" -ne 0 ]; then
    echo "BLOCKED/FAILED items must be fixed or explicitly documented in docs/VERIFICATION.md."
    exit 1
fi
echo "All automated checks passed. Manual/blocked items: docs/VERIFICATION.md."
