#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="MacPaper"
EXECUTABLE_NAME="MacPaperApp"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

MAKE_ZIP=false
for arg in "$@"; do
    case "${arg}" in
        --zip)
            MAKE_ZIP=true
            ;;
        -h|--help)
            echo "Usage: $(basename "$0") [--zip]"
            echo "Environment variables:"
            echo "  APP_VERSION       Override version (default: VERSION file or 1.0.0)"
            echo "  APP_BUILD_NUMBER  Override build number (default: git rev-list --count HEAD or 1)"
            echo "  SIGN_IDENTITY     Codesign identity (default: '-' ad-hoc; adds --options runtime when set)"
            exit 0
            ;;
        *)
            echo "Error: unknown argument '${arg}'" >&2
            echo "Usage: $(basename "$0") [--zip]" >&2
            exit 1
            ;;
    esac
done

if [[ -z "${APP_VERSION:-}" ]]; then
    if [[ -f "${ROOT_DIR}/VERSION" ]]; then
        APP_VERSION="$(tr -d '[:space:]' < "${ROOT_DIR}/VERSION")"
    fi
fi
APP_VERSION="${APP_VERSION:-1.0.0}"
APP_VERSION="${APP_VERSION#v}"
APP_VERSION="${APP_VERSION#V}"

if [[ -z "${APP_BUILD_NUMBER:-}" ]]; then
    if command -v git >/dev/null 2>&1 && git -C "${ROOT_DIR}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        APP_BUILD_NUMBER="$(git -C "${ROOT_DIR}" rev-list --count HEAD 2>/dev/null || echo "1")"
    else
        APP_BUILD_NUMBER="1"
    fi
fi
APP_BUILD_NUMBER="${APP_BUILD_NUMBER:-1}"

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SIGN_ARGS=(--force --sign "${SIGN_IDENTITY}")
if [[ "${SIGN_IDENTITY}" != "-" ]]; then
    SIGN_ARGS+=(--options runtime)
fi

TOTAL_STEPS=6
if [[ "${MAKE_ZIP}" == "true" ]]; then
    TOTAL_STEPS=7
fi

echo "Bundling ${APP_NAME} v${APP_VERSION} (build ${APP_BUILD_NUMBER}, sign: ${SIGN_IDENTITY})..."

echo "[1/${TOTAL_STEPS}] Building ${EXECUTABLE_NAME} (release, arm64)..."
cd "${ROOT_DIR}"
swift build -c release --arch arm64

if [[ -f "${ROOT_DIR}/.build/arm64-apple-macosx/release/${EXECUTABLE_NAME}" ]]; then
    BIN_PATH="${ROOT_DIR}/.build/arm64-apple-macosx/release/${EXECUTABLE_NAME}"
elif [[ -f "${ROOT_DIR}/.build/release/${EXECUTABLE_NAME}" ]]; then
    BIN_PATH="${ROOT_DIR}/.build/release/${EXECUTABLE_NAME}"
else
    echo "Error: built binary ${EXECUTABLE_NAME} not found under .build/" >&2
    exit 1
fi

echo "[2/${TOTAL_STEPS}] Assembling app bundle structure..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${FRAMEWORKS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/${EXECUTABLE_NAME}"
chmod +x "${MACOS_DIR}/${EXECUTABLE_NAME}"

echo "[3/${TOTAL_STEPS}] Bundling optional libzstd.1.dylib for Steam CDN VZstd..."
ZSTD_SRC=""
if [[ -f "/opt/homebrew/lib/libzstd.1.dylib" ]]; then
    ZSTD_SRC="/opt/homebrew/lib/libzstd.1.dylib"
elif [[ -f "/usr/local/lib/libzstd.1.dylib" ]]; then
    ZSTD_SRC="/usr/local/lib/libzstd.1.dylib"
fi

if [[ -n "${ZSTD_SRC}" ]]; then
    cp -L "${ZSTD_SRC}" "${FRAMEWORKS_DIR}/libzstd.1.dylib"
    chmod 644 "${FRAMEWORKS_DIR}/libzstd.1.dylib"
    codesign "${SIGN_ARGS[@]}" "${FRAMEWORKS_DIR}/libzstd.1.dylib"
    echo "Bundled & signed: ${FRAMEWORKS_DIR}/libzstd.1.dylib (from ${ZSTD_SRC})"
else
    echo "Warning: libzstd.1.dylib not found; VZstd chunks will require system libzstd at runtime." >&2
fi

echo "[4/${TOTAL_STEPS}] Writing Info.plist..."
cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>MacPaper</string>
    <key>CFBundleExecutable</key>
    <string>MacPaperApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.macpaper.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MacPaper</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <false/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "[5/${TOTAL_STEPS}] Generating AppIcon.icns..."
swift "${SCRIPT_DIR}/generate_icon.swift" "${RESOURCES_DIR}/AppIcon.icns"

echo "[6/${TOTAL_STEPS}] Signing ${APP_BUNDLE}..."
BUNDLE_SIGN_ARGS=(--force --deep --sign "${SIGN_IDENTITY}")
if [[ "${SIGN_IDENTITY}" != "-" ]]; then
    BUNDLE_SIGN_ARGS+=(--options runtime)
fi
codesign "${BUNDLE_SIGN_ARGS[@]}" "${APP_BUNDLE}"

if [[ "${MAKE_ZIP}" == "true" ]]; then
    ZIP_NAME="${APP_NAME}-${APP_VERSION}-arm64.zip"
    ZIP_PATH="${DIST_DIR}/${ZIP_NAME}"
    SHA_PATH="${ZIP_PATH}.sha256"

    echo "[7/${TOTAL_STEPS}] Creating release archive ${ZIP_NAME} and SHA-256..."
    rm -f "${ZIP_PATH}" "${SHA_PATH}"
    ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"
    (
        cd "${DIST_DIR}"
        shasum -a 256 "${ZIP_NAME}" > "${ZIP_NAME}.sha256"
    )
    echo "Archive:  ${ZIP_PATH}"
    echo "Checksum: ${SHA_PATH} ($(cat "${SHA_PATH}"))"
fi

echo "Done: ${APP_BUNDLE}"
