#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
NAME="Aero"
BUILD="$ROOT/.build/release"
IDENTITY_FILE="$ROOT/.aero-signing-identity"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Resources/Info.plist)"
# The pin made before the app was renamed: the same identity is used, and the old file is left in place.
LEGACY_IDENTITY_FILE="$ROOT/.thirdhand-signing-identity"
if [[ ! -f "$IDENTITY_FILE" && -f "$LEGACY_IDENTITY_FILE" ]]; then cp "$LEGACY_IDENTITY_FILE" "$IDENTITY_FILE"; fi
INSTALL=false
if [[ "${1:-}" == "--install" ]]; then INSTALL=true
elif [[ $# -gt 0 ]]; then echo "Usage: $0 [--install]" >&2; exit 1; fi

# Pin the first certificate locally. Never silently fall back to ad-hoc signing,
# or switch teams/certificate types when the original certificate is unavailable.
if [[ -f "$IDENTITY_FILE" ]]; then
    IDENTITY="$(cat "$IDENTITY_FILE")"
else
    IDENTITIES="$(security find-identity -v -p codesigning)"
    IDENTITY="$(printf '%s\n' "$IDENTITIES" | awk '/"Developer ID Application:/ {print $2; exit}')"
    if [[ -z "$IDENTITY" ]]; then
        IDENTITY="$(printf '%s\n' "$IDENTITIES" | awk '/"Apple Development:/ {print $2; exit}')"
    fi
    if [[ -z "$IDENTITY" ]]; then
        echo "No Apple signing identity found. Install a development or Developer ID certificate; ad-hoc builds reset app permissions." >&2
        exit 1
    fi
    printf '%s\n' "$IDENTITY" > "$IDENTITY_FILE"
fi
if ! security find-identity -v -p codesigning | grep -Fq "$IDENTITY"; then
    echo "Pinned signing identity is unavailable. Restore that certificate before updating Aero." >&2
    exit 1
fi

echo "Building…"
swift build -c release
APP="$BUILD/$NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/Aero" "$APP/Contents/MacOS/Aero"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# arc-cua drives apps in the background; ship its runtime so users don't need Python or uv.
ARC_RUNTIME="$(bash Scripts/bundle-arc-cua.sh "$IDENTITY")"
rm -rf "$APP/Contents/Resources/arc-cua"
ditto "$ARC_RUNTIME" "$APP/Contents/Resources/arc-cua"
rm -f "$APP/Contents/Resources/arc-cua/.complete"
echo "Signing with the pinned Apple identity…"
codesign --force --options runtime --timestamp --entitlements Resources/Aero.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

# Certificate-signed updates must continue to satisfy the installed identity.
INSTALLED="$ROOT/$NAME.app"
# The app was called Third Hand before it became Aero: the same bundle ID and signature, so a copy under the old
# name is the one this build must continue, and is moved aside once Aero is installed.
LEGACY="$ROOT/Third Hand.app"
CURRENT="$INSTALLED"
if [[ ! -d "$CURRENT" && -d "$LEGACY" ]]; then CURRENT="$LEGACY"; fi
if [[ -d "$CURRENT" ]]; then
    OLD_REQUIREMENT="$(codesign -d -r- "$CURRENT" 2>&1 | sed -n 's/^designated => //p')"
    # The bundle ID changed from com.thirdhand.app to com.aero.app on purpose: the signing certificate must
    # still match, so only the identifier in the old requirement is replaced.
    OLD_REQUIREMENT="${OLD_REQUIREMENT//identifier \"com.thirdhand.app\"/identifier \"$BUNDLE_ID\"}"
    if [[ "$OLD_REQUIREMENT" != cdhash* && -n "$OLD_REQUIREMENT" ]]; then
        codesign --verify --strict -R "=$OLD_REQUIREMENT" "$APP"
    fi
fi

if $INSTALL; then
    STAGE="$(mktemp -d "$ROOT/.build/install.XXXXXX")"
    ditto "$APP" "$STAGE/$NAME.app"
    # Finish copying and validation before stopping the running app.
    codesign --verify --strict "$STAGE/$NAME.app"
    # Matched by the Mac bundle's executable path, not the bare process name: the iPhone app in the Simulator is
    # also a process named Aero (Aero.app/Aero), and must be left alone.
    MAC_APPS='(Aero\.app/Contents/MacOS/Aero|ThirdHand\.app/Contents/MacOS/ThirdHand)( |$)'
    pkill -f "$MAC_APPS" || true
    for ((attempt=0; attempt<50; attempt++)); do
        if ! pgrep -f "$MAC_APPS" >/dev/null; then break; fi
        sleep 0.1
    done
    if pgrep -f "$MAC_APPS" >/dev/null; then
        echo "Aero did not quit; installation stopped without replacing it." >&2
        exit 1
    fi
    if [[ -d "$INSTALLED" ]]; then mv "$INSTALLED" "$STAGE/Previous Aero.app"; fi
    if ! mv "$STAGE/$NAME.app" "$INSTALLED"; then
        if [[ -d "$STAGE/Previous Aero.app" ]]; then mv "$STAGE/Previous Aero.app" "$INSTALLED"; fi
        exit 1
    fi
    if [[ -d "$LEGACY" ]]; then mv "$LEGACY" "$STAGE/Previous Third Hand.app"; fi
    echo "Updated: $INSTALLED"
    echo "Previous copy retained in: $STAGE"
else
    echo "Built: $APP"
    echo "Install updates at the fixed app path with: bash Scripts/build.sh --install"
fi
