#!/usr/bin/env bash
# Builds "Codex Accounts.app" into macos/build. Pass --install to also copy it
# to /Applications.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

swift build -c release
version=$(sed -n 's/^ *"version": "\([^"]*\)".*/\1/p' ../package.json | head -1)
app="build/Codex Accounts.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/CodexAuthBar" "$app/Contents/MacOS/CodexAuthBar"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>CodexAuthBar</string>
  <key>CFBundleIdentifier</key><string>com.loongphy.codex-auth-bar</string>
  <key>CFBundleName</key><string>Codex Accounts</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version%%-*}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
# macOS ties the Accessibility permission to the signature, and an ad hoc one
# changes with every build. Set CODEX_AUTH_BAR_IDENTITY to a valid certificate to
# keep the permission. It is not picked automatically, because macOS removes apps
# signed with a revoked certificate as malware.
#
# The hardened runtime stops other programs from loading code into the app and
# using its Accessibility permission.
codesign --force --options runtime --sign "${CODEX_AUTH_BAR_IDENTITY:--}" "$app"
echo "Built $PWD/$app"

if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/Codex Accounts.app"
  cp -R "$app" /Applications/
  echo "Installed /Applications/Codex Accounts.app"
fi
