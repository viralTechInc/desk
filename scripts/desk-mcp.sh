#!/bin/zsh
# Builds desk-mcp, the tool that lets an AI assistant read and edit the planner through the
# "Sync my devices" folder (see DeskMCP/ and skills/desk/SKILL.md).
#
#   scripts/desk-mcp.sh            build build/desk-mcp
#   scripts/desk-mcp.sh install    also copy it to ~/.local/bin/desk-mcp
set -e
cd "$(dirname "$0")/.."
BIN=build/desk-mcp
mkdir -p build
# The code the apps share (the same merge engine and records), with no app around it.
SHARED=(Desk/Domain/*.swift Desk/Persistence/*.swift Desk/Calendar/*.swift)
SHARED=(${SHARED:#*/CalendarService.swift})
xcrun swiftc -swift-version 6 -O -parse-as-library -target "$(uname -m)-apple-macos14.0" -o $BIN \
  $SHARED DeskMCP/*.swift
echo "Built $BIN"
if [[ "$1" == "install" ]]; then
  mkdir -p ~/.local/bin
  cp $BIN ~/.local/bin/desk-mcp
  echo "Installed ~/.local/bin/desk-mcp"
  echo "Next: desk-mcp setup \"<the folder chosen in Desk under Settings → Sharing → Sync my devices>\""
  echo "Then add the command ~/.local/bin/desk-mcp to your AI client as a local MCP server."
fi
