#!/bin/zsh
# Builds desk-agent, the Desk assistant in a terminal (DeskAgent/ + the provider-neutral
# harness in Desk/Harness, without the app-only Projects tools).
#
#   scripts/desk-agent.sh            build build/desk-agent
#   scripts/desk-agent.sh install    also copy it to ~/.local/bin/desk-agent
set -e
cd "$(dirname "$0")/.."
BIN=build/desk-agent
mkdir -p build
SOURCES=(Desk/Harness/*.swift Desk/Harness/Providers/*.swift Desk/Harness/Tools/*.swift Desk/Harness/Memory/*.swift DeskAgent/*.swift)
if command -v xcrun >/dev/null; then
  xcrun swiftc -swift-version 6 -O -parse-as-library -target "$(uname -m)-apple-macos14.0" -o $BIN $SOURCES
else
  swiftc -swift-version 6 -O -parse-as-library -o $BIN $SOURCES
fi
echo "Built $BIN"
if [[ "$1" == "install" ]]; then
  mkdir -p ~/.local/bin
  cp $BIN ~/.local/bin/desk-agent
  echo "Installed ~/.local/bin/desk-agent"
fi
