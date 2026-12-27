#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
OBJ_DIR="${BUILD_DIR}/obj"
rm -rf "${BUILD_DIR}"
mkdir -p "${OBJ_DIR}"

echo "=== [1/4] Building and running native Darwin Mach VM unit tests (macOS) ==="
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun --sdk macosx clang++ -std=c++17 -O2 -Wall -Wextra -Werror \
    -isysroot "${MACOS_SDK}" \
    "${ROOT_DIR}/src/core/ime_mach_backend.cpp" \
    "${ROOT_DIR}/src/core/ime_engine.cpp" \
    "${ROOT_DIR}/tests/test_engine.cpp" \
    -o "${BUILD_DIR}/test_engine"

"${BUILD_DIR}/test_engine"

echo "=== [2/4] Building iMemEditor.dylib for iOS arm64 (iPhone 16 Pro / iOS 15–27+) ==="
IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_TARGET="arm64-apple-ios15.0"

IOS_CXX=(xcrun --sdk iphoneos clang++ -target "${IOS_TARGET}" -isysroot "${IOS_SDK}" -std=c++17 -O2 -Wall -Wextra -Werror -fvisibility=hidden)

"${IOS_CXX[@]}" -c "${ROOT_DIR}/src/core/ime_mach_backend.cpp" -o "${OBJ_DIR}/ime_mach_backend.o"
"${IOS_CXX[@]}" -c "${ROOT_DIR}/src/core/ime_engine.cpp"       -o "${OBJ_DIR}/ime_engine.o"
"${IOS_CXX[@]}" -fobjc-arc -c "${ROOT_DIR}/src/ui/IMEPassthroughWindow.mm" -o "${OBJ_DIR}/IMEPassthroughWindow.o"
"${IOS_CXX[@]}" -fobjc-arc -c "${ROOT_DIR}/src/ui/IMEOverlayManager.mm"    -o "${OBJ_DIR}/IMEOverlayManager.o"
"${IOS_CXX[@]}" -fobjc-arc -c "${ROOT_DIR}/src/entry/IMEEntry.mm"          -o "${OBJ_DIR}/IMEEntry.o"

xcrun --sdk iphoneos clang++ -target "${IOS_TARGET}" -isysroot "${IOS_SDK}" \
    -dynamiclib \
    -install_name "@rpath/iMemEditor.dylib" \
    "${OBJ_DIR}/ime_mach_backend.o" \
    "${OBJ_DIR}/ime_engine.o" \
    "${OBJ_DIR}/IMEPassthroughWindow.o" \
    "${OBJ_DIR}/IMEOverlayManager.o" \
    "${OBJ_DIR}/IMEEntry.o" \
    -framework Foundation \
    -framework UIKit \
    -framework QuartzCore \
    -framework CoreGraphics \
    -o "${BUILD_DIR}/iMemEditor.dylib"

codesign --force --sign - "${BUILD_DIR}/iMemEditor.dylib"

echo "=== [3/4] Building iMemEditorDemo.ipa (pre-linked with iMemEditor.dylib) ==="
APP_DIR="${BUILD_DIR}/Payload/iMemEditorDemo.app"
mkdir -p "${APP_DIR}/Frameworks"
cp "${BUILD_DIR}/iMemEditor.dylib" "${APP_DIR}/Frameworks/iMemEditor.dylib"
cp "${ROOT_DIR}/demo/Info.plist" "${APP_DIR}/Info.plist"

"${IOS_CXX[@]}" -fobjc-arc -c "${ROOT_DIR}/demo/main.mm" -o "${OBJ_DIR}/demo_main.o"

xcrun --sdk iphoneos clang++ -target "${IOS_TARGET}" -isysroot "${IOS_SDK}" \
    -Wl,-rpath,@executable_path/Frameworks \
    -Wl,-needed_library,"${BUILD_DIR}/iMemEditor.dylib" \
    "${OBJ_DIR}/demo_main.o" \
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
