<p align="center"><img src="docs/icon-256.png" width="128" height="128" alt="Keynod icon"></p>

# Keynod — open-source API key vault and MCP server for macOS

**Keep API keys out of AI agent chats and plain-text .env files.**

Keynod is a free, open-source macOS secrets manager for AI coding agents such as Claude Code, Codex, Cursor and Google Antigravity. Store API keys in the Mac's Data Protection Keychain, run a command with a reference instead of copying a raw credential, and approve its use with Touch ID or your login password. A local Model Context Protocol (MCP) server supplies tools for approved commands. Optional iPhone Face ID approvals require both apps built from source with your own Apple Developer team. No Keynod account, subscription or hosted secret vault.

Keynod reduces accidental exposure; it cannot prevent a command you approve from reading or misusing the secret it receives. Read the [security model](SECURITY.md) before approving anything.

[Website](https://xsphyrex.com/keynod/) · [Download](https://github.com/OnurrUgur/keynod/releases/latest) · [What's new](CHANGELOG.md) · [Commands](docs/commands/README.md) · [Compared with others](docs/compare.md) · [Security model](SECURITY.md)

[Connect an agent](docs/mcp.md) · [Quick start](#quick-start-with-a-fake-key) · [Frequently asked questions](#frequently-asked-questions) · [Maintainer discovery checklist](docs/discovery.md)

## Install

You need a Mac with macOS 14 or later. Approvals use Touch ID, or your login password on a Mac without a sensor or with the lid closed. Face ID on an iPhone needs both apps built from source with your own Apple Developer team.

- **Download** (Mac only): get `Keynod-<version>.dmg` from [Releases](https://github.com/OnurrUgur/keynod/releases/latest), signed with Developer ID and notarized by Apple. Drag Keynod to Applications and open it: a short checklist, **Set Up Keynod**, links the `keynod` command, lets you try it with a test secret and shows how to tell your agent. You can also [link the command by hand](docs/install.md#from-a-release-mac-only). It is built from the tagged commit and signed on the maintainer's Mac; the signing certificate is not stored in GitHub ([how releases are made](docs/RELEASING.md)).
- **From source** (everything, including the iPhone app): Xcode 16+, XcodeGen, Python 3 and an Apple Developer Team ID.

  ```bash
  git clone https://github.com/OnurrUgur/keynod.git && cd keynod
  python3 scripts/resolve-verqod.py --locked  # fetches the pinned Verqod source next to this folder
  cp Local.xcconfig.example Local.xcconfig    # set KEYNOD_TEAM_ID, KEYNOD_BUNDLE_PREFIX, KEYNOD_ENTITLEMENTS
  make install                                # builds, copies to /Applications, links ~/.local/bin/keynod
  keynod list                                 # "no secrets" means it works
  ```

The published app updates itself with [Verqod](https://github.com/OnurrUgur/verqod), an open-source Swift update library; a build from source doesn't. `resolve-verqod.py` downloads the exact pinned Verqod commit next to your Keynod checkout ([details](docs/RELEASING.md#verqod-source-resolution)).

No paid Apple Developer account? `make dev` builds a development build with a free Apple ID, with a vault of its own: see [CONTRIBUTING.md](CONTRIBUTING.md#running-it-without-a-paid-apple-developer-account).

Step by step, the iPhone build, moving between builds and uninstalling: [docs/install.md](docs/install.md).

## Quick start with a fake key

1. Download the signed DMG, drag Keynod into Applications, and open it. From v0.6.0 on, Keynod offers new versions itself; v0.5.0 and older need the new DMG once.
2. Open **Set Up Keynod** from the menu and link the `keynod` command. Complete its built-in synthetic test first. Alternatively, in your own terminal:

   ```bash
   keynod secret add --title "Keynod demo" --concealed "Key"
   # Type a made-up value such as demo-only-not-a-real-key when prompted.
   keynod run --env DEMO_TOKEN="Keynod demo/Key" -- /usr/bin/printenv DEMO_TOKEN | cat
   ```

   Approve the exact command. Captured output should contain `<concealed>`, not the fake value. Try again in a separate shell and deny the approval; the command should not run. **Never run this demonstration with a production credential.**
3. Connect your local coding agent using its [MCP setup instructions](docs/mcp.md). Have it list secrets by name and run the same harmless test; you should see the exact approval in Keynod. Keep the real keys out of chat. Remove the demo secret after testing.

For a real deployment command, replace the reference and the command with your own. Review its program, arguments and folder before approving.

## Features

- **Touch ID vault**: API keys, logins and `.p8` or private-key files in the Mac's Data Protection Keychain. Approvals show the program, arguments, folder and caller; documented repeat rules may permit a previously approved exact command without another prompt.
- **Recent Approvals**: the app lists what the `keynod` command asked you to approve, when, for which secrets, from which folder and caller, and how it ended. Kept only on this Mac, with no values, command lines or output.
- **Keys go to commands, not to the chat**: [`keynod run`](docs/commands/run.md) puts them in environment variables or `0600` temporary files, [`keynod inject`](docs/commands/inject.md) writes a file you can git-ignore, and captured output is masked.
- **Face ID on your iPhone**: approve from the phone over your private iCloud, signed end to end. There is no Keynod server. [Set it up](#iphone-face-id-approvals).
- **A missing key, without the chat**: an agent can ask for a key you haven't stored. You type it into Keynod's own window or decline, and the agent hears only `stored`, `declined` or `timed out`.
- **MCP server**: [`keynod mcp`](docs/mcp.md) lets Claude Code or any MCP client list secrets by name, ask you for a missing one and run commands with them. No tool returns a value, and every run asks unless you let that one repeat.
- **Claude Code plugin and hooks**: Claude's permission prompts, questions and plan approvals come to your iPhone while you're away (Remote Mode), and a skill teaches Claude to use Keynod. [Install it](#claude-code).
- **Key Catcher**: copy an API key and a small card offers to save it to the Vault. It recognises common key and token formats (OpenAI, Anthropic, GitHub, AWS, Stripe and more). [Details](#key-catcher).
- **Find the keys already lying around**: [`keynod scan`](docs/commands/scan.md) looks through your project, shell profiles, agent settings and Claude's transcripts, and shows what and where, never a value.
- **Move a `.env` in one step**: [`keynod import .env --map`](docs/commands/import.md) stores every variable as a concealed field, with one approval, and writes the `keynod.toml` that names them. `--check` says when the `.env` can go.
- **A mapping file per project**: commit a [`keynod.toml`](docs/commands/allow.md) that says which key goes into which variable (no values), allow it once with `keynod allow`, then `keynod run -- npm start`. It works in the repository's [git worktrees](docs/commands/allow.md#git-worktrees) too, with no `.env` to copy.
- **Your vault is yours to move**: **Export Vault…** writes one encrypted file with a password you choose, and **Import Vault…** reads it on another Mac.
- **Any agent that runs shell commands**: Claude Code, Codex, Cursor, Gemini CLI, Antigravity. [How](#with-ai-coding-agents).
- **Stay Awake**: keep the Mac awake for unattended work, for 15 minutes, overnight or until a time you pick, also with the lid closed. [How it works, setup and limits](docs/stay-awake.md).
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

The agent names the secret, Keynod asks you, and the value goes into the approved command. Use the built-in MCP server on **the Mac where Keynod runs**, not a remote cloud runtime. Client-specific instructions and current verification status are in [MCP setup](docs/mcp.md).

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

For MCP tools in Codex CLI or its desktop host, add the local server too:

```bash
codex mcp add keynod -- "$(command -v keynod)" mcp
```

See [Codex MCP setup and timeouts](docs/mcp.md#codex).

### Claude Desktop and Antigravity

Both can configure local stdio MCP servers. Follow the [client-specific steps](docs/mcp.md), including the absolute path to the `keynod` CLI symlink, connection checks, a fake-key approval/denial test and the limitations of cloud sessions. Keynod does not provide a public remote MCP endpoint.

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

When enabled (the default), Keynod watches the pasteboard's change count, without recording any clipboard history, and shows a small card that doesn't take focus whenever you copy an API key, token, JWT or PEM private key: Anthropic, OpenAI, OpenRouter, fal.ai, Groq, Perplexity, Replicate, Hugging Face, ElevenLabs, GitHub, GitLab (access tokens), AWS, Stripe, Slack, Google, Supabase (access tokens and secret API keys), Resend, Linear, Notion (API tokens), DigitalOcean, Cloudflare (user and account API tokens), npm, Vercel (personal access tokens), PyPI, Figma, Sentry, PostHog, Doppler and Telegram bot tokens. It matches the documented shapes of these, not every credential a provider issues, and doesn't check whether a key works. The shapes are listed in [`Keynod/KeyCatcherRules.json`](Keynod/KeyCatcherRules.json); adding a provider is one entry and a test ([how](CONTRIBUTING.md#add-a-provider-to-key-catcher)).

## Compared with other tools


`op run`, varlock, dotenvx and fnox also keep keys out of a plain `.env`. Keynod is for one person on a Mac whose agents run commands: each approval names the exact command, on the Mac or on your iPhone, with no account and no server. On Linux or Windows, for a team, or in CI, another one fits better: [docs/compare.md](docs/compare.md) says which.

## Frequently asked questions

- **Does Keynod work on Windows, Linux or a cloud VM?** No local macOS Keychain access is available there. Use Keynod on macOS 14+, with a local client process on the same Mac.
- **Is Keynod an alternative to a .env file?** For local commands, `keynod run` can provide environment variables without storing raw keys in a plaintext project file. A reviewed `keynod.toml` maps names, not values.
- **Does an approved command have access to the secret?** Yes. That is how it uses the key. Output masking and the MCP tool boundaries reduce accidental exposure, not malicious command behavior.
- **Does the downloaded Mac app include iPhone approvals?** No. iPhone approvals need both apps signed with the same Apple Developer team and CloudKit container.
- **Will it update automatically?** Since v0.6.0 it looks for a new version once a day and shows it in its menu, but installs nothing without your click. You can turn the daily check off in Settings. From v0.5.0 or older, download the new signed DMG once and replace the app.

## Security

[SECURITY.md](SECURITY.md) has the threat model (what Keynod protects against and what it doesn't), the Keychain storage model and the iPhone cryptography. Please report vulnerabilities privately through GitHub Security Advisories.

## Community coverage and contributor directory

- [AI You Can Use, issue #21](https://aiyoucanuse.substack.com/p/open-web-agents-from-ai2-and-a-coding) — featured Keynod among its three highlighted tools on December 3, 2026.
- [Next in AI, issue #316](https://www.linkedin.com/pulse/next-ai-issue-316-sam-ghosh-ze9bf) — included Keynod in its launch roundup.
- [Up For Grabs](https://up-for-grabs.net/) — lists Keynod in its contributor directory ([catalog entry](https://github.com/up-for-grabs/up-for-grabs.net/blob/gh-pages/_data/projects/Keynod.yml)); see the [good first issues](https://github.com/OnurrUgur/keynod/labels/good%20first%20issue).

## Contributing

Small pull requests land fastest: [CONTRIBUTING.md](CONTRIBUTING.md). Coding agents read [AGENTS.md](AGENTS.md). Releases: [docs/RELEASING.md](docs/RELEASING.md).

## License

[MIT](LICENSE)
