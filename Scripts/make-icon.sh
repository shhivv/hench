#!/usr/bin/env bash
# Hench's icon in both apps, from its Icon Composer file (design/logo/icon/make_icon.py draws it; the chosen variant
# is the rounded notch). Needs Xcode 26 or later, for actool and Icon Composer's ictool.
#
#   bash Scripts/make-icon.sh [variant]
#
# - Mac: Resources/AppIcon.icon, compiled by actool into Resources/Assets.car (the Liquid Glass icon, macOS 26 and
#   later, named by CFBundleIconName) and Resources/AppIcon.icns (earlier macOS, CFBundleIconFile).
# - iPhone: Mobile/assets/Hench.icon (app.json's ios.icon), and the icon as the system draws it in
#   Mobile/assets/images/icon.png and splash-icon.png (the launch screen), and avatar.png, Hench's picture in the app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VARIANT="${1:-rounded}"
SOURCE="$ROOT/design/logo/icon/$VARIANT/Hench.icon"
ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
[ -d "$SOURCE" ] || { echo "No icon at $SOURCE: run python3 design/logo/icon/make_icon.py first" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Mac
rm -rf "$ROOT/Resources/AppIcon.icon"
cp -R "$SOURCE" "$ROOT/Resources/AppIcon.icon"
mkdir -p "$WORK/mac"
xcrun actool "$ROOT/Resources/AppIcon.icon" --compile "$WORK/mac" --platform macosx --minimum-deployment-target 14.0 \
  --app-icon AppIcon --output-partial-info-plist "$WORK/mac.plist" --output-format human-readable-text > "$WORK/actool.log"
for file in Assets.car AppIcon.icns; do
  [ -f "$WORK/mac/$file" ] || { cat "$WORK/actool.log" >&2; echo "actool made no $file" >&2; exit 1; }
  cp "$WORK/mac/$file" "$ROOT/Resources/$file"
done
"$ICTOOL" "$SOURCE" --export-image --output-file "$ROOT/Resources/AppIcon.png" --platform macOS --rendition Default \
  --width 512 --height 512 --scale 1 > /dev/null

# iPhone
rm -rf "$ROOT/Mobile/assets/Hench.icon"
cp -R "$SOURCE" "$ROOT/Mobile/assets/Hench.icon"
for name in icon splash-icon; do
  "$ICTOOL" "$SOURCE" --export-image --output-file "$ROOT/Mobile/assets/images/$name.png" --platform iOS \
    --rendition Default --width 1024 --height 1024 --scale 1 > /dev/null
done

# Hench's picture in the iPhone app (a circle, like a contact's): the icon's middle, clear of the glass rim, whose
# highlights would show where the circle cuts the icon's edge.
sips --cropToHeightWidth 880 880 "$ROOT/Mobile/assets/images/icon.png" --out "$WORK/avatar.png" > /dev/null
sips -Z 512 "$WORK/avatar.png" --out "$ROOT/Mobile/assets/images/avatar.png" > /dev/null

echo "Icon: $VARIANT, in Resources/ (Mac) and Mobile/assets/ (iPhone)"
