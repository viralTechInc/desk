#!/bin/zsh
# "Sync my devices" end to end, without the apps and without iCloud: two planner files on
# disk (a "Mac" and an "iPhone"), each opened by its own process, and one plain temporary
# folder between them. Shows that both planners are kept on first sync, and that an edit
# and a deletion made on one arrive on the other, in both directions.
# Never touches the real planner or the real app's preferences.
set -e
cd "$(dirname "$0")/.."
BIN=build/sync-check
mkdir -p build
echo "Building…"
# The same sources the iPhone target shares with the Mac (EventKit access stays out).
SHARED=(Desk/Domain/*.swift Desk/Persistence/*.swift Desk/Calendar/*.swift)
SHARED=(${SHARED:#*/CalendarService.swift})
xcrun swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos14.0" -o $BIN \
  $SHARED scripts/sync-check.swift

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mac()   { $BIN Mac    "$T/mac"   "$T/folder" "$@" }
phone() { $BIN iPhone "$T/phone" "$T/folder" "$@" }
expect() {  # expect <label> <actual> <wanted>
  if [[ "$2" == "$3" ]]; then echo "ok    $1: $2"; else echo "FAIL  $1: got “$2”, wanted “$3”"; exit 1; fi
}

# Two different planners before they ever meet.
mac add "Gym" 7 >/dev/null
mac add "Lunch" 12 >/dev/null
phone add "Dentist" 15 >/dev/null

# First sync: a merge, never a replacement.
expect "first sync keeps both, on the iPhone" "$(phone sync)" "Dentist | Gym | Lunch"
expect "first sync keeps both, on the Mac"    "$(mac sync)"   "Dentist | Gym | Lunch"
ls "$T/mac/Sync Backups" "$T/phone/Sync Backups" >/dev/null   # each saved a backup before merging

# An edit and a deletion made on the iPhone arrive on the Mac.
phone rename "Gym" "Gym, legs" >/dev/null
phone delete "Lunch" >/dev/null
expect "iPhone edit and deletion reach the Mac" "$(mac sync)" "Dentist | Gym, legs"

# And the other way round.
mac rename "Dentist" "Dentist, 3 pm" >/dev/null
mac delete "Gym, legs" >/dev/null
mac add "Review" 16 >/dev/null
expect "Mac edit, deletion and new block reach the iPhone" "$(phone sync)" "Dentist, 3 pm | Review"

# Nothing comes back once both have seen everything.
expect "the Mac stays settled" "$(mac sync)" "Dentist, 3 pm | Review"

echo "Sync folder: $(ls "$T/folder" | tr '\n' ' ')"
echo "All good."
