# Contributing to Keynod

Thanks for helping. Keynod guards people's API keys, so changes are reviewed with care and small pull requests land fastest.

## Your first contribution

Start with a [good first issue](https://github.com/OnurrUgur/keynod/contribute). The [Key Catcher provider tracker](https://github.com/OnurrUgur/keynod/issues/37) links small tasks for missing token formats. Choose one provider rather than implementing the whole list.

1. Comment on the issue to claim it or ask a question, then fork Keynod and create a branch.
2. For a provider, change one rule and a synthetic test fixture. Follow the [provider guide](#add-a-provider-to-key-catcher) below.
3. Run `make test` on macOS with Xcode and XcodeGen if available. No paid developer account or live credential is needed. If you don't have a Mac, open a focused PR, clearly say you couldn't run local tests, and let macOS CI run.
4. Link the issue and the official provider format reference in your PR. Keep changes small and avoid unrelated cleanup. Do not paste real credentials or generate real test-account credentials.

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
- **It says what it is:** a hammer and "DEV" in the menu bar, a notice at every launch, `[Keynod development build]` in every approval a `keynod-dev` command asks for, and a line on every `keynod-dev` command. It leaves Claude Code hooks alone (they belong to your real Keynod).
- **It is a Debug build:** it honours `KEYNOD_DATA_DIR`, and a build without the `DEBUG` condition can't be compiled as a development build (CI checks this).
- **No iPhone companion:** a Personal Team has no iCloud.
- **Seven days:** a Personal Team's provisioning profile lasts 7 days; after that macOS won't launch the build until you run `make dev` again.

Without any Apple ID there is no safe way to store secrets, so there is no such mode: the app starts, but the Vault refuses every save (-34018). `make test` needs no account at all. SECURITY.md ("Development builds") explains why.

## Pull requests

- One change per pull request, with a short description of what and why.
- Add or update tests for behaviour you change. `make test` must pass; CI runs it, builds both apps and scans for secrets.
- If users would notice the change, add a line under "Unreleased" in `CHANGELOG.md`, and update the command's page in `docs/commands/` and the README when they describe it.
- Keep the security model intact. Anything touching `CLIServer.swift`, `CLI.swift`, `PeerIdentity.swift`, `SecureChannel.swift`, `ChannelKey.swift`, `ApprovalText.swift`, the `Shared/Link*` files or the iPhone keys needs a note on how it affects the threat model in `SECURITY.md`.
- No new dependencies, network calls, analytics or telemetry.
- Never put a real key, token or password in code, tests, issues or screenshots. Test fixtures are built from pieces so scanners don't flag them; follow that pattern.

## Add a provider to Key Catcher

Key Catcher's key shapes live in [`Keynod/KeyCatcherRules.json`](Keynod/KeyCatcherRules.json), one entry per shape:

```json
{"kind": "Example API Key", "label": "Key", "pattern": "(?<![A-Za-z0-9_])exk_[A-Za-z0-9]{32,}"}
```

- `kind` names the key on the Key Catcher card and in redaction markers (`‹redacted Example API Key›`), and is the default title of the secret it saves. `label` names that secret's concealed field.
- `pattern` is an ICU regular expression (as `NSRegularExpression` reads it), escaped for JSON (`\\.` for a literal dot). Use the provider's documented prefix and length, and start with a lookbehind such as `(?<![A-Za-z0-9_])` so it doesn't fire inside a longer word.
- `"needsDigit": true` skips a match without a digit, for prefixes that also start ordinary dashed words (like `sk-`).
- Order matters: the first rule that matches names the key, so a more specific prefix goes above a general one (`sk-ant-` before `sk-`).
- Add a fixture to `aiSamples` or `cloudSamples` in `KeynodTests/KeyCatcherTests.swift`, built from pieces (`key("exk", "_", "...")`) so no line looks like a live key. `make test` fails until every rule matches one of its fixtures whole, and checks that ordinary text stays as it is. `keynod scan` uses the same rules and the same fixtures; it looks at runs of letters, digits and `_-.:+=`, so a shape with another character needs it added to `Scan.wordBytes` (its test says so).
- Only distinctive, documented shapes belong here: a rule that matches ordinary text would redact it from questions sent to the iPhone.

The file ships inside the signed app and is read only from there. Private keys (`-----BEGIN … PRIVATE KEY-----`) are matched in `KeyCatcher.swift`.

## Security issues

Do not open a public issue. Report privately through GitHub Security Advisories ("Report a vulnerability" on the Security tab). See `SECURITY.md`.

## Licence

By contributing you agree that your contribution is licensed under the MIT licence of this project.
