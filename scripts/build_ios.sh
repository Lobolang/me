#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

echo "=== [1/4] Building and running native Darwin Mach VM unit tests (macOS) ==="
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
clang++ -std=c++17 -O2 -Wall -Wextra -Werror \
    -isysroot "${MACOS_SDK}" \
    "${ROOT_DIR}/src/core/ime_mach_backend.cpp" \
    "${ROOT_DIR}/src/core/ime_engine.cpp" \
    "${ROOT_DIR}/tests/test_engine.cpp" \
    -o "${BUILD_DIR}/test_engine"

"${BUILD_DIR}/test_engine"

echo "=== [2/4] Building iMemEditor.dylib for iOS arm64 (iPhone 16 Pro / iOS 15–27+) ==="
IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
MIN_IOS="15.0"

clang++ -std=c++17 -O2 -Wall -Wextra -Werror \
    -arch arm64 \
    -isysroot "${IOS_SDK}" \
    -miphoneos-version-min="${MIN_IOS}" \
    -fobjc-arc \
    -dynamiclib \
    -install_name "@rpath/iMemEditor.dylib" \
    -fvisibility=hidden \
    "${ROOT_DIR}/src/core/ime_mach_backend.cpp" \
    "${ROOT_DIR}/src/core/ime_engine.cpp" \
    "${ROOT_DIR}/src/ui/IMEPassthroughWindow.mm" \
    "${ROOT_DIR}/src/ui/IMEOverlayManager.mm" \
    "${ROOT_DIR}/src/entry/IMEEntry.mm" \
    -framework Foundation \
    -framework UIKit \
    -framework QuartzCore \
    -framework CoreGraphics \
    -o "${BUILD_DIR}/iMemEditor.dylib"

# Ad-hoc sign dylib (Sideloadly / ESign / Xcode will re-sign with user's certificate on install)
codesign --force --sign - "${BUILD_DIR}/iMemEditor.dylib"

echo "=== [3/4] Building iMemEditorDemo.ipa (pre-linked with iMemEditor.dylib) ==="
APP_DIR="${BUILD_DIR}/Payload/iMemEditorDemo.app"
mkdir -p "${APP_DIR}/Frameworks"
cp "${BUILD_DIR}/iMemEditor.dylib" "${APP_DIR}/Frameworks/iMemEditor.dylib"
cp "${ROOT_DIR}/demo/Info.plist" "${APP_DIR}/Info.plist"

clang++ -std=c++17 -O2 -Wall -Wextra -Werror \
    -arch arm64 \
    -isysroot "${IOS_SDK}" \
    -miphoneos-version-min="${MIN_IOS}" \
    -fobjc-arc \
    -Wl,-rpath,@executable_path/Frameworks \
    -Wl,-needed_library,"${BUILD_DIR}/iMemEditor.dylib" \
    "${ROOT_DIR}/demo/main.mm" \
    -framework Foundation \
    -framework UIKit \
    -framework QuartzCore \
    -framework CoreGraphics \
    -o "${APP_DIR}/iMemEditorDemo"

codesign --force --sign - "${APP_DIR}/Frameworks/iMemEditor.dylib"
codesign --force --sign - "${APP_DIR}"

(
    cd "${BUILD_DIR}"
    zip -qr "${BUILD_DIR}/iMemEditorDemo.ipa" Payload
)

echo "=== [4/4] Running artifact hard-gate verification ==="
bash "${ROOT_DIR}/scripts/verify_artifacts.sh" "${BUILD_DIR}"
