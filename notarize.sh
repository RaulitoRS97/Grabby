#!/usr/bin/env bash
#
# notarize.sh — Build, sign (Developer ID), notarize and staple Grabby.app and its installer, Grabby.dmg.
#
# Grabby ships outside the App Store as a notarized Developer ID app (ADR-0003). It embeds helpers in
# Contents/Resources/bin: deno, ffmpeg, ffprobe, an embedded Python tree (python/), and yt-dlp — which
# is now a Python ZIPAPP (a script run by that Python, ADR-0015), NOT a Mach-O. Signing rules:
#   * the APP gets com.apple.security.cs.disable-library-validation (load vendor-signed helpers),
#   * deno (JIT) needs com.apple.security.cs.allow-unsigned-executable-memory on its own signature,
#   * the embedded Python interpreter gets disable-library-validation so it can load its .so modules,
#   * ffmpeg / ffprobe and every Python .so/.dylib just get the hardened runtime,
#   * the yt-dlp zipapp is NOT signed (it is a script; the signed Python runs it — ADR-0015).
# Everything is signed inside-out (Python modules + helpers first, app last), each with `--options
# runtime` and `--timestamp`. `--deep` is NOT used for signing (deprecated; sign each item explicitly).
#
# ----------------------------------------------------------------------------------------------------
# ONE-TIME SETUP (human):
#
#   1. You need a "Developer ID Application" certificate in your keychain (Apple Developer Program).
#      The "Apple Development" / "Apple Distribution" certs are NOT enough for distribution.
#      Check with:  security find-identity -v -p codesigning | grep "Developer ID Application"
#
#   2. Create an app-specific password at https://appleid.apple.com (Sign-In and Security), then
#      store a reusable notarization profile in your keychain:
#
#        xcrun notarytool store-credentials "GrabbyNotary" \
#          --apple-id "you@example.com" \
#          --team-id  "TEAMID10CH" \
#          --password "abcd-efgh-ijkl-mnop"     # the app-specific password
#
#   3. Make sure the Xcode "Copy yt-dlp / ffmpeg / deno" Copy Files phase ships yt-dlp, ffmpeg, ffprobe,
#      deno AND the python/ folder (see the README "Build & run" section), and ./fetch-binaries.sh has
#      populated Vendor/.
#
# CONFIGURE: copy notarize.env.example to notarize.env and fill it in, or export these:
#   DEVELOPER_ID   e.g. "Developer ID Application: YOUR NAME (TEAMID10CH)"
#   NOTARY_PROFILE e.g. "GrabbyNotary"   (the keychain profile from step 2)
#
# USAGE:  ./notarize.sh
# ----------------------------------------------------------------------------------------------------
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

# Load optional config file.
[ -f "$ROOT_DIR/notarize.env" ] && set -a && . "$ROOT_DIR/notarize.env" && set +a

SCHEME="Grabby"
CONFIG="Release"
BUILD_DIR="$ROOT_DIR/build"
APP_ENTITLEMENTS="$ROOT_DIR/Grabby/Grabby.entitlements"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m  ok\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Resolve the Developer ID identity.
# ---------------------------------------------------------------------------
if [ -z "${DEVELOPER_ID:-}" ]; then
  DEVELOPER_ID="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep "Developer ID Application" | head -1 | sed -E 's/.*"(.*)"/\1/')"
fi
[ -n "${DEVELOPER_ID:-}" ] || die "No Developer ID Application identity. Set DEVELOPER_ID or install the cert (see header)."
log "Signing identity: $DEVELOPER_ID"

# ---------------------------------------------------------------------------
# Build the Release app (no get-task-allow leak: CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO).
# ---------------------------------------------------------------------------
log "Building $SCHEME ($CONFIG)…"
xcodebuild -scheme "$SCHEME" -configuration "$CONFIG" \
  -derivedDataPath "$BUILD_DIR" \
  -destination 'platform=macOS' \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  clean build >/dev/null
APP="$BUILD_DIR/Build/Products/$CONFIG/Grabby.app"
[ -d "$APP" ] || die "Built app not found at $APP"
ok "Built $APP"

BIN_DIR="$APP/Contents/Resources/bin"
for h in yt-dlp ffmpeg ffprobe deno python/bin/python3; do
  [ -x "$BIN_DIR/$h" ] \
    || die "Helper missing: $BIN_DIR/$h. The Copy Files phase must ship yt-dlp, ffmpeg, ffprobe, deno AND python/ (see §A.5); run ./fetch-binaries.sh first."
done

# ---------------------------------------------------------------------------
# Helper entitlements (JIT/executable memory) — only for yt-dlp + deno.
# ---------------------------------------------------------------------------
HELPER_ENT="$(mktemp -t grabby-helper-XXXX).plist"
DMG_DIR="$(mktemp -d -t grabby-dmg)"
trap 'rm -f "$HELPER_ENT"; rm -rf "$DMG_DIR"' EXIT
cat > "$HELPER_ENT" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.cs.allow-unsigned-executable-memory</key>
	<true/>
	<key>com.apple.security.cs.disable-library-validation</key>
	<true/>
</dict>
</plist>
PLIST

sign() { codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID" "$@"; }

# ---------------------------------------------------------------------------
# Sign inside-out: helpers first (JIT ones with entitlements), then the app last.
# ---------------------------------------------------------------------------
log "Signing helpers (inside-out)…"
# yt-dlp is a Python ZIPAPP (a script, not a Mach-O) — run by the embedded Python, so it is NOT signed.
sign --entitlements "$HELPER_ENT" "$BIN_DIR/deno"    && ok "signed deno (JIT entitlements)"
sign                              "$BIN_DIR/ffmpeg"  && ok "signed ffmpeg"
sign                              "$BIN_DIR/ffprobe" && ok "signed ffprobe"

# Embedded Python (runs the zipapp — ADR-0015): sign every module/dylib first (inner code), then the
# interpreter with the library-validation entitlement so it can load them under Hardened Runtime.
PY_DIR="$BIN_DIR/python"
find "$PY_DIR" \( -name '*.so' -o -name '*.dylib' \) -type f -print0 \
  | xargs -0 codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID"
PY_BIN="$(ls "$PY_DIR"/bin/python3.[0-9]* 2>/dev/null | grep -E 'python3\.[0-9]+$' | head -1)"
[ -n "$PY_BIN" ] && sign --entitlements "$HELPER_ENT" "$PY_BIN" && ok "signed embedded Python ($(basename "$PY_BIN"))"

# Sign any other nested executables/dylibs Xcode placed (frameworks etc.), then the app bundle.
log "Signing the app bundle…"
sign --entitlements "$APP_ENTITLEMENTS" "$APP" && ok "signed Grabby.app"

# ---------------------------------------------------------------------------
# Verify signatures locally (spctl will only say 'accepted' AFTER notarization+staple).
# ---------------------------------------------------------------------------
log "Verifying signatures…"
codesign --verify --deep --strict --verbose=2 "$APP" || die "the signature of the app isn't valid"
ok "codesign --verify passed"
# Not with `| grep -q`: it closes the pipe early, codesign dies of it and `pipefail` makes that a failure.
[[ "$(codesign -dvvv "$PY_BIN" 2>&1)" == *"(runtime)"* ]] || die "the embedded Python has no hardened runtime"
ok "embedded Python has hardened runtime"

# ---------------------------------------------------------------------------
# Notarize + staple (needs the keychain profile).
# ---------------------------------------------------------------------------
if [ -z "${NOTARY_PROFILE:-}" ]; then
  printf '\033[1;33mwarn:\033[0m NOTARY_PROFILE not set — app is signed but NOT notarized.\n'
  printf '      Set NOTARY_PROFILE (see header) and re-run to notarize + staple.\n'
  log "Signed app ready at: $APP"
  exit 0
fi

# Usage: notarize <file to submit> <file that gets the ticket>
notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait \
    || die "Notarization failed. Inspect with: xcrun notarytool log <submission-id> --keychain-profile \"$NOTARY_PROFILE\""
  # `submit --wait` also ends well when Apple rejects the file; without a ticket, stapling doesn't.
  xcrun stapler staple "$2" || die "couldn't staple $2: was it accepted?"
  ok "stapled $(basename "$2")"
}

ZIP="$BUILD_DIR/Grabby.zip"
log "Zipping and submitting the app to Apple notary service (this can take a few minutes)…"
/usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
notarize "$ZIP" "$APP"
spctl -a -vvv -t exec "$APP" || die "Gatekeeper doesn't accept the app"

# ---------------------------------------------------------------------------
# The installer: the stapled app and a shortcut to Applications, compressed with LZMA (ULMO), which takes 40%
# less than the default. It is converted from a plain image because creating it like that directly takes more.
# ---------------------------------------------------------------------------
log "Creating Grabby.dmg…"
DMG="$BUILD_DIR/Grabby.dmg"
mkdir "$DMG_DIR/content"
/usr/bin/ditto "$APP" "$DMG_DIR/content/Grabby.app"
ln -s /Applications "$DMG_DIR/content/Applications"
hdiutil create -quiet -volname Grabby -srcfolder "$DMG_DIR/content" -format UDZO "$DMG_DIR/plain.dmg" \
  || die "couldn't create the image"
# macOS may keep the new image busy for a while.
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  hdiutil convert "$DMG_DIR/plain.dmg" -quiet -ov -format ULMO -o "$DMG" 2>/dev/null && break
  [ "$attempt" -lt 10 ] || die "couldn't compress the image"
  sleep 6
done
codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG" || die "couldn't sign the image"
hdiutil verify -quiet "$DMG" || die "the image isn't valid"
ok "created Grabby.dmg ($(du -h "$DMG" | awk '{print $1}'))"
log "Submitting it to Apple notary service…"
notarize "$DMG" "$DMG"

echo
ok "Done. Notarized app: $APP"
ok "Installer to publish: $DMG"
