#!/bin/bash
# Builds Presenter.app next to this script.
#   ./build.sh            build only
#   ./build.sh install    build, copy to /Applications, reset permissions, launch
set -euo pipefail
cd "$(dirname "$0")"

APP="Presenter.app"
BUNDLE_ID="local.presenter"
ARCH="$(uname -m)"   # arm64 or x86_64

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library -target "${ARCH}-apple-macos14.0" \
    Sources/*.swift -o "$APP/Contents/MacOS/Presenter"
cp Info.plist "$APP/Contents/Info.plist"

# App icon: AppIcon.png (1024x1024, squircle drawn at 824 with margin) -> Icon Composer icon.
# A plain .icns gets shrunk into a gray tile by macOS 26+; a compiled .icon is shown full size.
if [[ -f AppIcon.png ]]; then
    ICON="$(mktemp -d)/AppIcon.icon"
    mkdir -p "$ICON/Assets" "$APP/Contents/Resources"
    sips -c 824 824 AppIcon.png --out "$ICON/Assets/art.png" >/dev/null   # drop the margin/shadow
    sips -z 1024 1024 "$ICON/Assets/art.png" >/dev/null
    cat > "$ICON/icon.json" <<'JSON'
{
  "fill" : { "automatic-gradient" : "srgb:0.13,0.15,0.40,1.0" },
  "groups" : [ {
    "layers" : [ { "glass" : false, "image-name" : "art.png", "name" : "art" } ],
    "shadow" : { "kind" : "none", "opacity" : 0 },
    "translucency" : { "enabled" : false, "value" : 0.5 }
  } ],
  "supported-platforms" : { "squares" : [ "macOS" ] }
}
JSON
    # writes Assets.car (new look) + AppIcon.icns (fallback for older macOS)
    xcrun actool "$ICON" --compile "$PWD/$APP/Contents/Resources" --app-icon AppIcon --platform macosx \
        --minimum-deployment-target 14.0 --output-partial-info-plist "$ICON.plist" >/dev/null || { echo "actool failed: icon not compiled" >&2; exit 1; }
fi

# Ad-hoc signature by default; set SIGN_IDENTITY="Apple Development: …" to keep permissions across rebuilds.
# Signed with the App Sandbox entitlement, as the Mac App Store requires.
codesign --force --sign "${SIGN_IDENTITY:--}" --entitlements Presenter.entitlements "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
    pkill -x Presenter 2>/dev/null || true
    rm -rf "/Applications/$APP"
    cp -R "$APP" /Applications/
    touch "/Applications/$APP"   # nudge Finder/Spotlight to refresh the icon
    # A rebuilt ad-hoc app counts as a new app to macOS: clear old grants so the prompts come back.
    if [[ -z "${SIGN_IDENTITY:-}" ]]; then
        tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
    fi
    open "/Applications/$APP"
    echo "Installed and launched /Applications/$APP"
fi
