# Changelog

What changed in each Keynod release. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Fixed

- `make dev` builds again with new versions of Xcode. Since 0.6.0 it stopped with "Multiple commands produce".

## [0.7.0] - 2027-01-01

### Added

- **Keep Mac Awake** under the moon, in Keynod's window and in the menu bar's popover: 15 or 30 minutes, 1, 2 or 4 hours, until the next 09:00, until a time you pick, or a length of your own. It shows when the session ends before you start it, and the time left while it runs. You can extend, change or stop it. A click on the moon used to start a session until 09:00; now it opens this. ([docs/stay-awake.md](docs/stay-awake.md), [#96](https://github.com/OnurrUgur/keynod/issues/96))
- Stay Awake works on battery too, and unplugging the Mac no longer ends it. On battery it ends at 20%. Turn off **Allow on battery** for a session that needs a charger. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- A Mac that gets too hot ends a Stay Awake session. While sleep is turned off for a closed lid, macOS doesn't force it itself. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- Closing the lid during a Stay Awake session locks the screen. The Mac doesn't go to sleep then, so nothing else would have asked for the password. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- When a Stay Awake session ends for a reason you didn't ask for, such as a battery at 20%, the moon and the panel say why and when, until you have seen it. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- The setup for a closed lid is one password: the first **Start** opens macOS's own dialog for it, and from then on the lid can be closed. No command to paste into Terminal any more. ([docs/stay-awake.md](docs/stay-awake.md#setup), [#96](https://github.com/OnurrUgur/keynod/issues/96))
- Stay Awake works without the `sudo` rule: on a Mac without a lid always, and on a laptop for as long as the lid is open. ([docs/stay-awake.md](docs/stay-awake.md), [#96](https://github.com/OnurrUgur/keynod/issues/96))
- On the iPhone, **Keep awake…** offers the same lengths, **Allow on battery**, and **Change…** and **Stop** for any session. The Mac answers, so the card says when it is on, and why when it isn't. It needs this version on both, and both apps built from source with your own Apple Developer team, like everything else on the iPhone; the signed download is Mac only. With an older version on either side the button works as before. ([docs/stay-awake.md](docs/stay-awake.md#from-your-iphone), [#96](https://github.com/OnurrUgur/keynod/issues/96))
- When you check for updates during a Stay Awake session, Keynod says that installing one ends the session. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- `keynod import -` stores `NAME=value` lines from standard input, so keys move from 1Password, Doppler or another tool into the Vault without a file: `op inject --in-file .env | keynod import - --title "My App"`. A value that is still a 1Password reference stops an import, with the command to run instead. ([docs/commands/import.md](docs/commands/import.md#from-another-tool), [#112](https://github.com/OnurrUgur/keynod/pull/112), by [@ssmurfgg04-gif](https://github.com/ssmurfgg04-gif))

### Fixed

- The end of a Stay Awake session is shown in your region's format, with AM and PM where you use them, on the Mac and the iPhone. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- Stay Awake no longer starts, or goes on, when macOS says neither whether a charger is connected nor how full the battery is. Before, that counted as connected. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- A crash of Keynod no longer leaves a Mac that can't sleep. A helper that lives only as long as the Stay Awake session turns sleep back on when Keynod crashes or is force quit, and when the time is up. Before, the setting stayed until Keynod was opened again. A session doesn't go on then: start a new one. ([docs/stay-awake.md](docs/stay-awake.md), [#96](https://github.com/OnurrUgur/keynod/issues/96))
- On the Mac, Stay Awake shows as off only once macOS confirms that sleep is back on. When that fails, Keynod says so, also when you quit it, keeps trying and lets you try again. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- Opening Keynod no longer turns sleep back on when another app turned it off. It shows "Sleep is off" and asks first. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- When the lid is closed at the end of a Stay Awake session, the Mac goes to sleep. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- **Sleep** on the iPhone also works while Stay Awake is on: it ends the session first. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- The Mac runs commands from the iPhone in the order they were given, and none twice, also after Keynod restarts. A command that arrives late no longer undoes what someone did at the Mac in the meantime. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- The iPhone no longer says that the Mac stays awake, locks or sleeps before the Mac did it. ([#96](https://github.com/OnurrUgur/keynod/issues/96))
- The command Keynod suggests for linking `keynod` by hand no longer replaces a file or link that is already there.

### Documentation and tests

- Linking the `keynod` command by hand: the guide no longer replaces a command that is already there. ([#84](https://github.com/OnurrUgur/keynod/pull/84), by [@devkappiushon](https://github.com/devkappiushon))
- MCP setup for Grok Build. ([docs/mcp.md](docs/mcp.md), [#85](https://github.com/OnurrUgur/keynod/pull/85), by [@devkappiushon](https://github.com/devkappiushon))
- MCP setup for Gemini CLI and OpenCode v2. ([docs/mcp.md](docs/mcp.md), [#113](https://github.com/OnurrUgur/keynod/pull/113) and [#114](https://github.com/OnurrUgur/keynod/pull/114), by [@ssmurfgg04-gif](https://github.com/ssmurfgg04-gif))
- The README's list of keys that Key Catcher recognises matches its rules. ([#88](https://github.com/OnurrUgur/keynod/pull/88), by [@Jalmusta](https://github.com/Jalmusta))
- The contributor notes cover the in-app updates of 0.6. ([#95](https://github.com/OnurrUgur/keynod/pull/95), by [@sapeya-dev](https://github.com/sapeya-dev))
- How to name secrets, since a connected agent sees their names through `list_secrets`. ([docs/mcp.md](docs/mcp.md), [#106](https://github.com/OnurrUgur/keynod/pull/106), by [@Saksham576](https://github.com/Saksham576))
- Tests for the limits of the output that the MCP server captures. ([#107](https://github.com/OnurrUgur/keynod/pull/107), by [@alapha888](https://github.com/alapha888))

Thank you to everyone who contributed to this version: [@devkappiushon](https://github.com/devkappiushon), [@Jalmusta](https://github.com/Jalmusta), [@sapeya-dev](https://github.com/sapeya-dev), [@Saksham576](https://github.com/Saksham576), [@alapha888](https://github.com/alapha888) and [@ssmurfgg04-gif](https://github.com/ssmurfgg04-gif).

## [0.6.0] - 2026-12-30

### Added

- **In-app updates.** Keynod looks for a new version once a day, shows it in its menu and installs it only after your click. If the new version can't open your vault, the old one comes back. The first update on each Mac asks for Touch ID once. Turn the daily check off in Settings. This version still has to be downloaded by hand; the next ones don't. Updates are built on the open-source [Verqod](https://github.com/OnurrUgur/verqod) library. ([SECURITY.md](SECURITY.md#in-app-updates))
- Key Catcher and `keynod scan` recognise Cloudflare account API tokens (`cfat_`). ([#76](https://github.com/OnurrUgur/keynod/pull/76), by [@Jalmusta](https://github.com/Jalmusta))

### Changed

- An unreadable or damaged vault list is no longer replaced by an empty one. Keynod leaves the file alone and offers to set it aside. While the vault's seal key is unavailable, edits are blocked instead of being saved without a seal.
- Expanded local client MCP setup and fake-key smoke tests, with clear local/cloud and approval boundaries. No client-specific production E2E guarantee.

## [0.5.0] - 2026-12-27

### Added

- Key Catcher and `keynod scan` recognise Cloudflare user API tokens (`cfut_`). ([#66](https://github.com/OnurrUgur/keynod/pull/66), by [@alkincakiralar1996](https://github.com/alkincakiralar1996))
- Key Catcher and `keynod scan` recognise Notion API tokens (`ntn_`). ([#63](https://github.com/OnurrUgur/keynod/pull/63), by [@UgurGuner](https://github.com/UgurGuner))
- Key Catcher and `keynod scan` recognise Supabase secret API keys (`sb_secret_`); publishable keys are left alone. ([#67](https://github.com/OnurrUgur/keynod/pull/67), by [@alkincakiralar1996](https://github.com/alkincakiralar1996))
- Key Catcher and `keynod scan` recognise Vercel personal access tokens (`vcp_`). ([#64](https://github.com/OnurrUgur/keynod/pull/64), by [@UgurGuner](https://github.com/UgurGuner))
- Key Catcher and `keynod scan` recognise GitLab personal, project and group access tokens (`glpat-`). ([#65](https://github.com/OnurrUgur/keynod/pull/65), by [@alkincakiralar1996](https://github.com/alkincakiralar1996))

### Fixed

- Overlapping recognised key shapes are redacted together; Key Catcher and scan prefer complete matching tokens over nested substrings.

## [0.4.0] - 2026-12-23

### Added

- Allow Repeats: in Recent Approvals, let one exact `keynod run` run again without asking for 5, 15 or 60 minutes and a number of runs, also inside Claude Code. You start it in the app with Touch ID; an agent can't. A repeated run gets no input (stdin is `/dev/null`). The menu bar shows the time left, with Stop, and each repeat is listed. ([#27](https://github.com/OnurrUgur/keynod/issues/27))
- An agent can ask for a key that isn't in the Vault: `keynod secret request --title "Resend" --reason "…"`, or the MCP tool `request_secret`. Keynod opens its own window, where you type the key and confirm with Touch ID, or decline. The agent hears only `stored`, `declined` or `timed out`. ([#32](https://github.com/OnurrUgur/keynod/issues/32))
- One approval for a whole project's keys. `keynod allow` lists a `keynod.toml` that is too long for the Touch ID dialog in Keynod's own window; look through it once, and every `keynod run` through that exact file then asks once for all of them ("15 keys you allowed in ~/acme/keynod.toml"). A secret renamed, replaced or added since needs a new `keynod allow`. ([#25](https://github.com/OnurrUgur/keynod/issues/25))
- Keynod's own approval window, for a request the Touch ID dialog has no room for: a long `curl`, `psql` or `gh` command, or many keys. It shows the whole command, the caller, the folder and every key, with Touch ID inside the window, and can show the script a command runs. Such requests used to be refused. A switch in Settings uses it for every request except `keynod allow`. The iPhone's card shows them whole too; one its notification can't show whole is approved only from the card, and needs this version of the iPhone app. ([#26](https://github.com/OnurrUgur/keynod/issues/26))
- Set Up Keynod: a checklist on first launch that links the `keynod` command, lets you try a request with a throwaway test secret, and shows how to import a `.env` file and how to tell Claude Code or another agent about Keynod. Each step shows what is really set up on your Mac. Open it again from the Keynod menu. ([#30](https://github.com/OnurrUgur/keynod/issues/30))
- [`keynod scan`](docs/commands/scan.md): finds keys that sit in files in plain text, in the project, shell profiles, agent settings and Claude Code's transcripts. It shows what kind and where, never a value, changes nothing and sends nothing. ([#33](https://github.com/OnurrUgur/keynod/issues/33))
- `keynod import .env --map` writes a `keynod.toml` next to the file with every variable mapped, so three commands replace a `.env`: that one, `keynod allow`, and `keynod run -- npm run dev`. `--plain NAME` keeps a setting such as `PORT` readable, and `keynod import --check .env` says, by name, whether every variable is mapped, so the file can go. ([#28](https://github.com/OnurrUgur/keynod/issues/28))
- A `keynod.toml` you allowed in a repository also works in its git worktrees, such as the ones `claude --worktree` makes, when it is the same file byte for byte. `keynod mapping` says "allowed through" the main checkout, and `keynod deny` there covers them all, except a worktree you allowed by itself. ([#36](https://github.com/OnurrUgur/keynod/issues/36))
- One iPhone can be paired with several Macs. On the iPhone choose **⋯ → Pair Another Mac…**: each Mac has its own keys, its own Remote Mode switch and its own place in iCloud, and every request names the Mac it came from. Macs paired before stay paired after an update of either app. ([#43](https://github.com/OnurrUgur/keynod/issues/43))
- Codex: the Claude Code plugin runs there unchanged, and now its permission prompts and end-of-turn questions reach the iPhone on a card that says "Codex", also when `keynod hooks install` is in place for Claude Code. ([#41](https://github.com/OnurrUgur/keynod/issues/41))

### Changed

- `keynod hooks install` no longer needs `~/.local/bin/keynod`: it uses the `keynod` link that leads to this app, wherever it is, and never another program of that name. If the hooks' old path is gone, it repairs them. ([#29](https://github.com/OnurrUgur/keynod/issues/29))
- Approvals say a secret's title once when several of its fields are released: `my-app .env: AUTH_SECRET, POSTGRES_URL`. ([#25](https://github.com/OnurrUgur/keynod/issues/25))
- `keynod allow` is withdrawn, like `run`, when its command stops while the approval is up. ([#25](https://github.com/OnurrUgur/keynod/issues/25))
- So are `keynod secret add`, `import` and `secret delete`. ([#26](https://github.com/OnurrUgur/keynod/issues/26))
- `keynod import` refuses a file with more than 200 variables: split it. ([#26](https://github.com/OnurrUgur/keynod/issues/26))
- The iPhone notification for a request also names the Mac. ([#43](https://github.com/OnurrUgur/keynod/issues/43))
- The README says up front what Keynod needs (macOS 14, Touch ID or your login password) and puts installing first. A new page, [`docs/compare.md`](docs/compare.md), says when 1Password's CLI, varlock, dotenvx or fnox fits better. ([#39](https://github.com/OnurrUgur/keynod/issues/39))

## [0.3.0] - 2026-12-21

### Added

- `keynod mcp`: an MCP server built into the command. Its tools list secrets by name (`list_secrets`), run a command with them through `keynod run` (`run_with_secrets`, one approval per run) and say whether a project's `keynod.toml` is allowed (`mapping_status`). None returns a value. ([#18](https://github.com/OnurrUgur/keynod/pull/18))
- `make dev`: a development build for contributors with only a free Apple ID (its Personal Team). It keeps a vault, data folder and `keynod-dev` command of its own, says "DEV" in the menu bar and its approvals, and leaves the real Keynod's Claude Code hooks alone. ([#20](https://github.com/OnurrUgur/keynod/pull/20))
- `keynod mapping [path]`: which `keynod.toml` applies, what it maps and whether it is allowed; asks for nothing. ([#18](https://github.com/OnurrUgur/keynod/pull/18))
- Recent Approvals: the app lists what the `keynod` command asked you to approve (when, the request, the secrets it named, the folder and caller, and how it ended), kept only on this Mac with no values, command lines or output. Open it with the clock button or Keynod › Recent Approvals; Clear History… removes it. ([#23](https://github.com/OnurrUgur/keynod/pull/23))
- A short page for each command in [`docs/commands`](docs/commands/README.md), an install guide and this changelog. ([#16](https://github.com/OnurrUgur/keynod/pull/16))

### Changed

- `keynod run` also hides a released value's base64, base64url, percent-encoded, hex and JSON-escaped forms in output that isn't a terminal. ([#18](https://github.com/OnurrUgur/keynod/pull/18))
- Commands started under `keynod mcp` are treated like Claude Code's, whichever client started the server: every run asks, and `get` and `allow` are refused. `get` and `allow` are also refused to a detached caller (its parent is launchd), such as a LaunchAgent or cron job. ([#18](https://github.com/OnurrUgur/keynod/pull/18))
- A `run`, `inject` or `get` whose command stops while its approval is up is withdrawn: the dialog closes and nothing is released. ([#18](https://github.com/OnurrUgur/keynod/pull/18))
- The README leads with what Keynod does and a feature list; the full command reference moved to `docs/commands`. ([#16](https://github.com/OnurrUgur/keynod/pull/16))

## [0.2.0] - 2026-12-21

### Added

- A signed, notarized `Keynod-0.2.0.dmg` (Mac only), built from the tagged commit on `main` and signed on the maintainer's Mac with `scripts/release.sh`; the signing certificate is not stored in GitHub. Check it with its `.sha256` file and `spctl`. ([#14](https://github.com/OnurrUgur/keynod/pull/14), [#22](https://github.com/OnurrUgur/keynod/pull/22))
- `keynod import <file>`: move a `.env` file into the Vault as one new secret, one concealed field per variable, with one approval. Never prints a value; `--dry-run` lists the names. ([#6](https://github.com/OnurrUgur/keynod/pull/6))
- `keynod.toml`: a per-project mapping of variables to `"<secret>/<field>"` (no values, safe to commit). `keynod run -- cmd` uses it once you've trusted that exact file with `keynod allow` (refused inside Claude Code); `keynod deny` takes the trust back. ([#7](https://github.com/OnurrUgur/keynod/pull/7))
- A Claude Code plugin: `claude plugin marketplace add OnurrUgur/keynod`, then `claude plugin install keynod@keynod`. It adds the Remote Mode hooks and a skill that tells Claude to use `keynod list`, `run` and `inject`, never `get`. With `keynod hooks install` already in place, it stays quiet so nothing asks twice. ([#11](https://github.com/OnurrUgur/keynod/pull/11))
- `AGENTS.md` for contributors' coding agents. ([#11](https://github.com/OnurrUgur/keynod/pull/11))

### Changed

- Key Catcher's key shapes moved to `Keynod/KeyCatcherRules.json`: the same 27 shapes in the same order. Adding a provider is one entry plus a test. ([#9](https://github.com/OnurrUgur/keynod/pull/9))

## [0.1.0] - 2026-11-23

First public release.

### Added

- A vault in the Mac's Data Protection Keychain: concealed values stay behind Touch ID (user presence), never in `vault.json`, logs or iCloud. `vault.json` is sealed with HMAC-SHA256.
- `keynod run` and `keynod inject`: hand secrets to a command through environment variables or `0600` temporary files, with `<concealed>` masking in output that isn't a terminal, or write a secret to a `0600` file with a git-ignore warning.
- An approval for each use that names the real program, its full arguments (or the destination), the caller and the fields; requests that wouldn't fit in full, or hold hidden characters, are refused. Inside Claude Code every `run` and `inject` asks again.
- `keynod list`, `keynod secret add` / `delete`, `keynod get --reveal` (refused inside Claude Code), `keynod decide`, `keynod code`.
- A local socket checked both ways by code signature, with a ChaChaPoly / HKDF-SHA256 channel keyed from the app's keychain access group.
- iPhone Face ID approvals over your private iCloud (Secure Enclave keys, no Keynod server), and Claude Code hooks (`keynod hooks install`) for permission prompts, questions, plan approvals and finished turns while Remote Mode is on.
- Key Catcher: spots 27 kinds of copied API keys, tokens and PEM private keys locally (no clipboard history) and offers to save them.

[Unreleased]: https://github.com/OnurrUgur/keynod/compare/v0.7.0...HEAD
[0.7.0]: https://github.com/OnurrUgur/keynod/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/OnurrUgur/keynod/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/OnurrUgur/keynod/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/OnurrUgur/keynod/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/OnurrUgur/keynod/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/OnurrUgur/keynod/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/OnurrUgur/keynod/releases/tag/v0.1.0
