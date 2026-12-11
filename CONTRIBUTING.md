# Contributing to Desk

Thanks for helping. Desk is a small, native, private planner, and contributions that keep it
that way are very welcome: bug fixes, polish, accessibility, tests, docs, new model providers.

## Set up

1. Follow [Get it running](README.md#get-it-running). You need macOS 14+, Xcode 16+ and
   `brew install xcodegen`. No Apple Developer account is needed for the Mac app or the
   iPhone Simulator.
2. To run on your own iPhone or sign with your own team, copy `Config/Local.example.xcconfig` to
   `Config/Local.xcconfig` and fill in your Team ID and bundle identifier. That file is
   git-ignored: never commit a team ID, bundle ID or key of your own.
3. To try the assistant, add a model in the Assistant's settings (⇧⌘A on the Mac): a Claude or
   OpenAI key of your own, or a local model through Ollama or LM Studio. See
   [docs/harness.md](docs/harness.md).

`project.yml` generates `Desk.xcodeproj` (not committed). `DeskiOS.xcodeproj` is committed and
uses folder-synced groups, so new files in `DeskiOS/`, `Desk/Domain`, `Desk/Persistence` and
`Desk/Calendar` are picked up automatically.

## Before you open a pull request

- Build both apps: the Mac scheme `Desk` and the iPhone scheme `DeskiOS`. The iPhone app compiles
  `Desk/Domain`, `Desk/Persistence`, `Desk/Calendar` and `Desk/Harness` too, so AppKit there
  breaks it.
- Run the tests: `xcodebuild -project Desk.xcodeproj -scheme Desk -destination 'platform=macOS' test`.
  See [Tests](README.md#tests) for what each suite covers and the scripted checks.
- Swift 6 with complete strict concurrency: no new warnings.
- Keep `Desk/Harness/` and `Desk/Import/` Foundation-only.
- Add or update a test for behaviour you change, and the README or `docs/` when a user would
  notice the change.
- No personal data in fixtures, screenshots or demo content: use made-up names and
  `example.com` addresses.

## Style

- Follow the code around you: small types, plain names, comments that say why.
- UI text is short and plain, in sentence case.
- One topic per pull request, with a description of what changed and how you checked it
  (screenshots for UI changes).
- Commit messages: `feat: …`, `fix: …`, `docs: …`, `chore: …`.

## Reporting bugs and ideas

Open an issue with what you did, what you expected, what happened, and your macOS / iOS and
Xcode versions. For security problems, see [SECURITY.md](SECURITY.md) instead.

By contributing you agree that your contributions are licensed under the [MIT License](LICENSE).
