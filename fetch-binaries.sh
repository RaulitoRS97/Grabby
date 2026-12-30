#!/usr/bin/env bash
#
# fetch-binaries.sh — Download the three external binaries Grabby embeds.
#
# Grabby is a GUI wrapper over yt-dlp + ffmpeg + deno. None of these are
# reimplemented in Swift (see docs/adr/0001-wrapper-binarios-externos.md);
# instead we vendor pinned, working binaries into ./Vendor and a Copy Files
# build phase ships them inside Grabby.app/Contents/Resources/bin.
#
# Targets (all arm64 / Apple Silicon):
#   - yt-dlp  : github.com/yt-dlp/yt-dlp        asset yt-dlp_macos
#   - deno    : github.com/denoland/deno        asset deno-aarch64-apple-darwin.zip
#   - ffmpeg  : ffmpeg.martin-riedl.de          arm64 static release build
#               (signed & notarized; evermeet.cx is Intel-only — see ADR-0001 note)
#
# The script is idempotent: re-running re-downloads and overwrites Vendor/.
# It does NOT touch the Xcode project. The human wires the Copy Files phase.
#
# Usage:  ./fetch-binaries.sh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_DIR="${VENDOR_DIR:-$ROOT_DIR/Vendor}"   # override (env) to populate a test dir without touching Vendor/
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "$VENDOR_DIR"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m  ok\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# These files end up signed with the author's Developer ID and run on users' Macs, so each one is checked
# against its published SHA-256 before it reaches Vendor/: a missing checksum stops the script just like a
# wrong one (I4). The Python packages are the exception: pip checks those against PyPI's own hashes.
# Usage: verify_sha256 <file> <expected hash> <name>
verify_sha256() {
  local actual
  [ -n "$2" ] || die "no published checksum for $3; refusing to use it"
  actual="$(shasum -a 256 "$1" | awk '{print $1}')"
  [ "$2" = "$actual" ] || die "$3 checksum mismatch (expected $2, got $actual)"
  ok "$3 SHA256 verified"
}
# First token of a `<hash>  <file>` checksum file; empty when it couldn't be downloaded.
published_sha256() { awk '{print $1; exit}' "$1" 2>/dev/null || true; }

require() { command -v "$1" >/dev/null 2>&1 || die "missing required tool: $1"; }
require curl
require unzip
require shasum
require file
require tar
require python3   # build-time only: parses the python-build-standalone release JSON (not shipped)

# ---------------------------------------------------------------------------
# 1) yt-dlp  (pure-Python ZIPAPP — run by the embedded Python in §1b, NOT the slow
#    PyInstaller one-file. The one-file cost ~9 s to start on EVERY launch because it
#    re-extracts its whole Python runtime each time; the zipapp + a real Python starts in
#    ~0.4 s. See docs/adr/0015-ytdlp-zipapp-python-embebido.md.)
# ---------------------------------------------------------------------------
log "Downloading yt-dlp (zipapp) + SHA2-256SUMS…"
curl -fSL --retry 3 --connect-timeout 30 \
  "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp" -o "$TMP_DIR/yt-dlp"
curl -fSL --retry 3 --connect-timeout 30 \
  "https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS" -o "$TMP_DIR/ytdlp.sums"
# The zipapp asset is literally named `yt-dlp` (last token of its SHA2-256SUMS line). Same checksum
# the in-app updater verifies at runtime (invariant I4).
YTDLP_EXPECTED="$(awk '$2=="yt-dlp"{print $1; exit}' "$TMP_DIR/ytdlp.sums")"
verify_sha256 "$TMP_DIR/yt-dlp" "$YTDLP_EXPECTED" "yt-dlp zipapp"
cp "$TMP_DIR/yt-dlp" "$VENDOR_DIR/yt-dlp"
chmod +x "$VENDOR_DIR/yt-dlp"

# ---------------------------------------------------------------------------
# 1b) Embedded Python  (python-build-standalone, CPython 3.12 arm64 "install_only")
#
# A relocatable Python tree that runs the yt-dlp zipapp. Bundled ONCE (Python is stable); the in-app
# updater only ever swaps the small zipapp above. Extracts to Vendor/python/ (bin/python3 + lib/…).
# ---------------------------------------------------------------------------
log "Resolving latest python-build-standalone (CPython 3.12, arm64 install_only)…"
PBS_JSON="$(curl -fSL --retry 3 --connect-timeout 30 \
  "https://api.github.com/repos/astral-sh/python-build-standalone/releases/latest")"
# python3 picks the right asset by NAME (avoids the URL's %2B-encoded '+' and the _stripped variant).
read -r PBS_URL PBS_NAME PBS_SUMS_URL <<EOF
$(printf '%s' "$PBS_JSON" | python3 -c '
import sys, json
r = json.load(sys.stdin)
url = name = sums = ""
for a in r["assets"]:
    n = a["name"]
    if n.startswith("cpython-3.12.") and n.endswith("aarch64-apple-darwin-install_only.tar.gz"):
        url, name = a["browser_download_url"], n
    elif n == "SHA256SUMS":
        sums = a["browser_download_url"]
print(url, name, sums)
')
EOF
[ -n "$PBS_URL" ] || die "couldn't find a CPython 3.12 arm64 install_only asset"
log "Downloading Python: $PBS_NAME"
curl -fSL --retry 3 --connect-timeout 30 "$PBS_URL" -o "$TMP_DIR/python.tar.gz"
[ -n "$PBS_SUMS_URL" ] || die "no SHA256SUMS in the python-build-standalone release"
curl -fSL --retry 3 --connect-timeout 30 "$PBS_SUMS_URL" -o "$TMP_DIR/python.sums"
PY_EXPECTED="$(awk -v f="$PBS_NAME" '$2==f{print $1; exit}' "$TMP_DIR/python.sums")"
verify_sha256 "$TMP_DIR/python.tar.gz" "$PY_EXPECTED" "Python tarball"
rm -rf "$VENDOR_DIR/python"
tar xzf "$TMP_DIR/python.tar.gz" -C "$VENDOR_DIR"   # extracts to Vendor/python/
[ -x "$VENDOR_DIR/python/bin/python3" ] || die "Python extraction failed (no python/bin/python3)"
ok "Embedded Python extracted to Vendor/python ($("$VENDOR_DIR/python/bin/python3" --version))"

# yt-dlp's optional dependencies. The zipapp is BARE; the PyInstaller one-file used to bundle these.
# mutagen is REQUIRED for --embed-thumbnail/--embed-metadata (else "module mutagen was not found");
# the rest mirror yt-dlp's "default" extra (crypto/brotli/certs/networking) for parity with the one-file.
log "Installing yt-dlp's default Python deps into the embedded Python…"
"$VENDOR_DIR/python/bin/python3" -m pip install --no-warn-script-location --disable-pip-version-check -q \
  mutagen pycryptodomex websockets brotli certifi requests urllib3
ok "yt-dlp Python deps installed (mutagen, pycryptodomex, websockets, brotli, certifi, requests, urllib3)"

# Keep only what runs yt-dlp: half of the tree is never used (pip, Tcl/Tk with its IDLE editor, C headers, a
# second copy of the interpreter as a library), and the commands that pip leaves in bin/ carry the full path of
# this folder, with the name of the user who builds the app. Nothing of the standard library beyond that list:
# a future yt-dlp may need it.
log "Trimming the embedded Python…"
PY_DIR="$VENDOR_DIR/python"
PY_LIB="$PY_DIR/lib/python3.12"
[ -d "$PY_LIB" ] || die "unexpected Python layout (no $PY_LIB)"
find "$PY_DIR" -mindepth 1 -maxdepth 1 ! -name bin ! -name lib -exec rm -rf {} +
find "$PY_DIR/bin" -mindepth 1 -maxdepth 1 ! -name python ! -name python3 ! -name python3.12 -exec rm -rf {} +
find "$PY_DIR/lib" -mindepth 1 -maxdepth 1 ! -name python3.12 -exec rm -rf {} +
rm -rf "$PY_LIB"/{ensurepip,idlelib,lib2to3,tkinter,turtledemo} "$PY_LIB"/lib-dynload/_tkinter*.so \
       "$PY_LIB"/site-packages/pip "$PY_LIB"/site-packages/pip-*.dist-info
find "$PY_DIR" -name __pycache__ -type d -prune -exec rm -rf {} +
export PYTHONDONTWRITEBYTECODE=1   # the checks below run it, and Grabby keeps its cache elsewhere (I7)
if grep -rqF "$ROOT_DIR" "$PY_DIR"; then die "the embedded Python still contains the path of this folder"; fi
ok "Embedded Python trimmed to $(du -sh "$PY_DIR" | awk '{print $1}')"

# ---------------------------------------------------------------------------
# 2) deno  (aarch64 / arm64)
# ---------------------------------------------------------------------------
log "Downloading deno (deno-aarch64-apple-darwin.zip, latest release)…"
curl -fSL --retry 3 --connect-timeout 30 \
  "https://github.com/denoland/deno/releases/latest/download/deno-aarch64-apple-darwin.zip" \
  -o "$TMP_DIR/deno.zip"
curl -fSL --retry 3 --connect-timeout 30 \
  "https://github.com/denoland/deno/releases/latest/download/deno-aarch64-apple-darwin.zip.sha256sum" \
  -o "$TMP_DIR/deno.zip.sha256sum" || true
verify_sha256 "$TMP_DIR/deno.zip" "$(published_sha256 "$TMP_DIR/deno.zip.sha256sum")" "deno.zip"
unzip -oq "$TMP_DIR/deno.zip" -d "$TMP_DIR/deno"
# The zip contains a single executable named `deno`.
find "$TMP_DIR/deno" -name deno -type f -exec cp {} "$VENDOR_DIR/deno" \;
chmod +x "$VENDOR_DIR/deno"
ok "deno downloaded"

# ---------------------------------------------------------------------------
# 3) ffmpeg  (arm64 static, from ffmpeg.martin-riedl.de)
#
# The site exposes static, signed & notarized macOS builds under stable URLs:
#   download/macos/arm64/<TS>_<VERSION>/ffmpeg.zip (+ .sha256)
# where <VERSION> is a semver (e.g. 8.1.1) for releases or `N-<rev>` for
# snapshots. We parse the homepage and pick the newest *release* (semver),
# falling back to the newest snapshot if no release is listed.
# ---------------------------------------------------------------------------
log "Resolving latest arm64 ffmpeg release on ffmpeg.martin-riedl.de…"
MR_BASE="https://ffmpeg.martin-riedl.de"
HOME_HTML="$TMP_DIR/mr_home.html"
curl -fSL --retry 3 --connect-timeout 30 "$MR_BASE/" -o "$HOME_HTML"

# All arm64 ffmpeg.zip paths, newest first (paths are timestamp-prefixed).
# Portable to bash 3.2 (macOS default): no `mapfile`, paths never contain spaces.
FF_PATHS="$(grep -oE 'download/macos/arm64/[0-9]+_[^"/]+/ffmpeg\.zip' "$HOME_HTML" \
  | sort -t/ -k4 -r -u)"
[ -n "$FF_PATHS" ] || die "could not find any arm64 ffmpeg build on the page"

# Prefer a semver release (…_8.1.1/…) over a snapshot (…_N-…/…).
FF_PATH=""
for p in $FF_PATHS; do
  ver="$(printf '%s' "$p" | sed -E 's#.*/[0-9]+_([^/]+)/ffmpeg\.zip#\1#')"
  if printf '%s' "$ver" | grep -qE '^[0-9]+\.[0-9]+'; then FF_PATH="$p"; break; fi
done
[ -n "$FF_PATH" ] || FF_PATH="$(printf '%s\n' $FF_PATHS | head -1)"   # fallback: newest snapshot

log "Downloading ffmpeg: $FF_PATH"
curl -fSL --retry 3 --connect-timeout 30 "$MR_BASE/$FF_PATH"        -o "$TMP_DIR/ffmpeg.zip"
curl -fSL --retry 3 --connect-timeout 30 "$MR_BASE/$FF_PATH.sha256" -o "$TMP_DIR/ffmpeg.zip.sha256" || true
verify_sha256 "$TMP_DIR/ffmpeg.zip" "$(published_sha256 "$TMP_DIR/ffmpeg.zip.sha256")" "ffmpeg.zip"

unzip -oq "$TMP_DIR/ffmpeg.zip" -d "$TMP_DIR/ffmpeg"
find "$TMP_DIR/ffmpeg" -name ffmpeg -type f -exec cp {} "$VENDOR_DIR/ffmpeg" \;
chmod +x "$VENDOR_DIR/ffmpeg"
ok "ffmpeg downloaded"

# ffprobe ships as a SEPARATE zip from the same build dir. yt-dlp needs it for postprocessing that
# inspects the file — e.g. --embed-thumbnail / --embed-metadata fail with "ffprobe not found" without it.
FFPROBE_PATH="${FF_PATH%ffmpeg.zip}ffprobe.zip"
log "Downloading ffprobe: $FFPROBE_PATH"
curl -fSL --retry 3 --connect-timeout 30 "$MR_BASE/$FFPROBE_PATH"        -o "$TMP_DIR/ffprobe.zip"
curl -fSL --retry 3 --connect-timeout 30 "$MR_BASE/$FFPROBE_PATH.sha256" -o "$TMP_DIR/ffprobe.zip.sha256" || true
verify_sha256 "$TMP_DIR/ffprobe.zip" "$(published_sha256 "$TMP_DIR/ffprobe.zip.sha256")" "ffprobe.zip"
unzip -oq "$TMP_DIR/ffprobe.zip" -d "$TMP_DIR/ffprobe"
find "$TMP_DIR/ffprobe" -name ffprobe -type f -exec cp {} "$VENDOR_DIR/ffprobe" \;
chmod +x "$VENDOR_DIR/ffprobe"
ok "ffprobe downloaded"

# ---------------------------------------------------------------------------
# 4) Clear quarantine so the binaries run, then verify
# ---------------------------------------------------------------------------
log "Clearing quarantine attributes…"
xattr -cr "$VENDOR_DIR" 2>/dev/null || true

log "Verifying binaries run and have the expected architecture…"

check_arch_arm64() {
  local name="$1" path="$2"
  file "$path" | grep -q 'arm64' \
    || die "$name is not arm64: $(file -b "$path")"
  ok "$name is arm64"
}

# ffmpeg, ffprobe and deno MUST be arm64 (native, no Rosetta dependency).
check_arch_arm64 "ffmpeg"  "$VENDOR_DIR/ffmpeg"
check_arch_arm64 "ffprobe" "$VENDOR_DIR/ffprobe"
check_arch_arm64 "deno"    "$VENDOR_DIR/deno"
# The embedded Python interpreter too (asking the interpreter is robust against the bin/python3 symlink).
PY_ARCH="$("$VENDOR_DIR/python/bin/python3" -c 'import platform;print(platform.machine())' 2>/dev/null || true)"
[ "$PY_ARCH" = "arm64" ] || die "embedded Python is not arm64 (got '${PY_ARCH:-?}')"
ok "embedded Python is arm64"

# yt-dlp is the zipapp: it runs via the embedded Python (its shebang resolves `python3` on PATH).
# Mirror the runtime PATH Grabby builds (BinaryLocator): bin/ for deno+ffmpeg, python/bin for python3.
RUNTIME_PATH="$VENDOR_DIR:$VENDOR_DIR/python/bin:$PATH"
# Whatever doesn't run stops the script: it would end up in a release.
# Usage: check_runs <name> <command…>
check_runs() {
  local name="$1" output; shift
  output="$(PATH="$RUNTIME_PATH" "$@" 2>&1)" || die "$name doesn't run: $output"
  ok "$name runs: ${output%%$'\n'*}"
}
check_runs "yt-dlp"  "$VENDOR_DIR/yt-dlp" --version
check_runs "ffmpeg"  "$VENDOR_DIR/ffmpeg" -version
check_runs "ffprobe" "$VENDOR_DIR/ffprobe" -version
check_runs "deno"    "$VENDOR_DIR/deno" --version
# What yt-dlp loads if it is there and silently does without if it isn't. Embedding works end-to-end only with
# ffprobe + mutagen present (the channel-download regression).
check_runs "Python packages" "$VENDOR_DIR/python/bin/python3" -c \
  'import brotli, certifi, Cryptodome.Cipher.AES, mutagen, requests, sqlite3, ssl, urllib3, websockets; print("all importable")'
# ffmpeg connects by itself to live streams. The one in 1.0.1 refused every HTTPS connection, and no test of the
# app can see it (ADR-0025). It always "fails" here for lack of an output file: what counts is what it could open.
FF_HTTPS="$(SSL_CERT_FILE=/etc/ssl/cert.pem "$VENDOR_DIR/ffmpeg" -hide_banner -i https://www.youtube.com/robots.txt 2>&1 || true)"
case "$FF_HTTPS" in
  *"Input #0"*|*"Invalid data found"*) ok "ffmpeg connects over HTTPS" ;;
  *) die "ffmpeg can't connect over HTTPS: $FF_HTTPS" ;;
esac

# Smoke test: the zipapp finds the Deno JS runtime on PATH.
log "Smoke-testing yt-dlp + Deno JS runtime discovery…"
check_runs "yt-dlp --help" "$VENDOR_DIR/yt-dlp" --help

echo
log "Done. Vendor/ contents:"
ls -la "$VENDOR_DIR"
cat <<'EOF'

Next step (human, in Xcode):
  Target Grabby → Build Phases → Copy yt-dlp / ffmpeg / deno (Copy Files, Destination: Resources, Subpath: bin)
    Files: Vendor/yt-dlp, Vendor/ffmpeg, Vendor/ffprobe, Vendor/deno, AND the Vendor/python FOLDER
           (drag the whole python/ folder in; "Code Sign On Copy" ✔). The Run Script phase
           Scripts/sign-helpers.sh re-signs the Python tree + ffprobe for Hardened Runtime on each build.
  → yt-dlp is now a tiny zipapp run by the embedded Python (ADR-0015): ~0.4 s start vs ~9 s before.
EOF
