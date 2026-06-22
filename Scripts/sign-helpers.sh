#!/bin/bash
#
# sign-helpers.sh — Re-sign the embedded helpers (deno / ffmpeg / Python) with the entitlements they need.
#
# Run as a "Run Script" build phase placed AFTER the "Copy yt-dlp / ffmpeg / deno" Copy Files phase.
# Xcode's "Code Sign On Copy" signs binaries with the app identity but WITHOUT per-binary entitlements,
# so under Hardened Runtime they crash (deno: V8 CodeRange JIT; the embedded Python: library validation
# fails when loading its .so modules). This re-signs them correctly. yt-dlp is now a Python ZIPAPP (a
# script, not a Mach-O — ADR-0015), so it is NOT signed here; the embedded Python tree that RUNS it is.
# The app bundle's own (final) signature, applied by Xcode after build phases, then seals over these.
#
# For distribution use ./notarize.sh instead (it does the same signing + notarization + stapling).
set -euo pipefail

BIN_DIR="${CODESIGNING_FOLDER_PATH}/Contents/Resources/bin"
ENTITLEMENTS="${SRCROOT}/Scripts/helpers.entitlements"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"

if [ ! -d "$BIN_DIR" ]; then
  echo "warning: $BIN_DIR not found — add the 'Copy yt-dlp / ffmpeg / deno' Copy Files phase."
  exit 0
fi

# Secure timestamp only for Release (Debug skips it to keep local builds fast/offline).
TIMESTAMP="--timestamp=none"
[ "${CONFIGURATION:-Debug}" = "Release" ] && TIMESTAMP="--timestamp"

# deno is a JIT helper → gets the entitlements; ffmpeg (static, no JIT) just gets the hardened runtime.
[ -e "$BIN_DIR/deno" ] && codesign --force --options runtime $TIMESTAMP \
  --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$BIN_DIR/deno"
# ffmpeg + ffprobe (static, no JIT) just get the hardened runtime.
for ff in ffmpeg ffprobe; do
  [ -e "$BIN_DIR/$ff" ] && codesign --force --options runtime $TIMESTAMP --sign "$IDENTITY" "$BIN_DIR/$ff"
done

# Embedded Python (runs the yt-dlp zipapp — ADR-0015). The interpreter gets helpers.entitlements so
# disable-library-validation lets it load its .so modules under Hardened Runtime. The modules/dylibs
# themselves only need hardening for NOTARIZATION (Release): Debug relies on the interpreter's
# entitlement and skips per-module signing to keep local builds fast.
PY_DIR="$BIN_DIR/python"
if [ -d "$PY_DIR" ]; then
  if [ "${CONFIGURATION:-Debug}" = "Release" ]; then
    find "$PY_DIR" \( -name '*.so' -o -name '*.dylib' \) -type f -print0 \
      | xargs -0 codesign --force --options runtime $TIMESTAMP --sign "$IDENTITY"
  fi
  # The real interpreter Mach-O (e.g. python3.12), not the python3.12-config script.
  PY_BIN="$(ls "$PY_DIR"/bin/python3.[0-9]* 2>/dev/null | grep -E 'python3\.[0-9]+$' | head -1 || true)"
  [ -n "$PY_BIN" ] && codesign --force --options runtime $TIMESTAMP \
    --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$PY_BIN"
  echo "Re-signed embedded Python in $PY_DIR (modules signed: ${CONFIGURATION:-Debug} == Release)"
fi

echo "Re-signed embedded helpers in $BIN_DIR"
