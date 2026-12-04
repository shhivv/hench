#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
NAME="Hench"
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
    echo "Pinned signing identity is unavailable. Restore that certificate before updating Hench." >&2
    exit 1
fi

# The Mac's colours are generated from design/palette.json, like the iPhone's: stop if they've drifted.
if command -v node >/dev/null; then node Scripts/palette.mjs --check; fi

echo "Building…"
swift build -c release
APP="$BUILD/$NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# SwiftPM still builds the executable as Aero (its target); the app runs it as Hench.
cp "$BUILD/Aero" "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The Liquid Glass icon (macOS 26 and later), compiled from Resources/AppIcon.icon by Scripts/make-icon.sh.
cp Resources/Assets.car "$APP/Contents/Resources/Assets.car"
# The lid helper's launchd property list (Sources/Aero/LidHelper.swift), where SMAppService looks for it.
mkdir -p "$APP/Contents/Library/LaunchDaemons"
cp Resources/LaunchDaemons/com.getaero.app.lid.plist "$APP/Contents/Library/LaunchDaemons/"
# Aero drives apps with its own Swift code (Aero SDK). The Python arc-cua runtime earlier builds shipped is no longer
# used; take it out of a bundle left from one, so it isn't signed into this build.
rm -rf "$APP/Contents/Resources/arc-cua"

# Aero Cloud (docs/aero-cloud.md) needs iCloud and push entitlements, which macOS grants only with a provisioning
# profile. When the untracked file .aero-provisioning-profile names a Developer ID profile for this app (its path, on
# one line), the profile is embedded and the app is signed with Resources/Aero.cloud.entitlements; otherwise it is
# signed exactly as before, and Aero Cloud stays off. A profile that doesn't fit stops the build, because macOS won't
# launch an app whose entitlements its profile doesn't grant.
ENTITLEMENTS="Resources/Aero.entitlements"
PROFILE_FILE="$ROOT/.aero-provisioning-profile"
rm -f "$APP/Contents/embedded.provisionprofile"
if [[ -f "$PROFILE_FILE" ]]; then
    CLOUD_ENTITLEMENTS="Resources/Aero.cloud.entitlements"
    PROFILE="$(head -n 1 "$PROFILE_FILE")"
    PROFILE="${PROFILE/#\~/$HOME}"
    if [[ ! -f "$PROFILE" ]]; then
        echo "The provisioning profile named in .aero-provisioning-profile doesn't exist: $PROFILE" >&2
        exit 1
    fi
    DECODED="$(mktemp)"
    trap 'rm -f "$DECODED"' EXIT
    if ! security cms -D -i "$PROFILE" > "$DECODED" 2>/dev/null; then
        echo "Could not read the provisioning profile: $PROFILE" >&2
        exit 1
    fi
    plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null; }
    APP_ID="$(plist_value com.apple.application-identifier "$CLOUD_ENTITLEMENTS")"
    if [[ "$(plist_value Entitlements:com.apple.application-identifier "$DECODED" || true)" != "$APP_ID" ]]; then
        echo "The provisioning profile is not for $APP_ID: $PROFILE" >&2
        exit 1
    fi
    TEAM="$(plist_value com.apple.developer.team-identifier "$CLOUD_ENTITLEMENTS")"
    if [[ "$(plist_value TeamIdentifier:0 "$DECODED" || true)" != "$TEAM" || "$APP_ID" != "$TEAM.$BUNDLE_ID" ]]; then
        echo "The provisioning profile, the cloud entitlements and the bundle ID must all be team $TEAM's $BUNDLE_ID." >&2
        exit 1
    fi
    EXPIRES="$(plutil -extract ExpirationDate raw -o - "$DECODED" 2>/dev/null || true)"
    if [[ -z "$EXPIRES" || "$EXPIRES" < "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]]; then
        echo "The provisioning profile has expired ($EXPIRES). Download a new one: $PROFILE" >&2
        exit 1
    fi
    # The profile must name the pinned certificate; it is never a reason to sign with another.
    PINNED="$(printf '%s' "$IDENTITY" | tr '[:lower:]' '[:upper:]')"
    CERTIFIED=false
    for ((index=0; ; index++)); do
        CERTIFICATE="$(plutil -extract "DeveloperCertificates.$index" raw -o - "$DECODED" 2>/dev/null)" || break
        if [[ "$(printf '%s' "$CERTIFICATE" | base64 -D | shasum -a 1 | awk '{print toupper($1)}')" == "$PINNED" ]]; then
            CERTIFIED=true
            break
        fi
    done
    if ! $CERTIFIED; then
        echo "The provisioning profile doesn't include the pinned signing certificate ($IDENTITY). Make it for that certificate." >&2
        exit 1
    fi
    # And it must grant every entitlement the app claims beyond the hardened runtime's own. WeatherKit is optional:
    # without it in the profile the app is signed without it, and Aero's weather tool says it's off.
    OPTIONAL_KEYS=" com.apple.developer.weatherkit "
    SIGNING_ENTITLEMENTS="$(mktemp -t aero-entitlements)"
    trap 'rm -f "$DECODED" "$SIGNING_ENTITLEMENTS"' EXIT
    cp "$CLOUD_ENTITLEMENTS" "$SIGNING_ENTITLEMENTS"
    for KEY in $(plutil -p "$CLOUD_ENTITLEMENTS" | sed -n 's/^  "\([^"]*\)" =>.*/\1/p'); do
        if [[ "$KEY" == com.apple.security.* ]]; then continue; fi
        if ! plist_value "Entitlements:$KEY" "$DECODED" >/dev/null; then
            if [[ "$OPTIONAL_KEYS" == *" $KEY "* ]]; then
                /usr/libexec/PlistBuddy -c "Delete :$KEY" "$SIGNING_ENTITLEMENTS"
                echo "The provisioning profile doesn't grant $KEY, so it's left out (turn it on for the App ID to add it)."
                continue
            fi
            echo "The provisioning profile doesn't grant $KEY. Add the capability to the App ID and download the profile again." >&2
            exit 1
        fi
    done
    cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
    ENTITLEMENTS="$SIGNING_ENTITLEMENTS"
    echo "Embedding the Developer ID provisioning profile: Aero Cloud (iCloud) is on."
fi

echo "Signing with the pinned Apple identity…"
codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

# Certificate-signed updates must continue to satisfy the installed identity.
INSTALLED="$ROOT/$NAME.app"
# The app was called Third Hand, then Aero, before it became Hench: the same bundle ID and signature, so a copy under
# an old name is the one this build must continue, and is moved aside once Hench is installed.
LEGACY=("$ROOT/Aero.app" "$ROOT/Third Hand.app")
CURRENT="$INSTALLED"
if [[ ! -d "$CURRENT" ]]; then
    for OLD in "${LEGACY[@]}"; do
        if [[ -d "$OLD" ]]; then CURRENT="$OLD"; break; fi
    done
fi
if [[ -d "$CURRENT" ]]; then
    OLD_REQUIREMENT="$(codesign -d -r- "$CURRENT" 2>&1 | sed -n 's/^designated => //p')"
    # The bundle ID changed on purpose, from com.thirdhand.app to com.aero.app and then to com.getaero.app (another
    # developer holds com.aero.app): the signing certificate must still match, so only the identifier in the old
    # requirement is replaced.
    for OLD_ID in com.thirdhand.app com.aero.app; do
        OLD_REQUIREMENT="${OLD_REQUIREMENT//identifier \"$OLD_ID\"/identifier \"$BUNDLE_ID\"}"
    done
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
    # also a process named Hench (Hench.app/Hench), and must be left alone.
    MAC_APPS='(Hench\.app/Contents/MacOS/Hench|Aero\.app/Contents/MacOS/Aero|ThirdHand\.app/Contents/MacOS/ThirdHand)( |$)'
    pkill -f "$MAC_APPS" || true
    for ((attempt=0; attempt<50; attempt++)); do
        if ! pgrep -f "$MAC_APPS" >/dev/null; then break; fi
        sleep 0.1
    done
    if pgrep -f "$MAC_APPS" >/dev/null; then
        echo "Hench did not quit; installation stopped without replacing it." >&2
        exit 1
    fi
    if [[ -d "$INSTALLED" ]]; then mv "$INSTALLED" "$STAGE/Previous $NAME.app"; fi
    if ! mv "$STAGE/$NAME.app" "$INSTALLED"; then
        if [[ -d "$STAGE/Previous $NAME.app" ]]; then mv "$STAGE/Previous $NAME.app" "$INSTALLED"; fi
        exit 1
    fi
    for OLD in "${LEGACY[@]}"; do
        if [[ -d "$OLD" ]]; then mv "$OLD" "$STAGE/Previous $(basename "$OLD")"; fi
    done
    # macOS caches an app's icon by its folder's date, and ditto keeps the date the build folder was first made: dated
    # now, the installed app's icon is read again instead of an old build's coming back in the Dock.
    touch "$INSTALLED" "$INSTALLED/Contents" "$INSTALLED/Contents/Resources"
    # The copies kept aside share the app's bundle id: macOS forgets them, so the Dock and Finder take the installed
    # app's icon, not an old copy's. The files stay.
    LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    for KEPT in "$STAGE"/Previous*.app; do
        if [[ -d "$KEPT" ]]; then "$LSREGISTER" -u "$KEPT" 2>/dev/null || true; fi
    done
    "$LSREGISTER" -f "$INSTALLED" 2>/dev/null || true
    echo "Updated: $INSTALLED"
    echo "Previous copy retained in: $STAGE"
else
    echo "Built: $APP"
    echo "Install updates at the fixed app path with: bash Scripts/build.sh --install"
fi
