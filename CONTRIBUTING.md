# Contributing to Keynod

Thanks for helping. Keynod guards people's API keys, so changes are reviewed with care and small pull requests land fastest.

## Build and test

You need macOS 14+, Xcode 16+ and XcodeGen (`brew install xcodegen`).

```bash
make test     # unit tests, no Apple Developer Team ID needed
```

To run the app itself you need your own Team ID; see "Install" in the README. Never commit `Local.xcconfig`: it is git-ignored and holds your Team ID.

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
- Add a fixture to `aiSamples` or `cloudSamples` in `KeynodTests/KeyCatcherTests.swift`, built from pieces (`key("exk", "_", "...")`) so no line looks like a live key. `make test` fails until every rule matches one of its fixtures whole, and checks that ordinary text stays as it is.
- Only distinctive, documented shapes belong here: a rule that matches ordinary text would redact it from questions sent to the iPhone.

The file ships inside the signed app and is read only from there. Private keys (`-----BEGIN … PRIVATE KEY-----`) are matched in `KeyCatcher.swift`.

## Security issues

Do not open a public issue. Report privately through GitHub Security Advisories ("Report a vulnerability" on the Security tab). See `SECURITY.md`.

## Licence

By contributing you agree that your contribution is licensed under the MIT licence of this project.
