#!/usr/bin/env bash
set -euo pipefail

BUILD_DIR="${1:?Usage: verify_artifacts.sh <build_dir>}"
DYLIB="${BUILD_DIR}/iMemEditor.dylib"
DEMO_BIN="${BUILD_DIR}/Payload/iMemEditorDemo.app/iMemEditorDemo"
IPA="${BUILD_DIR}/iMemEditorDemo.ipa"

echo "--- Verifying ${DYLIB} ---"
test -f "${DYLIB}"
FILE_OUT="$(file "${DYLIB}")"
echo "${FILE_OUT}"
echo "${FILE_OUT}" | grep -q "Mach-O 64-bit dynamically linked shared library arm64"

INSTALL_NAME="$(otool -D "${DYLIB}" | tail -n +2 | tr -d '[:space:]')"
echo "Install name: ${INSTALL_NAME}"
test "${INSTALL_NAME}" = "@rpath/iMemEditor.dylib"

echo "Linked libraries:"
OTOOL_L="$(otool -L "${DYLIB}" | tail -n +2)"
echo "${OTOOL_L}"
# Ensure no accidental host macOS / homebrew library dependencies leaked in.
if echo "${OTOOL_L}" | grep -E "(^|[[:space:]])(/opt/homebrew/|/usr/local/|/Library/)" >/dev/null; then
    echo "ERROR: Unexpected non-system dependency found in iMemEditor.dylib!"
    exit 1
fi

echo "Exported symbols:"
NM_OUT="$(nm -gU "${DYLIB}")"
echo "${NM_OUT}"
echo "${NM_OUT}" | grep -q "_iMemEditorShowOverlay"

echo "Checking Mach-O initializer (__mod_init_func / __init_offsets):"
otool -l "${DYLIB}" | grep -E "sectname (__mod_init_func|__init_offsets)"

echo "--- Verifying ${DEMO_BIN} ---"
test -f "${DEMO_BIN}"
file "${DEMO_BIN}" | grep -q "Mach-O 64-bit executable arm64"
otool -L "${DEMO_BIN}"
otool -L "${DEMO_BIN}" | grep -q "@rpath/iMemEditor.dylib"

echo "--- Verifying ${IPA} ---"
test -f "${IPA}"
unzip -l "${IPA}"
unzip -l "${IPA}" | grep -q "Payload/iMemEditorDemo.app/Frameworks/iMemEditor.dylib"
unzip -l "${IPA}" | grep -q "Payload/iMemEditorDemo.app/iMemEditorDemo"

echo "ALL HARD-GATE ARTIFACT CHECKS PASSED."
