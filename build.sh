#!/bin/zsh
# ./build.sh            build the app into build/
# ./build.sh run        build, then (re)open it
# ./build.sh install    build, put it in /Applications and open it
# ./build.sh test       run the checks (add an absolute folder path to save panel pictures)
# ./build.sh icon       redraw Assets/AppIcon.icns
# ./build.sh live       run the checks and print what the real CLIs report
set -euo pipefail
cd "$(dirname "$0")"

# The app's name lives here and nowhere else.
APP_NAME="Sightglass"
BUNDLE_ID="com.jlsteenwyk.sightglass"
VERSION="1.0"

# The newest SDK can be ahead of the installed compiler, so use the first one that works.
find_sdk() {
  local sdk
  for sdk in "$(xcrun --show-sdk-path)" /Library/Developer/CommandLineTools/SDKs/MacOSX*.*.sdk(NOn); do
    if echo 'print(1)' | swiftc -sdk "$sdk" -typecheck - 2>/dev/null; then echo "$sdk"; return; fi
  done
  echo "No macOS SDK here works with the installed Swift compiler." >&2
  return 1
}

SDK=$(find_sdk)
SWIFTC=(swiftc -sdk "$SDK" -target "$(uname -m)-apple-macos14.0" -swift-version 5)
mkdir -p build

case "${1:-build}" in
  test|live)
    $SWIFTC Sources/{Core,CLI,API,Store,Views}.swift Tests/main.swift -o build/checks
    exec build/checks "$@"
    ;;
  icon)
    mkdir -p Assets
    $SWIFTC Tools/icon.swift -o build/icon
    build/icon build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o Assets/AppIcon.icns
    echo "Drew Assets/AppIcon.icns"
    ;;
  build|run|install)
    APP="build/$APP_NAME.app"
    rm -rf "$APP"
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp -R Assets/AppIcon.icns Assets/logos "$APP/Contents/Resources/"
    $SWIFTC -O Sources/*.swift -o "$APP/Contents/MacOS/$APP_NAME"
    cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
    codesign --force --sign - "$APP" 2>/dev/null
    echo "Built $PWD/$APP"
    [[ "${1:-build}" == build ]] && exit
    pkill -x "$APP_NAME" && sleep 1 || true
    if [[ "$1" == install ]]; then
      rm -rf "/Applications/$APP_NAME.app"
      mv "$APP" /Applications/
      APP="/Applications/$APP_NAME.app"
      echo "Installed $APP"
    fi
    open "$APP"
    ;;
  *) sed -n '2,7p' "$0"; exit 1 ;;
esac
