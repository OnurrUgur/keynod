<p align="center"><img src="docs/icon-256.png" width="128" height="128" alt="Keynod icon"></p>

# Keynod

**Your AI agent uses the key. It never sees it.**

Keynod is a free, open-source secret vault for macOS. Your API keys stay in the Mac's Keychain behind Touch ID, and AI coding agents (Claude Code, Codex, Cursor and others) use them through `keynod run` without reading them. You approve each use with Touch ID, or with Face ID on your iPhone. No server, no account, no subscription.

[Website](https://xsphyrex.com/keynod/) · [Download](https://github.com/OnurrUgur/keynod/releases/latest) · [What's new](CHANGELOG.md) · [Commands](docs/commands/README.md) · [Compared with others](docs/compare.md) · [Security model](SECURITY.md)

**Help wanted: add support for your favorite API provider.** New contributors are welcome. Choose a small, independently testable Key Catcher task: [GitLab](https://github.com/OnurrUgur/keynod/issues/57), [Supabase](https://github.com/OnurrUgur/keynod/issues/58), [Notion](https://github.com/OnurrUgur/keynod/issues/59), [Vercel](https://github.com/OnurrUgur/keynod/issues/60), or [Cloudflare](https://github.com/OnurrUgur/keynod/issues/61). Each task has a documented scope and a clear test-fixture requirement. No live API key or paid Apple Developer account needed. [Browse starter issues](https://github.com/OnurrUgur/keynod/contribute) · [First contribution guide](CONTRIBUTING.md#your-first-contribution).

<!-- A recording of 10 to 15 seconds belongs here instead of the banner: Claude runs a command, Touch ID names it, the output says <concealed>. -->
<p align="center">
  <a href="https://xsphyrex.com/keynod/">
    <img src="docs/banner.png" width="760" alt="Keynod: Your AI agent uses the key. Never sees it. Touch ID / Face ID per command.">
  </a>
</p>

## Install

You need a Mac with macOS 14 or later. Approvals use Touch ID, or your login password on a Mac without a sensor or with the lid closed. Face ID on an iPhone needs both apps built from source with your own Apple Developer team.

- **Download** (Mac only): get `Keynod-<version>.dmg` from [Releases](https://github.com/OnurrUgur/keynod/releases/latest), signed with Developer ID and notarized by Apple. Drag Keynod to Applications and open it: a short checklist, **Set Up Keynod**, links the `keynod` command, lets you try it with a test secret and shows how to tell your agent. To link the command by hand instead: `mkdir -p ~/.local/bin && ln -sf /Applications/Keynod.app/Contents/MacOS/Keynod ~/.local/bin/keynod`. It is built from the tagged commit and signed on the maintainer's Mac; the signing certificate is not stored in GitHub ([how releases are made](docs/RELEASING.md)).
- **From source** (everything, including the iPhone app): Xcode 16+, XcodeGen and an Apple Developer Team ID.

  ```bash
  git clone https://github.com/OnurrUgur/keynod.git && cd keynod
  cp Local.xcconfig.example Local.xcconfig    # set KEYNOD_TEAM_ID, KEYNOD_BUNDLE_PREFIX, KEYNOD_ENTITLEMENTS
  make install                                # builds, copies to /Applications, links ~/.local/bin/keynod
  keynod list                                 # "no secrets" means it works
  ```

No paid Apple Developer account? `make dev` builds a development build with a free Apple ID, with a vault of its own: see [CONTRIBUTING.md](CONTRIBUTING.md#running-it-without-a-paid-apple-developer-account).

Step by step, the iPhone build, moving between builds and uninstalling: [docs/install.md](docs/install.md).

## In 30 seconds

```bash
keynod secret add --title "OpenAI" --concealed "Key"       # you type the key once; it goes into the Keychain
keynod run --env OPENAI_API_KEY="OpenAI/Key" -- npm test    # Touch ID shows this exact command, then it runs with the key
```

Your agent writes the second line and never sees the key. In output it captures, the key shows as `<concealed>`.

## Features

- **Touch ID vault**: API keys, logins and `.p8` or private-key files in the Mac's Data Protection Keychain. Each use asks for Touch ID and names the program, its arguments, the folder and the caller.
- **Recent Approvals**: the app lists what the `keynod` command asked you to approve, when, for which secrets, from which folder and caller, and how it ended. Kept only on this Mac, with no values, command lines or output.
- **Keys go to commands, not to the chat**: [`keynod run`](docs/commands/run.md) puts them in environment variables or `0600` temporary files, [`keynod inject`](docs/commands/inject.md) writes a file you can git-ignore, and captured output is masked.
- **Face ID on your iPhone**: approve from the phone over your private iCloud, signed end to end. There is no Keynod server. [Set it up](#iphone-face-id-approvals).
- **A missing key, without the chat**: an agent can ask for a key you haven't stored. You type it into Keynod's own window or decline, and the agent hears only `stored`, `declined` or `timed out`.
- **MCP server**: [`keynod mcp`](docs/mcp.md) lets Claude Code or any MCP client list secrets by name, ask you for a missing one and run commands with them. No tool returns a value, and every run asks unless you let that one repeat.
- **Claude Code plugin and hooks**: Claude's permission prompts, questions and plan approvals come to your iPhone while you're away (Remote Mode), and a skill teaches Claude to use Keynod. [Install it](#claude-code).
- **Key Catcher**: copy an API key and a small card offers to save it to the Vault. It knows 27 key shapes (OpenAI, Anthropic, GitHub, AWS, Stripe and more). [Details](#key-catcher).
- **Find the keys already lying around**: [`keynod scan`](docs/commands/scan.md) looks through your project, shell profiles, agent settings and Claude's transcripts, and shows what and where, never a value.
- **Move a `.env` in one step**: [`keynod import .env --map`](docs/commands/import.md) stores every variable as a concealed field, with one approval, and writes the `keynod.toml` that names them. `--check` says when the `.env` can go.
- **A mapping file per project**: commit a [`keynod.toml`](docs/commands/allow.md) that says which key goes into which variable (no values), allow it once with `keynod allow`, then `keynod run -- npm start`. It works in the repository's [git worktrees](docs/commands/allow.md#git-worktrees) too, with no `.env` to copy.
- **Your vault is yours to move**: **Export Vault…** writes one encrypted file with a password you choose, and **Import Vault…** reads it on another Mac.
- **Any agent that runs shell commands**: Claude Code, Codex, Cursor, Gemini CLI, Antigravity. [How](#with-ai-coding-agents).
- **Ask your iPhone from a script**: [`keynod decide`](docs/commands/decide.md) for a yes/no or a choice, `keynod code` for a verification code.

Masking and the Claude Code guard catch accidents; they don't stop a command you approved from using the key however it likes. [SECURITY.md](SECURITY.md) says exactly what is and isn't protected.

## Commands

| Command | What it does |
| --- | --- |
| [`keynod list`](docs/commands/list.md) | Secrets and their field labels; never a concealed value |
| [`keynod secret add` / `delete`](docs/commands/secret.md) | Create a secret (the key typed without echo), or delete one |
| [`keynod secret request`](docs/commands/secret.md#request) | For agents: ask you for a missing key, which you type into Keynod's window |
| [`keynod import .env`](docs/commands/import.md) | Store a `.env` file's variables as one new secret |
| [`keynod scan`](docs/commands/scan.md) | Find keys that sit in files in plain text: what and where, never a value |
| [`keynod run`](docs/commands/run.md) | Run a command with secrets in its environment or in temporary files |
| [`keynod allow` / `deny`](docs/commands/allow.md) | Trust a project's `keynod.toml`, or take that trust back |
| [`keynod inject`](docs/commands/inject.md) | Write one secret to a `0600` file |
| [`keynod mapping`](docs/commands/allow.md#checking-a-mapping) | Which `keynod.toml` applies here and whether it is allowed (changes nothing) |
| [`keynod get --reveal`](docs/commands/get.md) | Print a value in your own terminal (refused to agents) |
| [`keynod decide` / `code`](docs/commands/decide.md) | Ask your paired iPhone from a script |
| [`keynod hooks`](docs/commands/hooks.md) | Install, remove or check the Claude Code hooks |
| [`keynod mcp`](docs/mcp.md) | MCP server for agents: list secrets, ask you for a missing one, run commands; never a value |

A secret is named as `"<secret>/<field>"`, like `"OpenAI/Key"`. More on references and approvals: [docs/commands](docs/commands/README.md).

## With AI coding agents

The agent never needs to see a secret: it names the secret, Keynod asks you, and the value goes straight into the command.

### Claude Code

Install the plugin. It adds the [hooks](#claude-code-hooks-and-remote-mode) and a skill that tells Claude to use `keynod list`, `run` and `inject`, never `get`:

```bash
claude plugin marketplace add OnurrUgur/keynod
claude plugin install keynod@keynod
```

The plugin calls the `keynod` you installed (`~/.local/bin/keynod`, else the first one on your `PATH`); it bundles no binary and makes no network calls. If you'd rather not use plugins, `keynod hooks install` adds the same hooks to `~/.claude/settings.json`; with both, the plugin's copies stay quiet so nothing asks twice. Details: [`plugins/keynod`](plugins/keynod/README.md).

To give Claude proper tools instead of shell commands, add the MCP server too: `claude mcp add --scope user keynod -- "$(command -v keynod)" mcp` ([docs/mcp.md](docs/mcp.md)).

### Codex

The same plugin runs in Codex (CLI and desktop app), unchanged:

```bash
codex plugin marketplace add OnurrUgur/keynod
codex plugin add keynod@keynod
```

Codex asks you once to trust the plugin's hooks (in the desktop app: **Settings → Hooks**). From then on, while [Remote Mode](#claude-code-hooks-and-remote-mode) is on, Codex's permission prompts come to your iPhone, and so does a finished turn that ends with a question. The card says "Codex", and Allow needs Face ID. Questions and plan approvals on the iPhone are for Claude Code only.

### Other agents

Paste this into the file your agent reads for instructions: `AGENTS.md` for Codex and most others, `GEMINI.md` or Antigravity's rules for Gemini-based agents (or `CLAUDE.md` if you don't use the plugin).

```markdown
## Secrets (Keynod)
- API keys and credentials live in Keynod. Run `keynod list` to see what exists: names, field labels and non-secret values only.
- Use a secret without reading it: `keynod run --env VAR="<secret>/<field>" -- <command>`, or write it to a git-ignored file with `keynod inject "<secret>/<field>" --to <path>`. The user approves each use with Touch ID.
- Never print or read secret values, never use `keynod get`, and never paste a key into the chat or a file that is committed.
- If more than one secret could fit, ask the user which one. If none does, run `keynod secret request --title "<Service>" --reason "<why>"`: the user types the key into a Keynod window, or declines. Give that command 10 minutes.
```

The same for every agent: the approval names the exact command, and captured output is masked. Inside Claude Code every `run` and `inject` asks again, because an agent can change what an approved command reads (a script, a `Makefile`) and run it once more. When that gets tiring, for a test suite say, choose **Allow Repeats…** on the run in Recent Approvals: that exact command then runs without asking for 5 to 60 minutes. Commands an agent starts through [`keynod mcp`](docs/mcp.md) are treated the same way, whichever client started the server. Outside those, the identical command from the same shell may repeat for 5 minutes without asking; other agents' shell commands aren't recognised, so they get that window too. Only Claude Code and `keynod mcp` get the guard that refuses `keynod get --reveal` and `keynod allow`; with other agents' shell commands, the instruction above is what keeps them away from `get`.

## Claude Code hooks and Remote Mode

The hooks (from the plugin, also in [Codex](#codex), or from `keynod hooks install`) stay quiet until you turn on **Remote Mode**. Then:

- **`PermissionRequest`**: tool approval prompts (e.g. `Bash`, `Write`) go to your iPhone with Face ID Allow / Deny, but only when the whole tool call fits the card (summary up to 300 characters, details up to 1,500). A longer one, such as most `Write` and `Edit` calls, stays on the Mac as the agent's own prompt, because Allow would cover text the phone never showed.
- **`PreToolUse` (`AskUserQuestion`, `ExitPlanMode`)**: multiple-choice questions and plan approvals become cards on your iPhone.
- **`Stop`**: when Claude finishes a turn with a question, you reply from your iPhone and the session carries on.

When Remote Mode is off, Keynod isn't running, the socket is held by a program that isn't Keynod, or `KEYNOD_HOOKS_OFF=1` is set, the hooks exit silently so Claude Code behaves normally.

Questions sent to the iPhone (the Bash command, Claude's last message) travel through iCloud and the push notification in readable text. Keynod replaces the secrets Key Catcher recognises with a marker before they leave the Mac, but that is best effort.

## iPhone Face ID approvals

Build both apps from source with the iPhone entitlements ([docs/install.md](docs/install.md#with-the-iphone-app)), then:

1. Open **Keynod Settings → iPhone Approvals → Pair iPhone…** on your Mac.
2. Scan the QR code with Keynod on your iPhone, check that the 6-digit pairing code matches on both screens, and confirm with Touch ID.
3. Turn on **Remote Mode** from the Mac's menu bar or the iPhone app when you step away.

One iPhone can approve for several Macs signed in to the same iCloud account: on the iPhone choose **⋯ → Pair Another Mac…** and scan the other Mac's code. Each Mac has its own Remote Mode switch there, and every request names the Mac it came from.

## Key Catcher

When enabled (the default), Keynod watches the pasteboard's change count, without recording any clipboard history, and shows a small card that doesn't take focus whenever you copy an API key, token, JWT or PEM private key: Anthropic, OpenAI, OpenRouter, fal.ai, Groq, Perplexity, Replicate, Hugging Face, ElevenLabs, GitHub, AWS, Stripe, Slack, Google, Supabase, Resend, Linear, DigitalOcean, npm, PyPI, Figma, Sentry, PostHog, Doppler and Telegram bot tokens. The shapes are listed in [`Keynod/KeyCatcherRules.json`](Keynod/KeyCatcherRules.json); adding a provider is one entry and a test ([how](CONTRIBUTING.md#add-a-provider-to-key-catcher)).

## Compared with other tools


`op run`, varlock, dotenvx and fnox also keep keys out of a plain `.env`. Keynod is for one person on a Mac whose agents run commands: each approval names the exact command, on the Mac or on your iPhone, with no account and no server. On Linux or Windows, for a team, or in CI, another one fits better: [docs/compare.md](docs/compare.md) says which.

## Security

[SECURITY.md](SECURITY.md) has the threat model (what Keynod protects against and what it doesn't), the Keychain storage model and the iPhone cryptography. Please report vulnerabilities privately through GitHub Security Advisories.

## Contributing

Small pull requests land fastest: [CONTRIBUTING.md](CONTRIBUTING.md). Coding agents read [AGENTS.md](AGENTS.md). Releases: [docs/RELEASING.md](docs/RELEASING.md).

## License

[MIT](LICENSE)
