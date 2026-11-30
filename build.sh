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

# App icon: AppIcon.png (1024x1024) -> AppIcon.icns
if [[ -f AppIcon.png ]]; then
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET" "$APP/Contents/Resources"
    for s in 16 32 128 256 512; do
        sips -z $s $s AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
        sips -z $((s*2)) $((s*2)) AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc signature by default; set SIGN_IDENTITY="Apple Development: …" to keep permissions across rebuilds.
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
    pkill -x Presenter 2>/dev/null || true
    rm -rf "/Applications/$APP"
    cp -R "$APP" /Applications/
    touch "/Applications/$APP"   # nudge Finder/Spotlight to refresh the icon
    # A rebuilt ad-hoc app counts as a new app to macOS: clear old grants so the prompts come back.
    if [[ -z "${SIGN_IDENTITY:-}" ]]; then
        tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
        tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
    fi
    open "/Applications/$APP"
    echo "Installed and launched /Applications/$APP"
fi
