#!/bin/bash
# Builds the release binary and assembles + signs build/OmniPresence.app.
# Usage: scripts/build-app.sh            (SIGN_IDENTITY env var overrides identity auto-detection)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="OmniPresence"
APP="$ROOT/build/$APP_NAME.app"
SWIFT_FLAGS=(-c release --arch arm64)

bold() { printf '\033[1m%s\033[0m\n' "$*"; }

bold "==> swift build ${SWIFT_FLAGS[*]}"
swift build "${SWIFT_FLAGS[@]}"
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"
[ -x "$BIN_DIR/$APP_NAME" ] || { echo "error: $BIN_DIR/$APP_NAME not found" >&2; exit 1; }

bold "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# SwiftPM resource bundles (e.g. KeyboardShortcuts_KeyboardShortcuts.bundle with its localizations).
# The generated Bundle.module accessor looks in Bundle.main.resourceURL (= Contents/Resources) first,
# and fatalErrors if it can't find the bundle, so they must live there.
shopt -s nullglob
bundles=("$BIN_DIR"/*.bundle)
for b in "${bundles[@]}"; do
  echo "    + Contents/Resources/$(basename "$b")"
  ditto "$b" "$APP/Contents/Resources/$(basename "$b")"
done
for b in "${bundles[@]}"; do
  name="$(basename "$b")"
  [ -d "$APP/Contents/Resources/$name" ] || { echo "error: $name missing from app bundle" >&2; exit 1; }
done

# ---- Signing ---------------------------------------------------------------------------------
# Screen Recording (TCC) grants are bound to the app's designated requirement. With a real certificate
# that requirement is "bundle id + certificate", which survives rebuilds. Ad-hoc signatures pin the
# exact binary hash, so every rebuild looks like a new app and the permission is lost.
IDENTITY="${SIGN_IDENTITY:-}"
IDENTITY_DESC=""
if [ -n "$IDENTITY" ]; then
  IDENTITY_DESC="$IDENTITY (from SIGN_IDENTITY)"
else
  line="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 '"Apple Development:' || true)"
  if [ -n "$line" ]; then
    IDENTITY="$(echo "$line" | awk '{print $2}')"             # SHA-1 hash: unambiguous
    IDENTITY_DESC="$(echo "$line" | sed -E 's/.*"(.*)".*/\1/') [$IDENTITY]"
  fi
fi

if [ -z "$IDENTITY" ]; then
  IDENTITY="-"
  IDENTITY_DESC="ad-hoc"
  cat >&2 <<'WARN'

  ############################################################################################
  #  WARNING: no "Apple Development" signing identity found -- signing AD-HOC.               #
  #                                                                                          #
  #  macOS ties the Screen Recording permission to the code signature. An ad-hoc signature   #
  #  changes on every build, so the permission will be RESET after each rebuild (you'll be   #
  #  asked again, or capture silently fails until you re-toggle it in System Settings).      #
  #                                                                                          #
  #  Fix (free, ~2 minutes):                                                                 #
  #    1. Open Xcode -> Settings -> Accounts, add your Apple ID.                             #
  #    2. Select your "Personal Team" -> Manage Certificates... -> "+" -> Apple Development. #
  #    3. Re-run `make build`. Or set SIGN_IDENTITY="Apple Development: you@example.com".    #
  ############################################################################################

WARN
fi

bold "==> Signing with: $IDENTITY_DESC"
if [[ "$IDENTITY" == "-" ]]; then
  # Ad-hoc: the default designated requirement is the binary's hash, which changes on every
  # build, so macOS forgets the Screen Recording permission. Pin it to the bundle id instead
  # (weaker, but fine for a personal app) so the permission survives rebuilds.
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
  codesign --force --deep --options runtime --timestamp=none --sign - \
    --requirements "=designated => identifier \"$BUNDLE_ID\"" "$APP"
else
  codesign --force --deep --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "    signature verified"
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /    designated requirement: /p'

bold "==> Built $APP"
