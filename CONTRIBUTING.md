# Contributing to Keynod

Thanks for helping. Keynod guards people's API keys, so changes are reviewed with care and small pull requests land fastest.

## Build and test

You need macOS 14+, Xcode 16+ and XcodeGen (`brew install xcodegen`).

```bash
make test     # unit tests, no Apple Developer Team ID needed
```

To run the app itself you need your own Team ID; see "Install" in the README. Never commit `Local.xcconfig`: it is git-ignored and holds your Team ID.

### Running it without a paid Apple Developer account

The Vault needs a keychain access group, and that needs a Team ID, but not a paid one: the free Personal Team of any Apple ID works. `make dev` builds a **development build** with it:

1. In Xcode, open Settings › Accounts, add your Apple ID, then Manage Certificates… › + › Apple Development.
2. Find your Personal Team's ID (the `OU=` part):
   ```bash
   security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
   ```
3. In `Local.xcconfig` (`make project` creates it), set `KEYNOD_TEAM_ID` to that ID and `KEYNOD_BUNDLE_PREFIX` to something no other team uses, e.g. `io.github.<you>.keynod`. `KEYNOD_ENTITLEMENTS` can stay empty.
4. `make dev`. It builds, links `~/.local/bin/keynod-dev`, and opens **Keynod Dev**.

If `xcodebuild` can't find your account, open `Keynod.xcodeproj` in Xcode once and build the Keynod scheme there.

What you get, and what you give up:

- **The same protection for secrets:** Data Protection Keychain, Touch ID on every release, sealed vault, checked socket. Nothing is stored in a weaker way.
- **A vault of its own:** its own bundle id (`….app.dev`), keychain items, data folder (`~/Library/Application Support/Keynod Dev`) and command (`keynod-dev`). It can't read your real Keynod's secrets, and they can't end up in it. Use test values.
- **It says what it is:** a hammer and "DEV" in the menu bar, a notice at every launch, `[Keynod development build]` in every Touch ID approval, and a line on every `keynod-dev` command.
- **It is a Debug build:** it honours `KEYNOD_DATA_DIR`, and a Release build can't be compiled as a development build (CI checks this).
- **No iPhone companion:** a Personal Team has no iCloud.
- **Seven days:** a Personal Team's provisioning profile lasts 7 days; after that macOS won't launch the build until you run `make dev` again.

Without any Apple ID there is no safe way to store secrets, so there is no such mode: the app starts, but the Vault refuses every save (-34018). `make test` needs no account at all. SECURITY.md ("Development builds") explains why.

## Pull requests

- One change per pull request, with a short description of what and why.
- Add or update tests for behaviour you change. `make test` must pass; CI runs it, builds both apps and scans for secrets.
- Keep the security model intact. Anything touching `CLIServer.swift`, `CLI.swift`, `PeerIdentity.swift`, `SecureChannel.swift`, `ChannelKey.swift`, `ApprovalText.swift`, the `Shared/Link*` files or the iPhone keys needs a note on how it affects the threat model in `SECURITY.md`.
- No new dependencies, network calls, analytics or telemetry.
- Never put a real key, token or password in code, tests, issues or screenshots. Test fixtures are built from pieces so scanners don't flag them; follow that pattern.

## Security issues

Do not open a public issue. Report privately through GitHub Security Advisories ("Report a vulnerability" on the Security tab). See `SECURITY.md`.

## Licence

By contributing you agree that your contribution is licensed under the MIT licence of this project.
