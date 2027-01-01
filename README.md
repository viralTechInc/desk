# Desk

A calm, private, notebook-first personal planner for Mac and iPhone. A weekly calendar to
organize life; a daily notebook to organize the mind.

![Desk on the Mac: the day's notebook page beside its schedule](docs/screenshots/mac-day.png)

![Desk on the Mac: the week, with intentions and time blocks](docs/screenshots/mac-week.png)

![Desk for iPhone: the Plan and Schedule halves of a day, the month, and dark mode](docs/screenshots/iphone.png)

**On the Mac**

- **Day** — the notebook page: TOP PRIORITIES, a freeform BRAIN DUMP, and the day's
  SCHEDULE side by side. The whole day (06:00–22:00 by default) fits on screen without scrolling.
- **Week** — seven columns of colour-coded time blocks, weekly routines, optional intentions.
- **Month** — every day's calendar events and blocks at a glance; click a day's number to open it.
- **To-dos** — one Kanban board (Backlog to Done) with the tasks of every project, today and
  this week; filter it to a folder, a project or a search.
- **Projects** — a page per thing you're working on: a title, a task list and freeform notes,
  kept in folders you create. No dates, no sharing; just a place to think about one thing.
- **Inbox** — the unread mail from every Gmail account you connect, in one list. Read it in
  Desk and it leaves the list; reply in Gmail; file a message into a project to keep it there.
- **Weekly review** — at the end of the week, look back (what went well, what didn't, what to
  drop), set up the next one (intentions, must-dos), then have the week checked: open time,
  what's missing, blocks to add with one click, and a conversation about it.
- **Voice** — press both ⌘ keys in any app, talk, and your words are pasted where you're typing.
  Record a meeting and Desk saves a transcript of you and the other people on the call. All
  speech is turned into text on this Mac.
- **Screen recap** — off until you turn it on. Desk notes which window is in front through the
  day and, in the evening, tells you where your time went and what could be automated. It stays
  on this Mac, with a pause button and a list of apps it never looks at.
- **Suggestions** — off until you turn it on. Desk looks over what you let it read through the day
  and asks about what you may have missed, one thing at a time. Yes does it, No drops it.

**On the iPhone** (a younger, smaller app; see [Desk for iPhone](#desk-for-iphone))

- **Day** — *Plan* (top priorities, what's up next, tasks and free writing) and *Schedule* (the
  day's hours; touch and hold, then drag, to block out time).
- **Month** — a dot per block; tap a day to open it.
- **Projects** — the Mac's projects and folders: a title, a task list and notes per project.
- **Your calendars** — the events from the calendars on your iPhone, outlined beside your blocks.
- **Partner view** — read the desk someone shares with you from their Mac.

**On both** — *Sync my devices* keeps one planner on your Mac and your iPhone through a folder
in your own iCloud Drive (see [The same planner on your Mac and iPhone](#the-same-planner-on-your-mac-and-iphone)).

Everything is stored on your own devices. No account, no telemetry. The network is used only for the
accounts you connect: the Gmail accounts under Settings → Accounts, and the weekly review's
check step when you point it at Claude with your own API key (Apple Intelligence on the Mac
is the default).

## Get it running

There are no downloads yet: you build Desk yourself with Xcode. You need a Mac with macOS 14 or
later and Xcode 16 or later (developed with Xcode 27). Neither app needs an Apple Developer
account to try.

**Mac app**

```bash
brew install xcodegen
```

```bash
xcodegen generate
```

```bash
open Desk.xcodeproj
```

Press ⌘R. The app is signed to run on the Mac that built it.

**iPhone app, in the Simulator**

```bash
open DeskiOS.xcodeproj
```

Pick an iPhone simulator and press ⌘R. No xcodegen needed.

**iPhone app, on your own iPhone**

Signing needs your Apple ID and a bundle identifier of your own:

```bash
cp Config/Local.example.xcconfig Config/Local.xcconfig
```

Open `Config/Local.xcconfig` and fill in your Team ID and a bundle identifier nobody else uses
(for example `com.yourname.desk`). The file is git-ignored. Then open `DeskiOS.xcodeproj`, plug
in the iPhone, choose it as the destination and press ⌘R. The first time, the iPhone asks you to
turn on Developer Mode (Settings → Privacy & Security). With a free Apple ID the app stops
opening after 7 days until you run it from Xcode again; with a paid developer account it lasts
a year.

**The assistant: bring your own model**

Desk ships with no keys and no server. Open the Assistant (Window → Assistant, ⇧⌘A on the Mac;
the Ask tab on the iPhone), tap the gear and add one of:

- **Claude** or **ChatGPT**: paste your own API key from console.anthropic.com or
  platform.openai.com. It is kept in the Keychain and sent only to that provider.
- **Ollama** on this Mac: `brew install ollama`, `ollama pull qwen3-vl`, then add Ollama with
  `http://localhost:11434/v1`. Nothing leaves your computer.
- **LM Studio** or any OpenAI-compatible server: give its base URL ending in `/v1`.
- **A model on another computer, over Tailscale** (for example, your iPhone using Ollama on
  your Mac): put both devices on [Tailscale](https://tailscale.com), start Ollama with
  `OLLAMA_HOST=0.0.0.0`, and use `http://<its 100.x address or MagicDNS name>:11434/v1`.

Details, the `desk-agent` command line and its keys (see `.env.example`):
[docs/harness.md](docs/harness.md).

## Platform

Native apps: **Swift 6 · SwiftUI · SwiftData**. The Mac app targets macOS 14 (Sonoma), the
iPhone app iOS 17. The Mac's Xcode project is generated from `project.yml` with
[xcodegen](https://github.com/yonaskolb/XcodeGen), so `Desk.xcodeproj` is not committed; the
iPhone's `DeskiOS.xcodeproj` is. Both read the team, bundle identifier and signing identity from
`Config/Signing.xcconfig`, which picks up your own `Config/Local.xcconfig` when there is one.

## Giving Desk to someone else (TestFlight)

This needs a paid Apple Developer account and your own team and bundle identifier in
`Config/Local.xcconfig`. In Xcode, Product → Archive, then Distribute App → TestFlight & App
Store. `scripts/testflight.sh` does the same for the Mac app from the
terminal. The tester installs the TestFlight app from the Mac App Store, accepts
the invitation and gets every new build automatically — no Gatekeeper warning, no zip files.
One-time setup (an App Store Connect app record for your bundle identifier, an App Store Connect
API key, and a git-ignored `.testflight.env` with the team ID and key) is described at the top
of the script. Each run gets a fresh build number from the UTC time, so uploads never collide.
`scripts/dist.sh` is the local equivalent: an ad-hoc signed build into `dist/`.

## Build from source

```bash
xcodegen generate
```

```bash
xcodebuild -project Desk.xcodeproj -scheme Desk -configuration Release -destination 'platform=macOS' -derivedDataPath build/ReleaseDD build
```

The app lands in `build/ReleaseDD/Build/Products/Release/Desk.app`. Or open `Desk.xcodeproj`
in Xcode and press ⌘R. Without a `Config/Local.xcconfig` the build is signed to run locally
(`CODE_SIGN_IDENTITY = -`); put your own team there if you want it signed with your team.

## Tests

```bash
xcodebuild -project Desk.xcodeproj -scheme Desk -destination 'platform=macOS' test
```

- `DeskTests` — 42 unit tests: date arithmetic across DST (America/Toronto) and year
  boundaries, weekly recurrence expansion, exceptions (cancel / change / move), series edits
  after exceptions, store transactions with undo/redo, overlap layout, backup round trip,
  external-event slicing (multi-day, all-day, midnight end, DST), calendar filtering, mixed
  overlap layout, and menu-bar current/next selection. Mail: 22 tests against an in-memory
  Gmail (unread listing across accounts, history catch-up, expired history, mark-read on
  open, read-only accounts, filing and labels, connect / disconnect, search, MIME and RFC 2047
  parsing, HTML sanitising, PKCE).
- Device sync: 25 tests. The merge engine alone (edits made on two devices at once, delete
  versus edit, the first merge of two different planners, clock skew, three devices, deletions
  forgotten after 180 days) and the whole path with two or three planners syncing through a
  temporary folder (first merge with its backup, a page being typed in, undo, a lost planner
  file, relaunch, partner files left alone).
- `scripts/sync-check.sh` — the same thing outside the test runner: two planner files on disk,
  each opened by its own process, and a plain temporary folder between them. It prints what
  each planner holds after every step. No app, no iCloud, nothing of yours is touched.
- `scripts/desk-mcp-check.sh` — the AI tool against a planner on disk through a temporary
  folder: it reads what the "Mac" wrote, its edits (blocks, a routine, notes, tasks, a project,
  the Every day list, a week review) reach the Mac's own store, an edit is undone, read-only
  refuses edits, and the MCP handshake answers. Nothing of yours is touched.
- `DeskUITests` — 5 interaction tests driven by real system events: drag-to-create, move,
  resize and undo; letter shortcuts never typing into notes; notes and priorities surviving
  rapid navigation and relaunch; a block created in one view showing in the other; weekly
  routines and the "this occurrence / entire routine" prompt. The app window appears briefly
  while they run; each test uses a throwaway store.

## Using Desk

| Key | Action |
|---|---|
| T / N | Today / Tomorrow |
| J / K | Previous / next day (or week / month in those views) |
| D / W / M | Day / Week / Month (Month is also ⇧⌘M) |
| ⌘1 / ⌘2 / ⌘3 / ⌘4 / ⌘5 | Day / Week / Projects / Inbox / Meetings (also in the sidebar; ⌃⌘S hides it) |
| ⌘7 / ⌘8 | To-dos: every list on one board / Memory |
| ⌘9 / ⌘0 | Screen recap / Suggestions |
| ⇧⌘N / ⌥⌘N | New project / new folder |
| ⌘C / ⌘V / ⌘X | Copy / paste / cut the selected block (text fields keep the usual meaning) |
| ⇧⌘R | Weekly review |
| ⌥⌘R | Check for new mail |
| B / P | Focus brain dump / first priority |
| A | Add a block |
| Esc | Close popover, deselect |
| ⌘Z / ⇧⌘Z | Undo / redo (text while typing, otherwise block changes) |
| ⇧⌘L | Switch light / dark (also the sun/moon button in the toolbar; View → Appearance for System) |
| ⇧⌘P | Switch between my desk and a partner's (View menu; also the "Mine / name" switch in the toolbar) |
| ? | Shortcut help |

Letter shortcuts only fire when you are not typing in a text field. The menu bar carries
⌘-equivalents for everything (Go, Notebook, File, Help menus).

- **Blocks**: drag on the grid to create, click to edit, drag to move (across days in Week),
  drag the bottom edge to resize, right-click for duplicate / copy / skip / delete. 15-minute
  snapping; exact times can be typed in the editor (`9`, `9:30`, `14h`, `9:30 pm` all work).
  Blocks that sit entirely inside a longer one (a call inside "Work") are drawn on top of it,
  slightly inset, and the longer block becomes a quiet band behind them; blocks that merely
  overlap still share the width side by side. ⌘C copies the selected block and ⌘V pastes it at
  the same time on the day you're looking at (in Week view, the same weekday of that week; in Month view, the highlighted day); a
  copy pasted onto its own day lands right after the original.
- **Routines**: in the block editor pick weekdays under Repeat. Editing a recurring block asks
  for a scope: *This occurrence* creates an exception; *Entire routine* changes the series.
  Series edits apply to every non-overridden occurrence; exceptions keep only the fields they
  explicitly changed. Moving a series to another day rotates its weekday pattern. Turning
  Repeat off converts the series into a single block on the edited day. Deleting a routine asks
  for confirmation; everything else is undoable.
- **Notebook**: priorities start as three numbered lines; Return on the last line adds one,
  Backspace on an empty line removes it. The brain dump is plain text with tabs, undo/redo,
  spell check and find (⌘F). Nothing is ever turned into a task or carried to another day.
  Beside it sits the **week brain dump**: one free page shared by every day of that week.
  When a new week starts, the week brain dump follows: unfinished week tasks move onto the new
  week's list (finished ones stay on the week they were done) and the previous week's notes
  are copied in above anything already written. This happens once per week, so clearing the
  text afterwards doesn't bring it back.
- **Weekly review (⇧⌘R, the "Review the week" button in Week view, or the nudge on the week
  brain dump on the last two days of the week)**: three steps in one sheet. *Looking back*
  shows the week's intentions and task count, asks for an energy rating and four questions
  (what went well, what didn't and why, what you learned, what to drop). *Looking ahead* edits
  next week's intentions and must-do tasks directly and asks what should get time on the
  calendar. *Check the week* has the AI look at next week's blocks, meetings and free slots
  against your answers: a short assessment, suggested blocks you can add with one click
  (undoable), and a conversation to discuss open spots. Answers are saved on the reviewed
  week's page. Early in a week the review looks back at the previous week; later it looks at
  the current one, and a link in the header switches.
  The Day page gives the notebook about two thirds of the width; the schedule takes the rest.
- **To-dos (⌘7)**: every project's tasks, today's list, this week's and the days ahead as cards
  in six columns: *Backlog*, *To do*, *Doing*, *Follow up*, *Waiting* and *Done*. The cards are
  the same tasks the other pages show, so a change on either side shows on both. Drag a card
  between columns, or tick it to finish it. Press + on a column to add; the line under the field
  says which list it goes to.
  **Click a card to open it** in a pop-up: notes, a due day (red once it's past), a flag, its project or list,
  the day or week it's planned for, and the email or meeting it came from. On the Day and Projects
  pages, the … on a row opens the same pop-up. Everything saves as you type; Esc or a click
  outside closes it.
  The header filters by project or folder, by date, sorts, and hides columns; it remembers all
  but the search. *Done* shows the last 7 days until you ask for older.
- **Planned for a day or a week**: a project's task can be planned without leaving its project.
  It shows with that day's or that week's tasks, on the Mac and the iPhone, and ticking it there
  finishes it in its project. One left open moves on to today, or to the new week.
- **To-dos from mail, chat and meetings**: *Make a To-do* on an email adds it to today, linked
  back to the email. In Chat, ask for to-dos in your own words; see "What it can reach" in
  [docs/harness.md](docs/harness.md). A meeting's page has **Find Action Items**, and a meeting
  with the copilot looks by itself when it ends. It only suggests: tick, reword, date and file
  the items, then *Add to To-dos*. Suggestions not added are gone when Desk quits.
- **Memory (⌘8)**: what Desk knows about you, by subject, with where each fact came from. Correct,
  move or forget any of it, or have a model suggest facts from your projects and meetings. Chat can
  look up the ones that fit a message; see "Memory" in [docs/harness.md](docs/harness.md).
- **Screen recap (⌘9)**: turn it on from its page or Settings → Screen. Every 10 seconds Desk notes
  the app and window in front; once a minute it takes a picture of that one window, reads the
  words in it on this Mac and throws the picture away. Time with no keyboard or mouse for five
  minutes isn't counted, unless a video or call is keeping the display on. At 18:00 (your choice)
  a model writes the recap: a summary and ideas to automate, each one click from your to-dos.
  By default that's Apple Intelligence or a local model. A cloud model is used only if you pick it
  in Settings, and is then sent the day's log: times, window titles and some of the words.
  - *Never look at*: password apps to start with, plus any you add. Their time is counted without
    saying which app it was. A browser window's title is kept only once Desk has read the window
    and seen no private badge. Reading can miss a badge, so pause it when it matters (page, footer or menu bar).
  - *Where it's kept*: `Screen Recap/`, beside the planner, one file per day. Never in backups,
    Time Machine, *Sync my devices* or a partner's file. Titles and words are forgotten after 14
    days (your choice); times and recaps stay until you delete them.
  - It needs Screen & System Audio Recording, like meetings, and works only while Desk is open.
- **Suggestions (⌘0)**: every 30 minutes between 8:00 and 21:00 (your choice) a model reads what you
  ticked and may suggest up to three things: a new to-do, an event, or a day for a to-do you have.
  The question shows above the footer of every page, in the menu bar, and in a notification when
  Desk is behind other windows, each with Yes and No. Nothing is done without a Yes, and a Yes can
  be undone for a few seconds. Checks where nothing changed don't ask the model. A No is remembered
  for 30 days (7 for planning a to-do), and questions you don't answer go away after two days.
  - *What it reads*: the next 7 days of your calendar, open to-dos, unread mail (sender, subject,
    first line), memories, and the written screen recap of today and yesterday. Untick any of them;
    *Show What It Read* shows the exact text of the last check.
  - *Who reads it*: Apple Intelligence or a local model. Apple's small model is only asked
    whether someone is waiting for an answer, one email at a time, and Desk words the to-do; Desk itself spots to-dos due within two days with no day set, and offers the
    recap's ideas. Other models read everything ticked. A cloud model is used only if you pick it
    on the page, and the recap is left out unless the same model is picked in Settings → Screen.
  - *Where it's kept*: `Suggestions/`, beside the planner. Never in backups, Time Machine, *Sync my
    devices* or a partner's file. A to-do or event you say Yes to is an ordinary one from then on.
- **Projects (⌘3)**: the sidebar lists top-level projects, then each folder with its projects.
  A project page has a title, a task list (same editor as the brain dump, including Find Tasks
  on Macs with Apple Intelligence) and notes. Right-click a project to move it to a folder or
  delete it; right-click a folder to add a project inside, rename or delete it (its projects
  move to the top level). Moving, deleting and renaming are undoable; a new project lands beside
  the one you're looking at. Folders remember whether they're collapsed. Projects are never
  pruned when empty and never included in a partner's shared file.
- **Inbox (⌘4)**: unread messages from every connected Gmail account, newest first, with a
  coloured dot per account (hover for the address). Click one to read it; with modify access
  that marks it read in Gmail and it leaves the list once you move on (J / K step through).
  *Reply in Gmail* and *Open in Gmail* open the thread in the right account in your browser.
  *File into Project* keeps the message on a project page (and adds a `Desk/<project>` label
  in Gmail); the project page shows a **Mail** section. The search field searches everything
  Desk has seen, including bodies you opened. Images from senders are hidden until you ask.
- **Demo data**: File → Load Demo Data… adds a sample week; File → Remove Demo Data… takes
  exactly those records out again and leaves anything you wrote or changed.
- **Settings (⌘,)**: appearance, hour height (fit to window / fixed), visible hours, first day of
  week, weekly intentions, data location, backup; **Accounts**: the Gmail accounts Desk reads
  (see Mail below); **AI**: Apple Intelligence on this Mac
  (default, nothing leaves the Mac) or Claude with your own API key (kept in the macOS keychain;
  the review's answers, next week's plan and the conversation are sent for each reply).

## Calendars from your Mac (Google, iCloud, Exchange…)

Desk reads the calendars already configured on your Mac through Apple's EventKit and shows
their events next to your blocks in Day, Week and the menu bar. Nothing is written back, no
Google Cloud project, no OAuth, no backend: the OS keeps the accounts in sync and Desk observes
the local calendar database.

Setup:

1. **System Settings → Internet Accounts** → add your Google (or iCloud/Exchange) account and
   turn on *Calendars* for it. Repeat for each account.
2. In Desk, open **Settings (⌘,) → Calendars** and click **Allow Calendar Access…**. macOS asks
   once; choose *Allow Full Access*. (Desk only reads events, but macOS 14's full-access level
   is what exposes event details to apps.)
3. Tick the calendars you want to see. Everything is on by default; new calendars appear
   automatically; selections are remembered on this Mac.

Behaviour:

- Events show in the calendar's own colour with a dashed outline so they read as "from
  outside"; click one for details and *Open in Calendar*. All-day events sit in a strip above
  the grid. Multi-day events are sliced per day. Events without a title (private/busy-only
  calendars) show as "Busy".
- Events with a video call show a camera icon. Desk finds Google Meet, Zoom, Microsoft Teams,
  Webex and FaceTime links in the event's URL, location or description (this is what Google
  syncs for Meet). The popover gets a *Join Google Meet* button and a copyable link, and the
  menu bar rows get a *Join* button.
- Changes made in Calendar, on your phone or on the web appear while Desk is running (EventKit
  change notifications, plus a refresh whenever Desk becomes active or you navigate). Removing
  an account in System Settings removes its events.
- The **menu bar** item shows what's happening now and how long is left, or the next item with a
  countdown (within two hours). Its popover lists the current item and the next three. When a
  meeting overlaps a Desk work block, the meeting is shown first; the block is untouched.
- If access was declined, Settings → Calendars explains and links to *Privacy & Security →
  Calendars*. If there are no calendars, it links to *Internet Accounts*.

Note for builds from source: the app is ad-hoc signed, so macOS treats each rebuild as a new
app for privacy purposes and may ask for calendar access again.

## Mail: every Gmail inbox in one list

Desk talks to the Gmail API directly for the accounts you connect — macOS has no mail
permission to piggyback on the way it has for calendars. Google requires an OAuth client
that belongs to you, so there is a one-time setup; nothing about it is in this repository.

Setup (once):

1. In [Google Cloud Console](https://console.cloud.google.com/apis/credentials) create a
   project and enable the **Gmail API** (APIs & Services → Library).
2. **OAuth consent screen**: user type *External*, app name "Desk", your email as contact.
   Under *Audience* keep the app in **Testing** and add every address you will connect as a
   **Test user**. Gmail scopes are "restricted", and Testing mode is what lets your own
   accounts use the app without Google's verification review (up to 100 test users).
3. **Credentials → Create credentials → OAuth client ID**, application type **Desktop app**.
   Paste the client ID and secret into **Settings (⌘,) → Accounts**. Desk keeps the ID in its
   preferences and the secret in the Keychain.
4. Choose the access level, then **Connect Google Account…**. Your browser shows Google's
   sign-in; Desk listens on a one-shot `127.0.0.1` port for the redirect (PKCE, so the code is
   useless to anyone else) and never sees your password. Repeat for each account.

Access levels: *Let Desk mark messages read and add labels* (scope `gmail.modify`, the
default) makes reading in Desk mark the message read in Gmail, and filing add a label. Off,
Desk asks for `gmail.readonly` only: it reads, and a message leaves the list once it is read
in Gmail or on your phone. Desk never sends, deletes or moves mail either way.

Behaviour:

- The list is `is:unread in:inbox` per account (newsletters that skip the inbox stay out).
  A full listing happens on connect; afterwards Desk replays Gmail's history log every minute
  while it is the active app, and on activation. If the log has expired (about a week away),
  it lists again.
- Opening a message fetches its body once and keeps it. HTML mail is shown in a web view with
  JavaScript off and a Content-Security-Policy that blocks everything but inline styles;
  remote images load only after *Show Images*. Links open in your browser.
- Filing stores the link locally first (the message and the project), then labels the message
  `Desk/<project title>` when the account allows it. Removing it from the project removes the
  label too. Filed mail is kept even after it is read; other read mail is forgotten after 30 days.
- Each account's refresh token lives in the login Keychain under `ca.viraltech.desk.mail`.
  *Disconnect* revokes the grant with Google, deletes the token and every cached message and
  filing for that account.
- Google Workspace accounts: if the sign-in ends with *admin_policy_enforced*, the Workspace
  admin must allow this client ID (Admin console → Security → Access and data control → API
  controls → Manage third-party app access → mark it Trusted). Settings shows this message.
- Outlook and iCloud accounts are not supported yet; the list is one message per row (no
  threading); replying and attachments happen in Gmail.

Developers: run the app with `DESK_FAKE_MAIL=1` (and a scratch store) to get two sample
accounts from an in-memory Gmail, no Google client needed. `DESK_NO_KEYCHAIN=1` keeps a
throwaway copy (screenshots, scripts) from reading the Claude key in your login keychain.

## Voice: talk to Claude, transcribe meetings

Needs macOS 26 or later (Apple's on-device speech model). Nothing leaves the Mac. Meeting
audio is kept on the Mac (Settings → Voice → Keep the audio) so a meeting can be transcribed
again; it's never synced, shared or put in backups.

- **Dictation**: while Desk is open, press **both ⌘ keys together** in any app, talk, and press
  them again (or hold them, talk, and let go). A strip at the bottom of the screen shows the
  words as you speak; when you stop they're pasted into the text box you were typing in. Esc
  cancels. Settings → Voice can switch the keys to ⌃⌥D, or send the words to the Claude app
  instead. The footer's mic button always sends to Claude. Desk needs Accessibility permission
  (System Settings → Privacy & Security → Accessibility) to notice both ⌘ keys in other apps
  and to press ⌘V for you; without it the text waits on the clipboard.
- **Meetings**: press **Record & transcribe** in a meeting's popover on the timeline, the footer's
  record button, or Notebook ▸ Record Meeting (⌥⇧⌘R). Your microphone is transcribed as "Me" and the Mac's
  audio (Zoom, Meet, Teams…) as "Them". macOS asks once for Screen & System Audio Recording.
  Wear headphones, or your mic hears the call too and lines show up twice. Stop and the transcript
  is saved on that calendar event (or as an ad-hoc meeting). Find them all on the **Meetings**
  page (sidebar, or ⌘5), where you can copy one or send it to Claude. Transcripts are in your
  backups but never in the partner share.
- **Language**: each meeting's language is picked in the New meeting sheet (English or French,
  US/Canada/France), and the AI copilot writes its notes in that language. Dictation's language
  is in Settings → Voice. It's one language at a time, and macOS downloads the speech model the
  first time.
- **Transcribe again**: on the Meetings page, **Transcribe Again** runs a meeting's kept audio
  through the speech model in the language you pick and replaces the transcript (handy when a
  meeting was recorded in the wrong language). If the copilot had written notes, it writes new
  ones from the new transcript and keeps the old ones below.
- **After you turn on Screen & System Audio Recording, reopen Desk**: macOS only applies that
  switch when Desk starts, so the copy that's already open keeps recording your side only.
  Settings → Voice shows whether this copy may record the Mac's audio, with Open Settings and
  Reopen Desk buttons.
- **If recording says Desk isn't allowed while the switch in System Settings is on**: macOS
  ties each permission to one signed copy of an app. A rebuild from source, or a second copy
  of Desk signed differently (one from Xcode and one from TestFlight, say), no longer matches
  the permission the switch shows. Keep one copy of Desk, quit it, forget the old answers and
  let macOS ask again:

  ```sh
  tccutil reset ScreenCapture ca.viraltech.desk
  tccutil reset Microphone ca.viraltech.desk
  ```

  (Use your own bundle identifier if you changed it in `Config/Local.xcconfig`.)

## Sharing your desk with a partner

Two Desks can see each other through a folder both Macs can reach — typically a folder in iCloud
Drive that one of you shares with the other's Apple ID (Finder → right‑click → Share →
Collaborate), but any Dropbox / Google Drive folder works the same way. There is no server and
no account: the folder's own sync moves two small files.

1. **Settings (⌘,) → Sharing → Choose Shared Folder…** and pick that folder; set *My name*.
2. Your partner does the same in their Desk, choosing the same folder.
3. A **Mine / <name>** switch appears in the toolbar (⇧⌘P). Their desk opens exactly as they
   see it: priorities, day and week brain dumps, routines, blocks and — unless they turned
   *Share my calendar events* off — the events on their Mac's calendars, in Day or Week view,
   all read-only. The line under the date says how fresh the copy is.
4. On your own schedule their blocks and calendar events appear **outlined**, like calendar
   events, so you can see when they're busy. Click one for its details. Turn this off under
   Settings → Sharing if you'd rather only switch over.

Each Desk writes one file, `<name>.desk.json` (the same content as a backup, plus a few weeks
of calendar events around today), a moment after every change and only when something changed; it reads the others' files whenever the folder
changes, on activation, and every 20 seconds. A Desk never writes another Desk's file, so
nothing you do can alter your partner's planner. *Stop Sharing* removes your file. Expect a
few seconds to a minute of delay (iCloud Drive's), longer if a Mac is asleep.

## The same planner on your Mac and iPhone

*Sync my devices* keeps your own planner the same on every device you turn it on for. Like
partner sharing it goes through a folder, with no server and no account, but it works both
ways: what you change on one device changes on the others.

1. In Finder, make a folder in iCloud Drive that only you can see, for example *Desk Sync*.
   Don't use the folder you share with a partner: the sync files hold everything, projects
   included.
2. On the Mac: **Settings (⌘,) → Sharing → Sync my devices → Choose Sync Folder…**
3. On the iPhone: tap the + beside your avatar (if a partner's avatar is there instead, touch
   and hold the avatars and choose *Sharing…*), then **Sync my devices → Choose Sync Folder…**
   and pick the same folder in Files.
4. The second device shows what is already in the folder and asks before merging. It then saves
   a backup of its own planner and merges: blocks, routines, notes, tasks and projects from
   both are kept. Nothing is replaced on first sync.

What to expect:

- **What syncs:** day pages (priorities, brain dump, tasks), weeks (intentions, brain dump,
  tasks, the review's answers), blocks, routines and their exceptions, projects and folders.
  **What doesn't:** meeting transcripts, mail, calendar events, settings and the partner
  folder. Those stay on the device they are on.
- **The latest change wins,** piece by piece: a block, a routine, a task, a page's priorities
  and its brain dump are each decided on their own, so checking a task on the phone never
  undoes what you typed on the Mac. A change made after a device has seen the other's always
  wins, whatever the two clocks say. Only for changes made on two devices that had not yet
  seen each other do the clocks decide, so a badly wrong clock can pick the older one. For free
  text and priority lines edited on both sides, Desk keeps both rather than choose (you may
  have to delete a duplicate line).
- **Deleting is deleting everywhere,** unless the other device changed that same thing later,
  in which case it stays. Deletions are remembered for 180 days; a device that was away longer
  than that can bring old things back.
- **Importing a backup** on the Mac while sync is on replaces the planner on every device.
- **The iPhone syncs while Desk is open** (and once more as you leave it). It does not sync in
  the background, so open it to pick up what the Mac changed. Expect iCloud Drive's own
  delay: a few seconds to a minute or more.
- **Backups:** before the first merge with a device, and before any merge that would remove
  more than 20 things, Desk saves a full backup (the *Export Backup* format) beside the
  planner in `Sync Backups/` (the last 10 are kept) and puts a copy in the sync folder's
  `Backups/`, which is where you reach the iPhone's. *File → Import Backup…* on the Mac
  restores one. If the backup can't be written, the merge does not happen.
- **Stop Syncing** removes that device's file from the folder. Every planner stays as it is,
  and they drift apart from then on.

How it works: each device writes one file, `sync-<device id>.desksync.json`, and never touches
another device's. The file holds the planner plus a stamp for every piece (when it last
changed, on which device, and that device's change counter) and what the device has seen of
the others; deleted pieces keep their stamp. Reading the other files, a device takes whatever
is newer than what it has seen, applies it to its planner, and rewrites its own file. Partner
files end in `.desk.json` and sync files in `.desksync.json`: neither feature reads the other's.
The engine is `Desk/Persistence/SyncEngine.swift` (pure values) and the folder work is
`DeviceSync.swift`, both compiled into the Mac and the iPhone app.

This is new. It is covered by unit tests and a scripted run through a local folder; see
[Known limitations](#known-limitations) for what has not been proven yet.

## Importing your life: Claude, ChatGPT, notes and pictures

In Projects, the **Import** button (the arrow above the sidebar) brings in:

- your **Claude** export (Settings → Privacy → Export data): every conversation, your Claude
  projects with their instructions and documents, and what Claude remembers about you;
- your **ChatGPT** export (Settings → Data controls → Export data): every conversation (the
  branch you were looking at, not the edits you abandoned), your custom instructions, and the
  pictures you uploaded;
- folders of **notes** (.md, .txt, .html) and **pictures**.

Choose the .zip each company emails you as it is, or any folder. Desk then removes duplicates
(the same chat in two exports, the same note twice, texts that differ by a sentence), condenses
each item (a title, a short summary, the points worth keeping, what it says about you), writes
an **About me** page from every memory and fact it found, and sorts everything into folders of
projects (a folder per area of your life, a page per topic, each page a dated digest). You see
the folders before anything is added; **Add to Projects** is one undoable step, and pages that
already exist get the new notes at the bottom. Importing the same export again adds only what is
new or changed.

With a Claude key in Settings → AI, Claude writes the summaries and picks the folders, and your
conversations are sent to Anthropic to do it. Without one, everything happens on the Mac: key
sentences are picked out of the text and folders follow where things came from and their most
common words. Pictures are copied into Desk's own Imported folder (Application Support).

## Letting an AI assistant use your planner

`desk-mcp` is a small command-line tool that gives an AI assistant (Claude, or any client
that speaks [MCP](https://modelcontextprotocol.io)) your planner: every day and week you ever
wrote, your projects, routines and the Every day list, to read, search and edit. It needs
*Sync my devices* turned on, because that folder is how it reaches the planner. It never opens
Desk's own database, so Desk can be open or closed.

```bash
scripts/desk-mcp.sh install
```

```bash
desk-mcp setup "$HOME/Library/Mobile Documents/com~apple~CloudDocs/<your sync folder>"
```

Then add it to your assistant as a local MCP server whose command is `desk-mcp` (the full
path is `~/.local/bin/desk-mcp`). In Claude Code:

```bash
claude mcp add desk --scope user -- ~/.local/bin/desk-mcp
```

In the Claude desktop app, add `"desk": {"command": "/Users/<you>/.local/bin/desk-mcp"}` under
`mcpServers` in its config file. `skills/desk/` is a skill that teaches an assistant what the
planner holds and the rules to follow (add rather than replace, ask before deleting); copy the
folder into `~/.claude/skills/` to use it everywhere.

- **Reading writes nothing.** Until its first edit the tool leaves no file in the sync folder.
- **An edit is one more device's write.** The tool keeps a file of its own in the folder, and
  your Mac and iPhone merge it like each other's. In Settings → Sharing → Sync my devices it appears as "Desk AI".
  The first time Desk merges it, Desk saves a backup, as it does for any new device.
- **Every edit can be undone.** The tool logs what each edit changed; `desk_edit_log` lists
  them and `desk_undo_edit` takes one back. The log is in `~/Library/Application Support/desk-mcp/`.
- **Look but don't touch:** `desk-mcp --read-only` leaves the edit tools out.
- Without MCP, the same tools run from a shell: `desk-mcp tools`, `desk-mcp call desk_overview`.

Not reachable this way: calendar events and mail (they are not planner data) and meeting
transcripts (they never leave the device that recorded them). The code is in `DeskMCP/`; it
compiles the apps' own `SyncEngine` and records, so it merges exactly as they do.

## The assistant: Claude, ChatGPT or a local model, working on your data

`Desk/Harness/` is a model harness shared by the Mac app, the iPhone app and the `desk-agent`
command line: one `ModelProvider` interface with Claude (`claude-opus-5-5` by default), OpenAI
and any OpenAI-compatible server (Ollama, LM Studio, llama.cpp), and an agent loop whose tools
make folders, write and sort notes, look at images, keep and look up facts about you (the
Memory page), and file things into Projects. Deleting asks first and only moves to a
trash folder. See [docs/harness.md](docs/harness.md).

## Desk for iPhone

`DeskiOS.xcodeproj` is a separate iPhone app (iOS 17+, light and dark) beside the Mac one: open it
in Xcode, pick an iPhone simulator and press ⌘R. It needs no xcodegen; the project lists folders,
not files, so new files under `DeskiOS/` are picked up on their own. To run it on a real iPhone,
see [Get it running](#get-it-running).

- **Day** has two halves: *Plan* (top priorities, what's up next, the brain dump's tasks and free
  writing) and *Schedule* (the day's hours; touch and hold the grid, then drag, to block out time,
  or use the + button; tap a block to edit it). **Month** shows a dot per block and opens a day.
- **Projects** lists top-level projects, then each folder with its projects (tap a folder's name
  to fold it). Tap a project for its page: title, tasks and notes, all editable. The + at the top
  makes a project or a folder; the + on a folder makes a project inside it. Touch and hold a
  project to move it to another folder or delete it, and a folder to rename or delete it
  (its projects move to the top of the list). With *Sync my devices* on these are the same
  projects as on the Mac. They are never shown to a partner.
- **Adding a page to the iPhone app**: one more case in `AppTab` (`DeskiOS/App/AppModel.swift`)
  with its title and icon, and its screen in the `switch` in `RootScreen`. The tab bar lists
  every case and widens to fit.
- **Calendars**: on *Schedule*, tap **Show my calendar here** and allow full access (Desk only
  reads). Events from the calendars set up on the iPhone then appear outlined in the day's hours
  and in *Up next*, all-day events sit on a line above the hours, and Month shows a ring per
  event. Tap an event for its details, *Join* (when it has a call link) and *Open in Calendar*.
  **Calendars ›** on that line (or touch and hold the avatars → *Calendars…*) chooses which
  calendars show. To add a Google, Outlook or other account, use the iPhone's Settings app →
  Apps → Calendar → Calendar Accounts. The choice of calendars is kept per device.
- The planner's rules and storage are the Mac app's own files, compiled into the iPhone target as
  they are: `Desk/Domain`, `Desk/Persistence` and `Desk/Calendar` (`CalendarService` picks AppKit or
  UIKit where the two differ). A Mac-only API added to one of those folders breaks the iPhone build.
- The iPhone keeps its own planner on the phone. With *Sync my devices* on (the + beside your
  avatar, or touch and hold the avatars once a partner is connected) it is the same planner as the Mac's, merged through a folder in your iCloud Drive
  while Desk is open; see [The same planner on your Mac and iPhone](#the-same-planner-on-your-mac-and-iphone).
  Without it, nothing leaves the phone.
- It can also *read* the desks in a shared folder (the second avatar, or the + beside yours):
  the same `<name>.desk.json` files the Macs write. It never writes to a partner's folder.
- To see a shared desk: on the Mac, Settings → Sharing, choose a folder in iCloud Drive. On the
  iPhone, tap the + beside your avatar, *Choose Shared Folder…*, and pick the same folder in Files.
- The phone's planner lives in the app on that phone (it is part of the iPhone's own iCloud
  or computer backup). There is no export on the iPhone yet; deleting the app deletes its copy,
  and only a Mac you sync with still has the planner.
- Colours are the design file's variables under the same names in `DeskiOS/Resources/Assets.xcassets`
  (dark values from the design, light values from the Mac's light theme).
- To see the design's sample day, turn on `DESK_DEMO` (and `DESK_DEMO_TIME`) in the scheme's Run
  arguments: a throwaway in-memory planner with a sample partner; the real planner is not opened,
  and sync is off.
- `swift scripts/make-icon-ios.swift DeskiOS/Resources/Assets.xcassets/AppIcon.appiconset` redraws the icon.

## Architecture

```
Desk/
  App/         DeskApp (scene + wiring), AppState (navigation/selection), AppActions (commands,
               file dialogs, scope prompts), AppSettings, DeskCommands (menus), ShortcutMonitor
               (letter keys via a local NSEvent monitor), DebugHooks (DEBUG-only remote control)
  Domain/      LocalDate + DeskCalendar (calendar/time-zone policy), WeekdaySet, BlockCategory,
               EventOccurrence/BlockDraft, RecurrenceEngine (pure expansion of rules + overrides),
               TimelineGeometry + OverlapLayout (shared by Day and Week; containment-aware),
               TaskItem, WeekReview (end-of-week answers)
  AI/          TaskExtractor (on-device task finding), WeekPlan (what the advisor sees, free-slot
               maths, suggestion checking, the WeekAdvisor protocol), AppleWeekAdvisor
               (FoundationModels), ClaudeWeekAdvisor + ClaudeClient (Messages API over URLSession),
               Keychain
  Persistence/ SwiftData models (DailyPage, WeeklyPage, TimeBlock, RecurrenceRule,
               OccurrenceOverride, ProjectFolder, Project), Records (Codable mirrors used for undo
               snapshots and backups),
               PlannerStore (all reads/writes; transactional mutations with snapshot undo;
               debounced notebook saves), SeedData (opt-in demo content), SyncEngine (the
               planner as stamped pieces; merge, deletions, pruning; no I/O), DeviceSync
               (Sync my devices: folder bookmark, coordinated reads and writes, backups,
               applying a merge to the store)
  Calendar/    CalendarService (EventKit, read-only; permissions, calendar list, enabled set,
               change observation), ExternalEvent + ExternalEventSplitter (per-day slices),
               ScheduleEntry (block | external), ScheduleMerger (pure merge + "now/next" logic)
  Sharing/     SharedDeskFile (own file format = backup + identity), PartnerDesk (read-only
               snapshot: pages, weeks, occurrences via RecurrenceEngine, overlay events),
               SharingService (security-scoped folder bookmark, debounced publish, folder
               watcher + poll, partner discovery)
  Mail/        MailModels (accounts, messages, errors), GoogleOAuth (PKCE + loopback redirect
               server), KeychainTokenStore, GmailService (API resources + live client with
               token refresh) and FakeGmailService (DEBUG, in-memory Gmail for tests and
               screenshots), MIMEParser + HTMLSanitizer, MailCache (SQLite + FTS5, Mail.sqlite),
               MailStore (accounts, sync, polling, filing; what the views observe)
  Screen/      the screen recap: ScreenRecorder (the clock, pausing, when to write; what the views
               observe), ScreenEyes (front window, ScreenCaptureKit + Vision), ScreenDay (glances
               into stretches of time), ScreenPrivacy, ScreenStats, ScreenRecapWriter (what the
               model is sent and how its answer is read), ScreenArchive (files)
  Nudges/      Suggestions: NudgeCenter (when to check, which model, the answers; what the views
               observe), NudgeDesk (writes the desk out for a model, does what a Yes says),
               NudgeWriter (the prompt and reading the answer), Nudge (the three things a Yes can
               do, the rules for turning suggestions away, the file)
  Views/       RootView + toolbar, Day (DayView, NotebookPanel, PlainTextView), Week,
               Board (BoardView: the To-dos Kanban; its rules are in Domain/TaskBoard),
               Projects (ProjectsView: sidebar of folders + project page),
               Inbox (InboxView: unread list + MessageReader with a locked-down WKWebView;
               FiledMailSection on project pages),
               Review (WeeklyReviewView + WeeklyReviewModel: the three-step sheet),
               Timeline (TimelineGrid, TimeBlockView, ExternalEventView, AllDayStrip),
               Partner (read-only PartnerDayView / PartnerWeekView, NotesReader),
               Editor (BlockEditorView), Settings (General, Calendars, Sharing, Accounts), Help, MenuBar
DeskTests/     unit tests          DeskUITests/   XCUITest interaction tests
scripts/       make-icon.swift, desk-debug.swift (drives DEBUG builds for screenshots), shot.swift
```

Key decisions:

- Dates are `LocalDate` (year/month/day, stored as `yyyymmdd`), times are minutes from
  midnight. Day arithmetic anchors at noon so DST never skips or doubles a day.
- Recurring occurrences are never stored; `RecurrenceEngine` expands rules + overrides for the
  queried date window on demand. Day and Week read the same source.
- Block/rule mutations are transactions: a snapshot of the affected records is captured before
  and after and registered with a store-owned `UndoManager`. Text views keep their own undo
  stacks so ⌘Z while typing only affects typing.
- Notebook text is written to the model synchronously and saved to disk after a 600 ms
  debounce (and immediately on navigation, view switch, deactivation and quit). Blank pages are
  pruned, so days are created lazily.
- Projects follow the same split: title, notes and tasks write through a `ProjectEditor` with the
  debounced save; where a project sits (folder, order, existence) changes through undoable store
  transactions, and an undo restores placement only, never typing done since.

## Where your data lives

SwiftData store (SQLite) inside the app's sandbox container:

```
~/Library/Containers/ca.viraltech.desk/Data/Library/Application Support/Desk/Desk.store
```

Next to it, `Mail.sqlite` is the mail cache (unread headers, bodies you opened, filings and the
search index). It is not part of backups: Gmail remains the source, and Desk rebuilds it on
the next sync. Settings → Data → *Reveal in Finder* opens the folder. Preferences are in the container's
`UserDefaults`. Back up with **File → Export Backup…** (⇧⌘E): a single human-readable JSON
file with every page, block, routine, exception, project and folder. **File → Import Backup…** previews the
file's contents and asks for confirmation before replacing the current data. Time Machine also
covers the container. With *Sync my devices* on, the same folder also holds
`Desk.sync-state.json` (what this device has seen of the others) and `Sync Backups/`.

## Known limitations

- The iPhone app is new: Day and Month only (no Week, Projects, Inbox, weekly review or voice).
  Projects and weeks sync to it but have no screen there yet. It shows calendar events but does
  not yet share them with a partner the way the Mac does.
- *Sync my devices* is new and has only been proven by unit tests and a scripted run through a
  local folder. It has not yet been run between a real Mac and a real iPhone over iCloud Drive:
  how quickly iCloud delivers the files, files that are not downloaded yet, the iPhone keeping
  write access to the folder across launches, and the sync as the app leaves the screen are
  written for but untested there. Export a backup on the Mac before turning it on.
- Sync is a merge of whole pieces, not live co-editing: the same block changed on two devices
  before they saw each other keeps one version, text typed on both keeps both, and the iPhone
  only syncs while Desk is open. Meeting transcripts, mail and settings do not sync.
- Recurrence is weekly-on-selected-weekdays only (no monthly/yearly/interval rules); routines
  have no end date in the UI.
- Blocks live within one day (no overnight blocks); the timeline shows 00:00–24:00 at most.
- Calendar events are read-only; no printing. A partner sees your desk only as a read-only copy
  through a shared folder (see Sharing) — two people can't edit the same desk.
- Mail is Gmail only (Outlook / iCloud would need their own connectors); one row per message,
  no threads; replying and attachments happen in Gmail; nothing is sent from Desk.
- The weekly review's conversation is not saved; only the answers are. The on-device model
  reads a compact version of the week (a few thousand characters), Claude the full one.
- `dist/` builds are ad-hoc signed: Gatekeeper requires a one-time right-click → Open. TestFlight
  builds (scripts/testflight.sh) are signed with your team and open normally.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for setup and what
to check before a pull request, and [SECURITY.md](SECURITY.md) to report a security problem
privately. Notes on how each feature was built are in
[docs/development-log.md](docs/development-log.md).

## License

MIT. See [LICENSE](LICENSE).
