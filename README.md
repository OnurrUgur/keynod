<p align="center"><img src="docs/icon-256.png" width="128" height="128" alt="Keynod icon"></p>

# Keynod

An open-source, serverless **biometric secret vault & AI coding agent approval gate** for macOS and iPhone.

[Website & Interactive Overview (xsphyrex.com/keynod) →](https://xsphyrex.com/keynod/) · [Threat Model (`SECURITY.md`)](SECURITY.md) · [Latest Release (`v0.2.0`)](https://github.com/OnurrUgur/keynod/releases/latest)

<p align="center">
  <a href="https://xsphyrex.com/keynod/">
    <img src="site/assets/og.png" width="760" alt="Keynod: Your AI agent uses the key. Never sees it. Touch ID / Face ID per command.">
  </a>
</p>

Store API keys, logins, and `.p8`/private key files in your Mac's Data Protection Keychain, hand them to commands through environment variables or `0600` files instead of pasting them into an AI coding agent's chat (like Claude Code), and approve secret access or Claude Code tool prompts with **Touch ID** on your Mac or **Face ID** on your iPhone over your private iCloud. There is no Keynod server and no subscription.

Masking and the Claude Code guard catch accidents; they don't stop a command you approved from using the secret however it likes. See [SECURITY.md](SECURITY.md) for exactly what is and isn't protected.

## Why Keynod?

If you know the 1Password CLI: `op run` and `op inject` do the same job of handing secrets to a command (and `op run` masks them in its output), with your vault in a 1Password account. Keynod keeps the vault on your Mac, and adds:

| Feature | Keynod |
| --- | --- |
| `run` / `inject` for environment variables and `0600` files | `keynod run`, `keynod inject` |
| Secret values masked in command output | when the output isn't a terminal (`<concealed>`) |
| Touch ID approval naming the program, its arguments, the directory and the caller | yes; `get` always asks, and inside Claude Code so do `run` and `inject` |
| Refuses to print a value inside a Claude Code session (guardrail) | `keynod get --reveal` |
| Only its own CLI may use the local socket (code signature and a keychain-held channel key, Team-signed builds) | yes |
| iPhone Face ID approvals over your private iCloud, no server | yes |
| Claude Code hooks (`PermissionRequest`, `Stop`, `AskUserQuestion`) to the iPhone | yes |
| Key Catcher: notices copied API keys (fal.ai, OpenAI, Anthropic, GitHub, AWS, PEM and more) | yes |
| Cost and account | free, MIT; local Keychain and your private iCloud |

## Install

**Download (Mac only):** get `Keynod-<version>.dmg` from [Releases](https://github.com/OnurrUgur/keynod/releases/latest). It is signed with Developer ID and notarized by Apple, and built by the [release workflow](.github/workflows/release.yml) from the tagged commit; `gh attestation verify Keynod-<version>.dmg --repo OnurrUgur/keynod` checks that. Drag Keynod to Applications, open it, then link the command: `mkdir -p ~/.local/bin && ln -sf /Applications/Keynod.app/Contents/MacOS/Keynod ~/.local/bin/keynod`. The download covers the Vault, Touch ID, the `keynod` command, Key Catcher and the Claude Code plugin's skill; iPhone approvals need both apps built from source under one Apple team (below, and [`docs/RELEASING.md`](docs/RELEASING.md#why-the-release-is-mac-only)).

**Build from source:** you need a Mac with Touch ID (or a password), Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and an Apple Developer Team ID. The tested path is a paid Apple Developer Program membership; a free Apple ID's personal team may work for the Mac app but hasn't been tested, and the iPhone app's iCloud link needs the paid program. Add your account in Xcode → Settings → Accounts; the Team ID is the 10-character code shown for your team (also on [developer.apple.com/account](https://developer.apple.com/account) under Membership).

```bash
git clone https://github.com/OnurrUgur/keynod.git && cd keynod
cp Local.xcconfig.example Local.xcconfig
```

Edit `Local.xcconfig` (it is git-ignored, so your Team ID never ends up in the repo):

```
KEYNOD_TEAM_ID = ABCDE12345                       // your Team ID
KEYNOD_BUNDLE_PREFIX = com.yourname.keynod        // any reverse-DNS prefix you own
KEYNOD_ENTITLEMENTS = Keynod/KeynodMac.entitlements  // Mac only, no iCloud
```

Then build and install:

```bash
make install   # builds, copies to /Applications/Keynod.app, starts it, links ~/.local/bin/keynod
keynod list    # "no secrets" means the command reaches the app
```

Make sure `~/.local/bin` is on your `PATH` (`echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc`).

Why a Team ID: the Vault lives in the Data Protection Keychain, and macOS only lets apps signed with a keychain access group use it. A build without one starts and shows an alert, but every save and read fails with `-34018`, so `make build` and `make install` stop early when `KEYNOD_TEAM_ID` or `KEYNOD_ENTITLEMENTS` is empty. `make test` needs no Team ID.

To uninstall: run `keynod hooks uninstall` if you installed the hooks, then quit Keynod and delete `/Applications/Keynod.app`, `~/.local/bin/keynod` and `~/Library/Application Support/Keynod`.

## CLI Reference

`make link` (included in `make install`) symlinks `~/.local/bin/keynod` to the app binary. It talks to the running app over a `0600` Unix socket (`keynod.sock`) and never touches the Vault itself. Both ends check the other's code signature, then seal every request and answer with a channel key kept in the app's keychain access group. Scripts must go through `keynod`, not the socket. This holds for Team-signed, hardened builds: a Debug build signed by the same team counts as the app, and a build without a Team ID keeps the channel key in a `0600` file that any of your processes can read.

`keynod run` finds the program the way the shell would, resolves symlinks, and runs exactly that file; if the file changes while you approve, nothing runs. The approval names it (the file name always in full), and `inject` names the file it will write. The command runs with your environment (`PATH`, `NODE_OPTIONS`, …): that isn't shown, but a changed environment asks again.

```bash
# List secrets and field labels (concealed values are never printed)
keynod list [--json] [query...]

# Create or permanently delete secrets (always prompts for Touch ID / Face ID).
# A --concealed field without "=value" is typed without echo (or read from stdin), so the
# key never sits in the process list or your shell history.
keynod secret add --title "Anthropic" [--details "Production #ai"] \
  [--field "Org=acme"] [--concealed "Key"] [--file "Cert=./key.p8"]
keynod secret delete <id or full title>...

# Move a .env file into the Vault: one new secret ("<folder> .env"), one concealed field per
# variable (always prompts). Values are never printed; the file stays until you delete it.
keynod import .env [--title "My App"] [--dry-run]

# Run a command with secrets injected into env vars or 0600 temp files
# Non-TTY stdout/stderr replaces secret values with <concealed>
keynod run --env ANTHROPIC_API_KEY="Anthropic/Key" --file P8="App Store Connect/Private Key" -- fastlane beta
# Or let the project's keynod.toml name them (no --env or --file), once you've allowed it
keynod allow [path]   # always prompts; refused inside Claude Code
keynod run -- fastlane beta
keynod deny [path]

# Write a secret to a 0600 file (warns if inside git and not ignored)
keynod inject "Stripe/Live Key" --to .env.local [--force]

# Print a secret value to stdout (refused when called inside a Claude Code session)
keynod get "Anthropic/Key" --reveal

# Ask your paired iPhone directly from scripts
keynod decide "Deploy to production?" --option Yes --option No [--text] [--timeout 30m]
keynod code "GitHub" [--timeout 10m]
```

A `ref` is `"<secret>/<field>"` (e.g. `"Anthropic/Key"` or `"<uuid>/Private Key"`). Secrets match by UUID or case-insensitive unique title substring.

The list of secrets (`vault.json`) carries a seal only the app can make. If it changes outside the app, `keynod` releases nothing until you've checked the list in the Vault and chosen **Keynod › Trust Current Vault…** (Touch ID). A request whose fields or command arguments don't fit the Touch ID dialog in full is refused; split it into smaller commands or put long arguments in a script.

## Using Keynod with AI coding agents

Any agent that can run shell commands can use Keynod: Claude Code, Antigravity, Codex, Cursor, Gemini CLI and others. The agent never needs to see a secret. It names the secret, Keynod asks you, and the value goes straight into the command.

1. Store the secret once: `keynod secret add --title "OpenAI" --concealed "Key"` (you type the key, it isn't echoed), or copy the key and press **Save to Vault** on the Key Catcher card. A project's existing `.env` moves in one step with `keynod import .env` (see below).
2. Tell the agent how to use it. Paste this into the file your agent reads for project or global instructions: `CLAUDE.md` for Claude Code, `AGENTS.md` for Codex and most others, `GEMINI.md` or Antigravity's rules for Gemini-based agents.

```markdown
## Secrets (Keynod)
- API keys and credentials live in Keynod. Run `keynod list` to see what exists: names, field labels and non-secret values only.
- Use a secret without reading it: `keynod run --env VAR="<secret>/<field>" -- <command>`, or write it to a git-ignored file with `keynod inject "<secret>/<field>" --to <path>`. The user approves each use with Touch ID.
- Never print or read secret values, never use `keynod get`, and never paste a key into the chat or a file that is committed.
- If more than one secret could fit, ask the user which one.
```

What works the same for every agent: the Touch ID or iPhone approval naming the exact command, and `<concealed>` masking in captured output. Inside Claude Code every `run` and `inject` asks again: there is no repeat window, because an agent can change what an approved command reads (a script, a Makefile) and run it once more. Outside Claude Code, the identical command from the same shell may repeat for 5 minutes without asking; other agents aren't recognised, so they get that window too.

What is Claude Code only: the [hooks](#claude-code-hooks) below, and the guard that refuses `keynod get --reveal` inside an agent session (Keynod recognises Claude Code's process; other agents are not detected). With other agents, the instruction above is what keeps them away from `get`.

## Moving a `.env` file into Keynod

```bash
keynod import .env --dry-run      # which variables it would store (names only)
keynod import .env                # one Touch ID prompt; creates the secret "my-app .env"
keynod run --env OPENAI_API_KEY="my-app .env/OPENAI_API_KEY" -- npm start
```

`keynod import` reads `NAME=value` lines (with `export`, comments, quotes and multi-line quoted values such as PEM keys) and stores each variable as a concealed field named after it. A name set twice keeps its last value; empty ones are skipped; `${...}` is stored as written, not expanded. It never prints a value, and it never deletes or rewrites the file: once nothing reads it, delete it yourself. It warns when the file is tracked by git or was committed before. A key that was ever committed, shared, or read by an AI agent isn't safe just because it moved into Keynod: rotate it with its provider.

## Claude Code Hooks

Hooks connect Claude Code to your iPhone: its permission prompts, questions and plan approvals come to the phone while you are away from the Mac. Install them once; they stay quiet until you turn on Remote Mode.

```bash
keynod hooks install     # or Keynod Settings -> Claude Code Hooks -> Install
keynod hooks status
keynod hooks uninstall   # removes only Keynod's entries; keeps a timestamped backup
```

Or install them as a Claude Code plugin, which also adds a skill that tells Claude to use `keynod list`, `run` and `inject` and never `get`:

```bash
claude plugin marketplace add OnurrUgur/keynod
claude plugin install keynod@keynod
```

The plugin calls the `keynod` you installed (`~/.local/bin/keynod`, else the first one on your `PATH`); it bundles no binary and makes no network calls. If `keynod hooks install` already added the hooks, the plugin's copies stay quiet so nothing asks twice; `keynod hooks uninstall` leaves just the plugin. Details: [`plugins/keynod`](plugins/keynod/README.md).

When **Remote Mode** is on:
- **`PermissionRequest`**: Tool approval prompts (e.g. `Bash`, `Write`) go to your iPhone with Face ID Allow / Deny, but only when the whole tool call fits the card (summary up to 300 characters, details up to 1,500). A longer one, such as most `Write` and `Edit` calls, stays on the Mac as Claude Code's own prompt, because Allow would cover text the phone never showed.
- **`PreToolUse` (`AskUserQuestion`, `ExitPlanMode`)**: Multi-choice questions and plan approvals render as interactive cards on your iPhone.
- **`Stop`**: When Claude finishes a turn with a question, reply directly from your iPhone to continue the session.

When Remote Mode is off, Keynod isn't running, the socket is held by a program that isn't Keynod, or `KEYNOD_HOOKS_OFF=1` is set, the hooks exit silently so Claude Code behaves normally.

Questions sent to the iPhone (the Bash command, Claude's last message) travel through iCloud and the push notification in readable text. Keynod replaces the secrets Key Catcher recognises with a marker before they leave the Mac, but that is best effort.

## Project Mapping (`keynod.toml`)

Put a `keynod.toml` next to your code and commit it. It holds no values, only which field goes into which variable:

```toml
# keynod.toml: which Keynod secrets this project uses. No values; safe to commit.
[env]
OPENAI_API_KEY = "OpenAI/Key"
STRIPE_SECRET_KEY = "Stripe/Live Key"

[files]
ASC_KEY_PATH = "App Store Connect/Private Key"   # a 0600 temp file; the variable holds its path
```

Then `keynod run -- npm start` (with no `--env` or `--file`) uses the nearest `keynod.toml` from the current folder up, stopping at your home folder. With `--env` or `--file`, the mapping isn't read: the command line means exactly what it says.

A mapping releases nothing until you allow it. A repository you clone could ship one asking for your Stripe key next to a script that sends it somewhere, so, like `direnv allow`:

- `keynod allow` prints what the file maps, then asks for Touch ID / Face ID. The dialog names the file and every reference in it. Run it in your own terminal: it is refused inside Claude Code, where an agent could have just edited the file.
- The allowance is for that file's real path and its exact contents (SHA-256). Any change, including a `git pull` that adds a line, needs a new `keynod allow`. `keynod deny` takes it away.
- Every `run` still asks as before, naming each field it releases; inside Claude Code, every time.

The allowed files are kept by the app in `allowed-maps.json`, sealed like `vault.json`: a list changed outside the app allows nothing.

## iPhone Face ID Approvals

```bash
# In Local.xcconfig: KEYNOD_TEAM_ID, KEYNOD_BUNDLE_PREFIX, KEYNOD_ICLOUD_CONTAINER (registered to your team),
# and KEYNOD_ENTITLEMENTS = Keynod/Keynod.entitlements
make install
make phone     # builds and installs KeynodPhone on your connected iPhone
```

1. Open **Keynod Settings → iPhone Approvals → Pair iPhone…** on your Mac.
2. Scan the QR code with Keynod on your iPhone, verify the 6-digit pairing code matches on both screens, and confirm with Touch ID.
3. Toggle **Remote Mode** from the Mac top bar, menu bar popover, or iPhone app when stepping away.

## Key Catcher

When enabled (default), Keynod watches the pasteboard change count (without recording any clipboard history) and shows a non-activating floating card whenever you copy an API key, token, JWT, or PEM private key — including Anthropic, OpenAI, OpenRouter, **fal.ai**, Groq, Perplexity, Replicate, Hugging Face, ElevenLabs, GitHub, AWS, Stripe, Slack, Google, Supabase, Resend, Linear, npm, PyPI, Figma, Sentry, PostHog, Doppler, and Telegram bot tokens. The shapes it knows are listed in [`Keynod/KeyCatcherRules.json`](Keynod/KeyCatcherRules.json); adding a provider is one entry and a test ([how](CONTRIBUTING.md#add-a-provider-to-key-catcher)).

## Security

See [SECURITY.md](SECURITY.md) for the threat model (what Keynod protects against and what it doesn't), the Keychain storage model, and the iPhone cryptography.

## License

[MIT](LICENSE)
