# Keynod: notes for coding agents

Keynod is a macOS menu-bar app (Swift, SwiftUI/AppKit) that keeps API keys in the Data Protection Keychain behind Touch ID, plus an iPhone companion that approves requests with Face ID over the user's private iCloud. The app binary is also the `keynod` command (run through a symlink named `keynod`). It guards people's secrets, so read `SECURITY.md` before changing anything it describes, and keep changes small.

## Layout

- `Keynod/`: the Mac app and the `keynod` command. `main.swift` picks CLI, app or the Stay Awake guard (`AwakeGuard.swift`, the one place that changes the sleep setting; see `docs/stay-awake.md`); `CLI.swift` is the command, `CLIServer.swift` the app side of `keynod.sock`, `CLIProtocol.swift` the sealed request and answer types. `DotEnv.swift` parses files for `keynod import`; `Scan.swift` is `keynod scan`; `ProjectMap.swift` and `MapTrust.swift` are `keynod.toml` and its sealed `keynod allow` list.
- `KeynodPhone/`: the iPhone app. `Shared/`: code both apps compile (the iCloud link, its crypto, the approval race).
- `KeynodTests/`: XCTest unit tests. They compile the Foundation-only files they test directly (listed under `KeynodTests` in `project.yml`); there's no host app.
- `plugins/keynod/`, `.claude-plugin/marketplace.json`: the Claude Code plugin (hooks and a skill that call the installed `keynod`).
- `docs/`: the install guide, one page per command (`docs/commands/`), the comparison with other tools, `RELEASING.md`, icons. The website is not in this repository. `.github/scripts/test-docs.py` checks links and the version these pages name.

## Build and test

The independent Verqod Swift package is pinned in `scripts/verqod-source.lock.json`; local development may use a sibling checkout, CI/release must resolve the exact commit/tree. macOS 14+, Xcode 16+, XcodeGen (`brew install xcodegen`) and Python 3. The Xcode project is generated from `project.yml`; never edit or commit `Keynod.xcodeproj`.

```bash
make test       # unit tests; no Apple Developer Team ID needed
make build      # needs KEYNOD_TEAM_ID and KEYNOD_ENTITLEMENTS in Local.xcconfig
```

A new Swift file under `Keynod/` joins the app automatically; if tests need it, add it to the `KeynodTests` sources in `project.yml`. CI (`.github/workflows/ci.yml`, macOS) runs the tests, builds both apps unsigned and scans the history with gitleaks. On Linux you can't build: say so, and let CI run the tests.

## Rules

- Never put a real key, token or password in code, tests, fixtures, commit messages or issues. Test fixtures are assembled from pieces (`key("sk-", "proj-", "...")`) so no single line looks like a live key; follow that pattern, and don't add allowlist entries to `.gitleaks.toml` to silence a finding.
- No unreviewed dependencies, network calls, analytics or telemetry. The Mac app uses the dependency-free Verqod Swift package for updates; Apple frameworks provide the remaining functionality. Only explicitly configured, signed official builds may check bounded release metadata or download signed update payloads; source/development builds have no automatic update traffic. Do not expose vault data to the updater. Verqod owns the update rules, the marker file and the helper; change them there, not here. The metadata host stays separate from the archive host. Never extend validity or reset the checkpoint to make a feed renewal work. A new network origin, key, executable or entitlement requires explicit threat review.
- Never print, log or describe a secret's value. Types that hold one print as their kind only (see `KeyCatcher.Finding`).
- A change to `CLIServer.swift`, `CLI.swift`, `PeerIdentity.swift`, `SecureChannel.swift`, `ChannelKey.swift`, `ApprovalText.swift`, the `Shared/Link*` files or the iPhone keys must say in its pull request how it affects the threat model, and update `SECURITY.md` when it changes what is released, what an approval shows, the socket or channel, or the iPhone link.
- Never commit `Local.xcconfig` (it holds the contributor's Team ID) or anything under `build/`.
- Keep `README.md`, `SECURITY.md`, `CONTRIBUTING.md` and the command's page in `docs/commands/` true to the code in the same pull request, and add a line under "Unreleased" in `CHANGELOG.md` for anything a user would notice.
- One change per pull request, with a test for changed behaviour, following `.github/pull_request_template.md`. Security problems go to GitHub Security Advisories, not public issues.

## Using secrets while you work here

If you need an API key while working on this repository, use Keynod itself: `keynod list`, then `keynod run --env NAME="<secret>/<field>" -- <command>`. Never `keynod get`, and never ask the user to paste a key into the chat.
