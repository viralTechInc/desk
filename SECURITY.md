# Security

Desk keeps your planner on your own devices and talks to the network only for the accounts and
models you connect. If you find a way for data to leave a device it shouldn't, for a key or token
to be exposed, or for a shared folder or model reply to make Desk do something you didn't ask for,
please report it privately.

**How to report:** open a [private security advisory](../../security/advisories/new) on this
repository. Please don't open a public issue for a security problem. Include what you did, what
happened and which version or commit you built.

## Where secrets live

- API keys for Claude, OpenAI and custom servers: the Keychain (`Desk/Assistant/AssistantKeys.swift`,
  `Desk/AI/Keychain.swift`).
- Gmail refresh tokens: the Keychain (`Desk/Mail/KeychainTokenStore.swift`). Your Google OAuth
  client ID is stored in user defaults, its secret in the Keychain.
- Nothing secret belongs in the repository. `Config/Local.xcconfig`, `.testflight.env`, `.env`,
  `*.p8`, `*.p12` and provisioning profiles are git-ignored; keep it that way.
