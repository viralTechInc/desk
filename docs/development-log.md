# Desk — development log

Notes kept while building Desk: decisions, how each feature works inside, and what was verified. Newest sections are at the bottom. For setup, see the README; for contributing, see CONTRIBUTING.md.

## Platform decision
Native macOS app: Swift 6 (strict concurrency), SwiftUI, SwiftData, macOS 14+ deployment target.
Environment check: Xcode 27.0 / Swift 6.4 / macOS 27.0 SDK / xcodegen 2.46 available → native path, no web fallback.
Project file is generated from `project.yml` with xcodegen (`xcodegen generate`; `Desk.xcodeproj` is gitignored).
References folder (`references/image.jpg`, `references/weekly-plan.pdf`) was **not present**; built from the written spec.

## Milestones (all done 2026-11-01)
- [x] Phase 0 — scaffold, build baseline
- [x] Phase 1 — domain models, SwiftData persistence, recurrence engine, undo transactions, backup format, seed data, unit tests
- [x] Phase 2 — Day screen: toolbar, serif date heading, 64/36 split (stacks under 900 pt), priorities, day + week brain dumps side by side (NSTextView), timeline
- [x] Phase 3 — Week screen: seven columns, drag-create / move across days / resize, overlap columns, scope prompt for routines, intentions row
- [x] Phase 4 — letter shortcuts + menus, context menus, settings, shortcut help, backup export/import, demo data (opt-in), app icon, Release build in `dist/`

## Partner sharing + TestFlight packaging — 2026-11-02
- `Desk/Sharing/`: a Desk publishes `<name>.desk.json` (backup document + installID + name) into a user-chosen
  folder (security-scoped bookmark, `files.bookmarks.app-scope` entitlement) ~1.5 s after each save, skipping
  writes when nothing changed; reads every other `.desk.json` on folder events (DispatchSource), activation and a
  20 s poll; newest file per installID wins; iCloud placeholders trigger `startDownloadingUbiquitousItem`.
- Partner page = `PartnerView` (Day/Week) using `TimelineGrid(partner:)` → read-only `DayColumn` (no gestures,
  `ReadOnlyBlockPopover`). Overlay on my schedule = partner occurrences mapped to `ExternalEvent` with
  `origin: .partner(name:note:)` (outlined, person icon, own popover text). Toolbar `DeskSwitcher`, ⇧⌘P.
- Scripted runs: `DESK_SHARE_FOLDER=<dir>` + `DESK_SHARE_NAME=<name>` use that folder directly with an isolated
  defaults suite (so two scratch instances get different installIDs and the real app's sharing prefs stay
  untouched); debug actions `partner`, `publish`, `reloadShare`. Launch instances one at a time — commands are
  broadcasts.
- TestFlight: hardened runtime on, `ITSAppUsesNonExemptEncryption=false`; `scripts/testflight.sh` (archive with
  automatic signing + App Store Connect API key, export with destination=upload, UTC-timestamp build number);
  `scripts/dist.sh` for the local ad-hoc build. Team ID / key live in git-ignored `.testflight.env`.
- Unexplained once: in one scripted run the own file came out as `change.desk.json` (display name "change" in the
  Settings text field) — not reproduced in two identical repeats.

## Unified inbox (Gmail) — 2026-11-08
- Fourth view mode `ViewMode.inbox` (⌘4, Go menu, switcher segment); `Desk/Views/Inbox/` =
  `InboxView` (heading with count/refresh, `MessageList` with search field + pinned open message,
  `MessageRow`, context menus, `FileIntoMenu`, setup state), `MessageReader` (`MessageDetail`,
  `MessageBodyView`, `HTMLMessageView` = WKWebView, JS off, non-persistent store, CSP blocks all
  but inline styles; remote images behind "Show Images"; links → browser), `FiledMailSection`
  (project page, above Notes, only when non-empty). `AppState.selectedMessageKey`, `showInbox`,
  `inboxStep` (J/K move the selection via `goPrevious/goNext`), `ViewMode.isDated`.
- `Desk/Mail/`: `MailModels` (MailAccount keyed by lowercased address, MessageKey = account+id,
  MailMessage, MailBody, GmailError, OAuthError with Workspace guidance), `GoogleOAuth` (PKCE S256,
  `prompt=consent access_type=offline`, scopes `openid email` + gmail.modify|readonly, email from
  the id_token, `LoopbackRedirectServer` = NWListener bound to 127.0.0.1:any, answers one GET with
  a "close this tab" page, ignores /favicon.ico; verified with a CLI harness + curl), refresh with
  `invalid_grant` → `GmailError.unauthorized`, revoke on disconnect), `KeychainTokenStore` (data-
  protection keychain, falls back to the classic keychain on errSecMissingEntitlement so the
  unsandboxed screenshot build works; service `ca.viraltech.desk.mail`; `MemoryTokenStore` for
  tests/fake), `GmailService` protocol + `GmailAPIClient` actor (bearer, one refresh per account at
  a time, retry on 401, backoff on 429/rateLimit, 404 on history → `historyExpired`, 403
  insufficientPermissions → `insufficientScope`), `MIMEParser` (bodies from the parts tree with
  charsets, RFC 2047 B/Q, entities, HTML→text) + `HTMLSanitizer`, `MailCache` (raw sqlite3,
  `Mail.sqlite` beside Desk.store, tables messages / messages_fts (fts5 unicode61
  remove_diacritics 2) / sync_state / filings / labels; the sqlite3 handle lives in a small
  @unchecked Sendable `Connection` so deinit can close it under Swift 6), `MailStore`
  (@Observable: accounts in UserDefaults `mail.accounts`, clientID in `mail.clientID`, secret in
  Keychain; `unreadQuery = "is:unread in:inbox"`; full sync = profile → list IDs → metadata for
  unknown IDs → drop what's no longer listed → store the pre-listing historyId; incremental =
  history.list, refetch touched IDs (skip never-seen ones that only lost labels), delete deleted;
  60 s poll while `NSApp.isActive` + on activation; `didOpen` marks read only with modify;
  filing is local-first then label `Desk/<title>` (parent "Desk" created first); read unfiled
  mail pruned after 30 days; `projectIDs` closure prunes filings of deleted projects).
- `FakeGmailService` (DEBUG, actor) mirrors the API incl. history + expiry; `demo()` seeds two
  accounts. `DESK_FAKE_MAIL=1` makes `AppModel` use it with `MemoryTokenStore` and a
  `ca.viraltech.desk.fake-mail` defaults suite (reset every launch) — screenshots and the owner's
  first look need no Google client. Debug actions: `inbox`, `syncMail`, `openMessage [n]`,
  `fileMessage [project]`, `previewAccounts`; `build/mail-shots.sh` is the screenshot script.
- Settings → Accounts (`AccountsSettingsView`): client ID (defaults) + secret (Keychain), "How to
  create one" disclosure, modify/readonly toggle (applies to accounts connected afterwards;
  "Upgrade Access" reconnects with `login_hint`), per-account rows with status/error, Disconnect
  with confirmation, connect errors incl. the admin_policy_enforced text.
- Entitlements: `network.client` (Gmail API, WKWebView images) and `network.server` (the loopback
  redirect listener needs it under App Sandbox). README's no-network promise reworded.
- Tests: `DeskTests/MailSyncTests.swift` — 22 tests (two suites) against the fake; the real
  OAuth/Gmail path can only be verified by the owner connecting an account (pending: they need to
  create the Google Cloud "Desktop app" client, set the consent screen to Testing with their
  addresses as test users, paste the ID/secret into Settings → Accounts). The
  owner's Google Workspace account may hit `admin_policy_enforced` (admin must trust the
  client ID). Deliberate choices: inbox-only query; modify scope is the default (the owner asked
  for "read it so it goes away"); HTML mail always on white paper, plain text follows the
  appearance; Gmail URLs use `/mail/u/<address>/#all/<threadId>`.

## Nested blocks, copy/paste, week carry-over, weekly review — 2026-11-08
- `OverlapLayout.layout` now takes containment out of the lane packing: `a` contains `b` when it
  spans it on both ends and is strictly longer. Items only compete for width when they overlap
  and neither contains the other; `LaidOutItem.depth` / `isContainer` drive the drawing
  (`horizontalFrame(of:inner:)` insets `nestInset` per level; `TimeBlockView(isContainer:)` paler
  fill + hairline). Equal spans stay side by side. Tests updated in `RecurrenceTests` /
  `CalendarIntegrationTests`.
- Copy/paste: `AppActions.copy/cut/paste/selectAll` replace the Edit menu's pasteboard group; a
  text control gets the standard command whenever it is first responder, or the key window isn't
  the planner window (Settings, popovers, sheets) — undo/redo now use the same rule. `copy(_:)`
  keeps a `BlockDraft` in `AppState.copiedBlock` (and a text line on the pasteboard);
  `pasteCopiedBlock()` lands on the selected day (Week view: same weekday of the week on screen),
  shifting past an identical block on that day; a routine's occurrence pastes as a one-off.
  `PlannerStore.createBlock(_:undoName:)`. Debug: `action select|copy|paste`.
- Week carry-over: `WeeklyPage.carriedFromKey` (+ `WeekRecord.carriedFrom`);
  `PlannerStore.carryOverWeek(into:)` moves open week tasks from every earlier week and copies
  the latest non-empty notes above the current text, once per week (marked), called from
  `RootLifecycle` beside `rollOverTasks`. `isBlank` keeps a page that only carries the marker.
  Debug: `action carryWeek`.
- Weekly review: `WeekReview` (answers by question id, energy 1–5, completedAt) stored as JSON in
  `WeeklyPage.reviewRaw` / `WeekRecord.review`; `PlannerStore.weekReview(for:)` /
  `setWeekReview(_:for:)` (bumps `revision` only when completion flips).
  `Desk/Views/Review/`: `WeeklyReviewModel` (reviewed vs planning week — the previous week during
  the first three days, else the current one; answers write-through; planning week's
  `WeekPageEditor` for intentions and must-do tasks; context building with free slots from
  `WeekPlanner.freeSlots`; transcript, add-suggestion → `createBlock(undoName: "Add Suggested
  Block")`) and `WeeklyReviewView` (three steps). Entry: Notebook ▸ Weekly Review… ⇧⌘R, "Review
  the week" in the Week heading, "Review the week →" nudge in the day's week-brain-dump header on
  the last two days of the week until completed. Debug: `action review [1|2|3|check]`.
- AI providers (`Desk/AI/`): `WeekAdvisor` protocol; `AppleWeekAdvisor` (FoundationModels,
  `@Generable` advice, compact 3.2K-char context, last six turns) and `ClaudeWeekAdvisor` over
  `ClaudeClient` (POST /v1/messages, `anthropic-version 2026-10-21`, JSON-in-text reply parsed
  by `parse`, model default `claude-opus-5-5`). `AppSettings.aiProvider` (default Apple),
  `claudeModel`, key in the keychain (`Keychain.swift`, account `claude-api-key`), Settings ▸ AI.
  New entitlement `com.apple.security.network.client`; README reworded (the check step is the
  only network use). Claude path verified only against request/response fixtures — no key here.

## Projects in folders — 2026-11-08
- Models `ProjectFolder` (id, name, sortOrder) and `Project` (id, folderID?, title, notes, tasksRaw, sortOrder)
  in `Models.swift`, flat like the rest (folder link by ID). New entities = lightweight migration of
  existing stores. `FolderRecord` / `ProjectRecord` in `Records.swift`; `BackupDocument.folders/projects`
  decode as empty when absent (custom `init(from:)` lives in an extension so the memberwise init stays).
- Store: `folderRecords()`, `projectRecords(in:)`, `projectEditor(for:)` / `projectEditors(in:)`,
  `createFolder/renameFolder/deleteFolder`, `createProject/moveProject/deleteProject` as snapshot
  transactions (`projectTransaction`, Snapshot gained folder/project parts). Restoring an existing
  project applies placement only (`applyPlacement`) so undoing a move never reverts typing; editors
  are pruned after undo/redo and bulk changes. Title/notes/tasks go through `ProjectEditor` with the
  debounced save. Deleting a folder moves its projects to the top level.
- UI: `ViewMode.projects` (⌘3, Go menu, third segment of the switcher); `Desk/Views/Projects/ProjectsView.swift`
  = sidebar (top-level projects, then folders with collapse state in `projects.collapsedFolders`,
  inline folder rename, context menus) + detail (serif title, folder menu, Tasks with `CappedTaskList`
  + `TaskSuggestionsButton`, Notes with `NotesEditor`). `PageHeader(showsNavigation:)` hides the
  arrows; the desk switcher is hidden in Projects since they are never shared (`SharingService`
  strips them from the published document). File menu: New Project ⇧⌘N, New Folder ⌥⌘N
  (`AppActions.newProject(in:)` picks the selected project's folder; `newFolder()` starts inline rename).
- Debug: `action projects|newProject|newFolder|deleteProject`, `folder <name>`,
  `project <title> [folder] [notes=…] [task=…]`.
- The scheme's test action now sets `DESK_SCRATCH_STORE=unit-tests`, so the unit-test host no longer
  opens the real planner store.

## Projects on the iPhone — 2026-12-10
- Third tab `AppTab.projects`; `AppTab` now carries `title` and `icon` (`TabIcon.asset` for the
  design's SVGs, `.symbol` for SF Symbols) and `FloatingTabBar` iterates `allCases`
  (width = 100 pt per tab + 10). New pages plug in as one case + one `RootScreen` branch.
- `DeskiOS/Views/Projects/`: `ProjectsScreen` (list ⇄ page, driven by `AppModel.openProjectID`;
  falls back to the list when the open project disappears after a sync) and `ProjectPage`
  (title, tasks, notes over `ProjectEditor`). Uses the shared store's project API unchanged;
  folder collapse state in `@AppStorage("projects.collapsedFolders")` like the Mac.
- `AppModel.openProject/closeProject/newProject(in:)`. `Checkbox` from `PlanPage` is now internal.
- Demo (`DESK_DEMO`) seeds one loose project and a "Home" folder with two.

## Task lists + pencil over elapsed time — 2026-11-03
- `TaskItem` (`Desk/Domain/TaskItem.swift`): id/text/isDone/doneAt. Stored as JSON in a new optional
  `tasksRaw` column on `DailyPage` and `WeeklyPage` (lightweight migration, like `brainDumpRaw`); records
  carry `tasks` with `decodeIfPresent` so older backups / partner files still load. `backupVersion` stays 1.
- `TaskListEditor` sits above the notes in both brain dumps (`BrainDumpPage`): check circle (accent fill,
  strikethrough when done), Return inserts a line below, Backspace on an empty line removes it, blank lines
  are pruned on focus change and on any other list edit, "Add a task…" line at the bottom, "n of m done"
  beside the section label. `CappedTaskList` sizes to content and scrolls past ~55 % of the column.
  Partner pages show a read-only `TaskListReader`.
- Elapsed time: `TimelineView(.everyMinute)` inside the grid; `ElapsedShade` draws a faint wash + diagonal
  pencil strokes (`PencilHatch`, deterministic wobble per column) over earlier days and today up to now;
  blocks/events that ended earlier are desaturated (`pencilledOut`). Off switch: footer icon bottom-right
  (`pencil.and.scribble` / `pencil.slash`), View menu, Settings ▸ Schedule; `AppSettings.shadeElapsed`.
- Debug: `task <text> [done] [week]`, `responder <path>`, `key delete`, `action toggleShade`; `type` now
  falls back to the main window when the scripted instance isn't key. Posted key events do NOT reach
  SwiftUI `onKeyPress`; Backspace-on-empty is covered by `testTaskListKeyboardFlow` (XCUITest).
- Screenshots now come from an unsandboxed build (`build/NoSandboxDD`, built with
  `CODE_SIGN_ENTITLEMENTS= CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=`): this shell
  cannot read or write the app's container, so PNGs go to a normal folder instead.

## Calendar integration (EventKit) — 2026-11-01, second request
- `Desk/Calendar/CalendarService.swift`: `EKEventStore`, `requestFullAccessToEvents()`, authorization states
  (not determined / denied / restricted / write-only / authorized), calendars grouped by `EKSource`, per-calendar
  enable/disable persisted in UserDefaults (`calendar.disabledIDs`; new calendars are on by default), observes
  `.EKEventStoreChanged`, app activation and `.NSSystemTimeZoneDidChange`. Read-only: never creates/edits/deletes.
- `ExternalEventSplitter` turns absolute start/end into per-day slices (multi-day, all-day, midnight end, DST);
  `ScheduleMerger` merges blocks + external events, filters by enabled calendars and computes the menu-bar
  "current / next three / remaining / countdown" with meetings winning over overlapping blocks.
- Timeline: `OverlapLayout` is generic over `TimelineItem`; `ScheduleEntry = .block | .external`. External events
  render dashed/outlined in the calendar colour with the calendar name, click → details popover + "Open in
  Calendar" (`ical://ekevent/<id>`), all-day events in a strip above the grid (Day and Week).
- Settings → Calendars tab (permission request, denied/restricted guidance with deep links to Privacy & Security and
  Internet Accounts, grouped checkboxes, Show/Hide all). Calendars menu: Choose Calendars…, Refresh (⌘R).
- Menu bar companion: `MenuBarExtra` (window style) fed by `ScheduleFeed` (refreshes on store/calendar changes and
  every 30 s): current item with time left, next items with countdown, Open Desk / Quit.
- Entitlement `com.apple.security.personal-information.calendars`; `NSCalendarsFullAccessUsageDescription`.
- Not verifiable by the agent: granting the macOS calendar permission is a user action, so rendering of real
  Google/iCloud events was not observed in a screenshot. Logic is covered by 11 new unit tests (42 total).

## Owner feedback applied
- "Need to see it without scrolling down": the timeline fits the visible hours (06:00–22:00) to the window height by default
  (`AppSettings.hourHeight == 0` = fit; 22 pt/hour floor before it scrolls). Fixed heights remain available in Settings.

## Decisions
- Dates are `LocalDate` (y/m/d, integer key `yyyymmdd`); times are minutes from midnight. Arithmetic anchors at noon → DST-safe (tests cross America/Toronto transitions).
- No SwiftData relationships; rules ↔ overrides linked by `ruleID`. Keeps undo snapshots, backups and queries trivial.
- Undo is snapshot-based per transaction on a store-owned `UndoManager` with explicit grouping (`groupsByEvent = false`).
  Restore updates models in place: SwiftData merges a delete + insert of the same unique ID within one transaction and the record vanishes (found via failing tests).
- Series edit policy: changed fields apply as absolutes to the rule; the anchor occurrence's override on those fields is cleared; other exceptions keep what they explicitly overrode; day moves rotate the weekday set; orphaned overrides are pruned; turning recurrence off converts to a single block on the edited date.
- Notebook text is written into model objects synchronously, disk save debounced 600 ms (immediate on navigation, view switch, deactivate, quit); blank pages are pruned so days are created lazily.
- Letter shortcuts use a local `NSEvent` monitor that bails out whenever the first responder is a text view/field editor; ⌘-equivalents live in the menus. Edit ▸ Undo/Redo is replaced so ⌘Z goes to the text view while typing and to block history otherwise.
- Grid/block gestures are single `DragGesture(minimumDistance: 0)` recognizers (≤ 4 pt = click) — avoids tap/drag competition.
- App Sandbox on, ad-hoc signed. Data in `~/Library/Containers/com.desk.planner/Data/Library/Application Support/Desk/Desk.store`.

## Dev tooling (DEBUG builds only)
- `DebugHooks` listens to a distributed notification; `scripts/desk-debug.swift` (compile to `build/desk-debug`) drives it:
  `screenshot <path>` (renders each visible window to PNG — the terminal has no screen-recording permission), `action demo|week|day|…`,
  `date yyyy-mm-dd`, `resize w h`, `appearance light|dark|system`. Paths must be inside the sandbox container
  (`~/Library/Containers/com.desk.planner/Data/tmp`).
- Env: `DESK_SCRATCH_STORE=<name>` (throwaway store in the container's tmp) or `DESK_STORE_PATH`; `DESK_WINDOW_SIZE=1440x900` pins the window.
- Hooks are installed only when `DESK_SCRATCH_STORE` or `DESK_DEBUG_HOOKS=1` is set. The notification is a broadcast, and on
  2026-11-02 an app run from Xcode against the real store answered a scripted `demo` command; the gate prevents a repeat.
  `action removeDemo` (and File → Remove Demo Data…) deletes exactly the seed records by content.
- `block <title> <startMinutes> <endMinutes>` creates a block on the selected date (used to reproduce short-block layouts).
- Short blocks: `OverlapLayout.visualHeight` gives slivers a 16 pt floor only when nothing follows in the same lane; otherwise
  they keep their true height and render a one-line micro label, so 12:00–12:15 never paints over a block at 12:15.
- Posted `NSEvent`s reach AppKit controls/SwiftUI buttons but NOT SwiftUI gestures; drags are tested with XCUITest's
  `click(forDuration:thenDragTo:)` (`press(forDuration:thenDragTo:)` does not drive SwiftUI drags on macOS).

## Test results (final run, 2026-11-01 22:50)
`xcodebuild -project Desk.xcodeproj -scheme Desk -destination 'platform=macOS' test`
- DeskTests: 42 tests in 5 suites — all passed (LocalDate/DeskCalendar, RecurrenceEngine, OverlapLayout, PlannerStore,
  External events & schedule merging).
- DeskUITests: 5 tests — all passed (drag-create → move → resize → undo×2; letter shortcuts vs. typing; notes/priorities survive
  rapid navigation and relaunch; block visible in Week and Day; weekly routine + "This Occurrence" scope prompt).
- Release build: `dist/Desk.app` (ad-hoc signed, `codesign --verify` ok), zipped as `dist/Desk.zip`.

Visual checks done from rendered screenshots: Day/Week at 1440×900 light and dark, block editor popover, 1100×720 week,
820×760 stacked day layout, shortcut help sheet.

## Known caveats
- Recurrence: weekly on chosen weekdays only; no end date in the UI (model supports it).
- Blocks cannot cross midnight.
- Ad-hoc signature → one-time right-click ▸ Open on first launch.
- The window remembers its last size (standard macOS behaviour); first launch defaults to 1440×900.
- Priority rows: Backspace-on-empty removal relies on SwiftUI `onKeyPress` on a focused TextField (macOS 14+); verified only by code review, not by UI test.

## Next action (if resuming)
Nothing blocking. Possible follow-ups: routine end dates in the editor, printing, a "stop repeating from this date" option.
