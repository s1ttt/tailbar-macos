#!/bin/bash
# Fetch and verify the pinned Xray-core binary for Tailbar.
#
# Downloads the official Xray-core macOS arm64 release archive from GitHub,
# verifies the pinned SHA-256 of the archive and every extracted file, and
# extracts `xray`, `geoip.dat` and `geosite.dat` into .build/xray (untracked).
# Xray looks for geoip.dat/geosite.dat next to its own executable, so build.sh
# and the installers place all three files together.
#
# Usage: scripts/fetch-xray.sh
# Prints the absolute path of the verified cached binary on stdout.

set -euo pipefail

XRAY_VERSION="26.11.9"
XRAY_TAG="v${XRAY_VERSION}"
XRAY_ASSET="Xray-macos-arm64-v8a.zip"
XRAY_URL="https://github.com/XTLS/Xray-core/releases/download/${XRAY_TAG}/${XRAY_ASSET}"
# SHA-256 values from the official Xray-core v26.11.9 release .dgst file and
# the extracted arm64 binary. Update all three together with the version.
XRAY_ZIP_SHA256="233f0c66681cd0726f81a6b2b6ed6a5710869e312047b522e46ed53035bebd26"
XRAY_BIN_SHA256="1b2d5ebe3a4c332203db24b81a052c6d6688a7f80705090f031b7416013ee1b2"
XRAY_GEOIP_SHA256="283119b5c7679d3cc9a750e1b6da693ecfd42e5d5036b57f0c2d0505f76e36f4"
XRAY_GEOSITE_SHA256="daaae9760ab5e687845817967257a6e9883d42ac9c09f4b774a32bd5cb39b4d7"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CACHE_DIR="${TAILBAR_XRAY_CACHE_DIR:-${ROOT_DIR}/.build/xray}"
CACHED_BIN="${CACHE_DIR}/xray"
CACHED_GEOIP="${CACHE_DIR}/geoip.dat"
CACHED_GEOSITE="${CACHE_DIR}/geosite.dat"

log() {
  echo "fetch-xray: $*" >&2
}

sha256_file() {
  shasum -a 256 "$1" | awk '{print $1}'
}

cached_binary_is_valid() {
  [ -f "$CACHED_BIN" ] && [ -x "$CACHED_BIN" ] || return 1
  [ "$(sha256_file "$CACHED_BIN")" = "$XRAY_BIN_SHA256" ] || return 1
  [ -f "$CACHED_GEOIP" ] && [ "$(sha256_file "$CACHED_GEOIP")" = "$XRAY_GEOIP_SHA256" ] || return 1
  [ -f "$CACHED_GEOSITE" ] && [ "$(sha256_file "$CACHED_GEOSITE")" = "$XRAY_GEOSITE_SHA256" ] || return 1
  "$CACHED_BIN" version 2>/dev/null | grep -q "Xray ${XRAY_VERSION} " || return 1
}

if cached_binary_is_valid; then
  echo "$CACHED_BIN"
  exit 0
fi

mkdir -p "$CACHE_DIR"
TMP_DIR="$(mktemp -d "${CACHE_DIR}/tmp.XXXXXX")"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

log "downloading Xray-core ${XRAY_TAG} (${XRAY_ASSET})..."
curl -fsSL --retry 3 --connect-timeout 20 -o "${TMP_DIR}/${XRAY_ASSET}" "$XRAY_URL"

ACTUAL_ZIP_SHA256="$(sha256_file "${TMP_DIR}/${XRAY_ASSET}")"
if [ "$ACTUAL_ZIP_SHA256" != "$XRAY_ZIP_SHA256" ]; then
  log "ERROR: archive SHA-256 mismatch for ${XRAY_ASSET}"
  log "expected: ${XRAY_ZIP_SHA256}"
  log "actual:   ${ACTUAL_ZIP_SHA256}"
  exit 1
fi

# Extract the executable and the pinned geodata files; never README.
unzip -p "${TMP_DIR}/${XRAY_ASSET}" xray > "${TMP_DIR}/xray"
unzip -p "${TMP_DIR}/${XRAY_ASSET}" geoip.dat > "${TMP_DIR}/geoip.dat"
unzip -p "${TMP_DIR}/${XRAY_ASSET}" geosite.dat > "${TMP_DIR}/geosite.dat"
chmod 755 "${TMP_DIR}/xray"

verify_sha256() {
  local path="$1" expected="$2" label="$3" actual
  actual="$(sha256_file "$path")"
  if [ "$actual" != "$expected" ]; then
    log "ERROR: extracted ${label} SHA-256 mismatch"
    log "expected: ${expected}"
    log "actual:   ${actual}"
    exit 1
  fi
}

verify_sha256 "${TMP_DIR}/xray" "$XRAY_BIN_SHA256" "xray"
verify_sha256 "${TMP_DIR}/geoip.dat" "$XRAY_GEOIP_SHA256" "geoip.dat"
verify_sha256 "${TMP_DIR}/geosite.dat" "$XRAY_GEOSITE_SHA256" "geosite.dat"

if ! "${TMP_DIR}/xray" version >/dev/null 2>&1; then
  log "ERROR: downloaded xray binary does not run on this host"
  exit 1
fi

mv -f "${TMP_DIR}/xray" "$CACHED_BIN"
mv -f "${TMP_DIR}/geoip.dat" "$CACHED_GEOIP"
mv -f "${TMP_DIR}/geosite.dat" "$CACHED_GEOSITE"
chmod 755 "$CACHED_BIN"
log "cached verified Xray ${XRAY_VERSION} and geodata at ${CACHED_BIN}"
echo "$CACHED_BIN"
