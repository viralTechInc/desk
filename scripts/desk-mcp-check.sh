#!/bin/zsh
# desk-mcp end to end, without the apps and without iCloud: a "Mac" planner on disk (the
# real store and sync service, driven by scripts/sync-check.swift), the AI tool, and one
# plain temporary folder between them. Shows that the AI reads what the Mac wrote, that
# its edits reach the Mac's planner, that an edit can be undone, and that the MCP
# handshake works. Never touches the real planner or the real sync folder.
set -e
cd "$(dirname "$0")/.."
mkdir -p build
echo "Building…"
scripts/desk-mcp.sh >/dev/null
SHARED=(Desk/Domain/*.swift Desk/Persistence/*.swift Desk/Calendar/*.swift)
SHARED=(${SHARED:#*/CalendarService.swift})
xcrun swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos14.0" -o build/sync-check \
  $SHARED scripts/sync-check.swift

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
DAY=2026-12-07
export SYNC_CHECK_DAY=$DAY DESK_SYNC_FOLDER="$T/folder" DESK_MCP_HOME="$T/ai"
mac() { build/sync-check Mac "$T/mac" "$T/folder" "$@" 2>/dev/null }
ai()  { build/desk-mcp call "$@" }
field() { python3 -c 'import json,sys; d=json.load(sys.stdin)
for k in sys.argv[1].split("."): d = d[int(k)] if k.isdigit() else d[k]
print(d)' "$1" }
titles() { python3 -c 'import json,sys; print(" | ".join(sorted(b["title"] for b in json.load(sys.stdin)["days"][0]["blocks"])))' }
expect() {  # expect <label> <actual> <wanted>
  if [[ "$2" == "$3" ]]; then echo "ok    $1: $2"; else echo "FAIL  $1: got “$2”, wanted “$3”"; exit 1; fi
}

# The Mac has a planner; the AI reads it and writes nothing while it only reads.
mac add "Gym" 7 >/dev/null
mac add "Lunch" 12 >/dev/null
expect "the AI reads the Mac's blocks" "$(ai desk_get_days "{\"from\":\"$DAY\"}" | titles)" "Gym | Lunch"
expect "reading leaves the folder alone" "$(ls "$T/folder" | grep -c desksync)" "1"
[[ ! -e "$T/ai" ]] || { echo "FAIL  reading created $T/ai"; exit 1; }

# Blocks: add, change and delete from the AI; the Mac's own store ends up with them.
ai desk_create_block "{\"date\":\"$DAY\",\"title\":\"Review\",\"start\":\"16:00\",\"end\":\"17:00\"}" >/dev/null
expect "a block the AI added reaches the Mac" "$(mac sync)" "Gym | Lunch | Review"
GYM=$(ai desk_get_days "{\"from\":\"$DAY\"}" | python3 -c 'import json,sys; print([b["id"] for b in json.load(sys.stdin)["days"][0]["blocks"] if b["title"]=="Gym"][0])')
EDIT=$(ai desk_update_block "{\"block_id\":\"$GYM\",\"title\":\"Gym, legs\",\"start\":\"8:00\"}" | field edit_id)
expect "a block the AI renamed reaches the Mac" "$(mac sync)" "Gym, legs | Lunch | Review"
expect "moving the start kept the length" "$(ai desk_get_days "{\"from\":\"$DAY\"}" | python3 -c 'import json,sys; print([b["start"]+"-"+b["end"] for b in json.load(sys.stdin)["days"][0]["blocks"] if b["title"]=="Gym, legs"][0])')" "08:00-09:00"

# Undo takes the rename back, on the Mac too.
ai desk_undo_edit "{\"edit_id\":\"$EDIT\"}" >/dev/null
expect "undo reaches the Mac" "$(mac sync)" "Gym | Lunch | Review"
if ai desk_undo_edit "{\"edit_id\":\"$EDIT\"}" >/dev/null 2>&1; then echo "FAIL  an edit was undone twice"; exit 1; fi
echo "ok    an edit cannot be undone twice"

# The other way: the Mac's edits are what the AI sees next.
mac rename "Lunch" "Lunch with Sam" >/dev/null
mac delete "Review" >/dev/null
expect "the Mac's edit and deletion reach the AI" "$(ai desk_get_days "{\"from\":\"$DAY\"}" | titles)" "Gym | Lunch with Sam"
LUNCH=$(ai desk_search '{"query":"lunch sam"}' | field results.0.id)
ai desk_delete_block "{\"block_id\":\"$LUNCH\"}" >/dev/null
expect "a block the AI deleted leaves the Mac" "$(mac sync)" "Gym"

# A routine: every Monday and Wednesday; skipping one day leaves the others.
ai desk_create_block "{\"date\":\"$DAY\",\"title\":\"Standup\",\"start\":\"9:00\",\"end\":\"9:30\",\"repeat_on\":[\"mon\",\"wed\"]}" >/dev/null
expect "a routine the AI added reaches the Mac" "$(mac sync)" "Gym | Standup"
STANDUP=$(ai desk_get_days "{\"from\":\"$DAY\"}" | python3 -c 'import json,sys; print([b["id"] for b in json.load(sys.stdin)["days"][0]["blocks"] if b["title"]=="Standup"][0])')
if ai desk_delete_block "{\"block_id\":\"$STANDUP\"}" >/dev/null 2>&1; then echo "FAIL  a routine was deleted without a scope"; exit 1; fi
echo "ok    a routine's block is not deleted without saying which days"
ai desk_delete_block "{\"block_id\":\"$STANDUP\",\"scope\":\"this\"}" >/dev/null
expect "skipping one day of a routine reaches the Mac" "$(mac sync)" "Gym"
expect "the routine is still there two days later" "$(ai desk_get_days '{"from":"2026-12-09"}' | titles)" "Standup"

# Notes, tasks, projects and the Every day list: written by the AI, merged and published
# again by the Mac, so they are in the Mac's own file afterwards.
ai desk_set_day "{\"date\":\"$DAY\",\"priorities\":[\"Ship the tool\"],\"add_to_brain_dump\":\"An idea from the AI\"}" >/dev/null
TASK=$(ai desk_add_task "{\"date\":\"$DAY\",\"text\":\"Call the bank\"}" | field task.id)
ai desk_update_task "{\"task_id\":\"$TASK\",\"done\":true}" >/dev/null
PROJECT=$(ai desk_create_project '{"title":"Launch","tasks":["Write the page","Pick a date"]}' | field id)
ai desk_update_project "{\"project_id\":\"$PROJECT\",\"add_to_notes\":\"Budget is fixed.\"}" >/dev/null
HABIT=$(ai desk_add_habit '{"text":"Stretch"}' | field id)
ai desk_set_week "{\"date\":\"$DAY\",\"intentions\":[\"Rest more\"],\"review\":{\"wins\":\"Shipped\",\"energy\":4}}" >/dev/null
mac sync >/dev/null
MACFILE=$(grep -l '"deviceName":"Mac"' "$T/folder"/*.desksync.json)
check() { python3 - "$MACFILE" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))["document"]
page = [p for p in d["pages"] if p["date"] == "2026-12-07"][0]
task = page["tasks"][0]
project = d["projects"][0]
week = d["weeks"][0]
print("|".join([page["priorities"][0], page["brainDump"], task["text"], str(task["isDone"]), project["title"], project["notes"],
                str(len(project["tasks"])), d["habits"][0]["text"], week["intentions"][0], week["review"]["answers"]["wins"],
                str(week["review"]["energy"])]))
PY
}
expect "the Mac's planner holds what the AI wrote" "$(check)" \
  "Ship the tool|An idea from the AI|Call the bank|True|Launch|Budget is fixed.|2|Stretch|Rest more|Shipped|4"
expect "the AI finds it all again" "$(ai desk_search '{"query":"budget"}' | field found)" "1"
expect "the Mac stays settled" "$(mac sync)" "Gym"
expect "one file per device" "$(ls "$T/folder" | grep -c desksync)" "2"

# Read-only: the edit tools are not there.
if build/desk-mcp --read-only call desk_add_task '{"text":"no"}' >/dev/null 2>&1; then echo "FAIL  read-only allowed an edit"; exit 1; fi
echo "ok    read-only refuses edits"

# The MCP handshake, as an AI client speaks it.
REPLY=$(printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"check","version":"1"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"desk_open_tasks","arguments":{}}}' \
  | build/desk-mcp | python3 -c 'import json,sys
r = [json.loads(l) for l in sys.stdin]
open_tasks = json.loads(r[2]["result"]["content"][0]["text"])["open_tasks"]
print(len(r), r[0]["result"]["serverInfo"]["name"], len(r[1]["result"]["tools"]), len(open_tasks), r[2]["result"]["isError"])')
expect "MCP: initialize, tools/list, tools/call" "$REPLY" "3 desk 29 2 False"

echo "All good."
