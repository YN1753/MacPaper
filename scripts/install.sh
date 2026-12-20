#!/usr/bin/env bash
set -euo pipefail

REPO="YN1753/MacPage"
APP_NAME="MacPaper"
INSTALL_DIR="/Applications"
DEST_APP="${INSTALL_DIR}/${APP_NAME}.app"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: MacPaper only supports macOS." >&2
    exit 1
fi

ARCH="$(uname -m)"
if [[ "${ARCH}" != "arm64" ]]; then
    echo "Error: MacPaper requires an Apple Silicon (arm64) Mac (detected: ${ARCH})." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/macpaper-install.XXXXXX")"
cleanup() {
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

RELEASE_JSON="${TMP_DIR}/release.json"
echo "[1/5] Fetching latest release metadata from ${REPO}..."
curl -fsSL \
    -H "Accept: application/vnd.github+json" \
    -H "User-Agent: MacPaper-Installer/1.0" \
    "${API_URL}" \
    -o "${RELEASE_JSON}"

ASSET_INFO="$(/usr/bin/python3 - "${RELEASE_JSON}" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    data = json.load(f)

tag = str(data.get("tag_name") or "")
assets = data.get("assets") or []

zip_candidates = [a for a in assets if str(a.get("name", "")).lower().endswith(".zip")]
if not zip_candidates:
    sys.stderr.write("Error: no .zip asset found in the latest release.\n")
    sys.exit(1)

arm64_zips = [a for a in zip_candidates if "arm64" in str(a.get("name", "")).lower()]
zip_asset = arm64_zips[0] if arm64_zips else zip_candidates[0]
zip_name = str(zip_asset.get("name") or "")
zip_url = str(zip_asset.get("browser_download_url") or "")

sha_url = ""
for a in assets:
    name = str(a.get("name", ""))
    if name == f"{zip_name}.sha256":
        sha_url = str(a.get("browser_download_url") or "")
        break
if not sha_url:
    for a in assets:
        if str(a.get("name", "")).lower().endswith(".sha256"):
            sha_url = str(a.get("browser_download_url") or "")
            break

digest = str(zip_asset.get("digest") or "")
if digest.startswith("sha256:"):
    digest = digest[len("sha256:"):]

for field in (tag, zip_name, zip_url, sha_url, digest):
    print(field)
PY
)"

TAG_NAME="$(printf '%s\n' "${ASSET_INFO}" | sed -n '1p')"
ZIP_NAME="$(printf '%s\n' "${ASSET_INFO}" | sed -n '2p')"
ZIP_URL="$(printf '%s\n' "${ASSET_INFO}" | sed -n '3p')"
SHA_URL="$(printf '%s\n' "${ASSET_INFO}" | sed -n '4p')"
ASSET_DIGEST="$(printf '%s\n' "${ASSET_INFO}" | sed -n '5p')"

if [[ -z "${ZIP_NAME}" || -z "${ZIP_URL}" ]]; then
    echo "Error: failed to parse release archive URL." >&2
    exit 1
fi

ZIP_PATH="${TMP_DIR}/${ZIP_NAME}"
echo "[2/5] Downloading ${ZIP_NAME} (${TAG_NAME})..."
curl -fsSL -L "${ZIP_URL}" -o "${ZIP_PATH}"

echo "[3/5] Verifying SHA-256 checksum..."
ACTUAL_SHA="$(shasum -a 256 "${ZIP_PATH}" | awk '{print tolower($1)}')"
EXPECTED_SHA=""

if [[ -n "${ASSET_DIGEST}" ]]; then
    EXPECTED_SHA="$(printf '%s' "${ASSET_DIGEST}" | tr '[:upper:]' '[:lower:]')"
elif [[ -n "${SHA_URL}" ]]; then
    SHA_PATH="${TMP_DIR}/${ZIP_NAME}.sha256"
    curl -fsSL -L "${SHA_URL}" -o "${SHA_PATH}"
    EXPECTED_SHA="$(awk -v target="${ZIP_NAME}" '
        NF >= 2 {
            name = $2
            sub(/^\*/, "", name)
            if (name == target) { print tolower($1); found=1; exit }
        }
        END {
            if (!found) exit 1
        }
    ' "${SHA_PATH}" 2>/dev/null || awk 'NF >= 1 { print tolower($1); exit }' "${SHA_PATH}")"
fi

if [[ -n "${EXPECTED_SHA}" ]]; then
    if [[ "${ACTUAL_SHA}" != "${EXPECTED_SHA}" ]]; then
        echo "Error: SHA-256 mismatch!" >&2
        echo "  Expected: ${EXPECTED_SHA}" >&2
        echo "  Actual:   ${ACTUAL_SHA}" >&2
        exit 1
    fi
    echo "SHA-256 OK: ${ACTUAL_SHA}"
else
    echo "Warning: release does not provide a SHA-256 checksum; skipping hash verification." >&2
fi

echo "[4/5] Extracting and verifying bundle..."
EXTRACT_DIR="${TMP_DIR}/extract"
mkdir -p "${EXTRACT_DIR}"
ditto -xk "${ZIP_PATH}" "${EXTRACT_DIR}"

STAGED_APP="$(find "${EXTRACT_DIR}" -maxdepth 2 -type d -name "*.app" | head -n 1 || true)"
if [[ -z "${STAGED_APP}" || ! -d "${STAGED_APP}" ]]; then
    echo "Error: no .app bundle found inside ${ZIP_NAME}." >&2
    exit 1
fi

xattr -dr com.apple.quarantine "${STAGED_APP}" 2>/dev/null || true
codesign --verify --deep --strict "${STAGED_APP}"

echo "[5/5] Installing to ${DEST_APP}..."
if [[ ! -w "${INSTALL_DIR}" ]]; then
    echo "Error: ${INSTALL_DIR} is not writable. Please run with appropriate permissions." >&2
    exit 1
fi

# Close any running instance cleanly before swapping.
pkill -x "MacPaperApp" 2>/dev/null || true
sleep 0.5

BACKUP_APP="${TMP_DIR}/${APP_NAME}.backup.app"
if [[ -d "${DEST_APP}" ]]; then
    mv "${DEST_APP}" "${BACKUP_APP}"
fi

if mv "${STAGED_APP}" "${DEST_APP}"; then
    xattr -dr com.apple.quarantine "${DEST_APP}" 2>/dev/null || true
    rm -rf "${BACKUP_APP}" 2>/dev/null || true
else
    if [[ -d "${BACKUP_APP}" ]]; then
        mv "${BACKUP_APP}" "${DEST_APP}"
    fi
    echo "Error: failed to install ${DEST_APP}; previous version restored." >&2
    exit 1
fi

echo "Installed ${APP_NAME} ${TAG_NAME} to ${DEST_APP}"
open "${DEST_APP}"
