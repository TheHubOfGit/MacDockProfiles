#!/bin/zsh
# Builds "build/Dock Profiles.app". Pass --install to also put it in
# /Applications and open it.
set -euo pipefail
cd "${0:A:h}"
app="build/Dock Profiles.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -O -whole-module-optimization -swift-version 6 -target "$(uname -m)-apple-macosx15.0" \
  Sources/*.swift -o "$app/Contents/MacOS/DockProfiles"
cp Resources/Info.plist "$app/Contents/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
# A real certificate keeps the Accessibility permission valid across rebuilds.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${identity:--}" "$app"
echo "Built $app"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x DockProfiles && sleep 1 || true
  rm -rf "/Applications/Dock Profiles.app"
  ditto "$app" "/Applications/Dock Profiles.app"
  open "/Applications/Dock Profiles.app"
  echo "Installed in /Applications"
fi
