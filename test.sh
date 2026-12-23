#!/bin/zsh
# Switches your real Dock for a few seconds, then restores it.
# "./test.sh windows" only runs the window fitting test, "./test.sh switch" only
# checks that windows follow the Dock when it changes size, hides or moves to a side.
set -euo pipefail
cd "${0:A:h}"
mkdir -p build
if [[ "${1:-}" == "windows" ]]; then
  xcrun swiftc -swift-version 6 -parse-as-library Sources/WindowFitter.swift Tests/window-test.swift -o build/window-test
  exec build/window-test
fi
if [[ "${1:-}" == "switch" ]]; then
  xcrun swiftc -swift-version 6 -parse-as-library Sources/WindowFitter.swift Tests/window-test.swift -o build/window-test
  xcrun swiftc -swift-version 6 -parse-as-library Sources/DockStore.swift Sources/WindowFitter.swift Tests/switch-test.swift -o build/switch-test
  exec build/switch-test build/window-test
fi
xcrun swiftc -swift-version 6 -parse-as-library Sources/DockStore.swift Tests/live-test.swift -o build/live-test
build/live-test
