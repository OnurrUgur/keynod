# Keynod MCP server

`keynod mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server built into the `keynod` command. It lets Claude Code (or another MCP client) find your secrets by name and run approved commands with them without passing raw key values as tool arguments or direct tool results. An approved command can still misuse or intentionally reveal its environment.

It provides no tool that directly returns a value. A command you approve still receives it and can misuse it; output masking is a guardrail, not confinement. Every command it runs goes through `keynod run`, with the same approval, the same checks in the app, and the same output masking.

## Set it up

Install Keynod and use **Set Up Keynod** to link the CLI at `~/.local/bin/keynod` (see the [install guide](install.md)). Confirm `command -v keynod` points to that CLI link. Use its absolute path, including the lowercase `keynod` name; do not replace it with the GUI app's differently named executable. The client starts `keynod mcp` as a local **stdio** server, on the same Mac.

| Local client | Configuration | Current evidence |
| --- | --- | --- |
| Claude Code | CLI, or a trusted project .mcp.json | Published v0.5.0 and unsigned preview: actual local CLI list reported Connected in isolated HOME; approval/cancellation not run. |
| Codex CLI / desktop local host | CLI, or config.toml | Published v0.5.0 and unsigned preview: actual local CLI add/list enabled in isolated HOME; tool execution/approval not run. |
| Grok Build, formerly Cursor (local editor / Agents Window) | `~/.cursor/mcp.json` | Config shape checked against the official documentation only; live client/approval test pending. |
| Claude Desktop (local MCP) | Developer config JSON | Standard local stdio config documented by MCP; live client/approval test pending. |
| Google Antigravity App / CLI / IDE | MCP CLI or config JSON | Published v0.5.0 and unsigned preview: actual Antigravity CLI add/list enabled in isolated HOME; tool execution/approval and App/IDE not run. |
| Gemini CLI (local MCP) | CLI (`gemini mcp add`, user scope) | Documentation only; runtime unverified unless actually tested. |
| OpenCode v2 (local MCP) | CLI or `mcp.servers` config | Documentation only; local macOS connection/approval unverified unless actually tested. |
| Remote cloud-only session, Windows, Linux | Not supported | No local macOS Keychain or approval app on that machine. |

The published v0.5.0 DMG matched the GitHub API release asset digest and passed signature/Gatekeeper checks. Its local CLI and the unsigned development candidate both passed raw MCP initialization/four-tool listing and local client setup smoke checks in isolated environments (28 December 2026). No real vault, live credential or tool invocation was used. The development candidate is not a published release, and this evidence does not prove client-specific UI, timeouts or approval/cancellation behavior. Verify each local client with the harmless test below before connecting a real secret.

### Claude Code

```bash
claude mcp add --scope user keynod -- "$(command -v keynod)" mcp
```

For a trusted single project, use a `.mcp.json` at its root instead:

```json
{
  "mcpServers": {
    "keynod": {
      "command": "/Users/YOUR_NAME/.local/bin/keynod",
      "args": ["mcp"]
    }
  }
}
```

Replace `YOUR_NAME` with your actual username, or use the absolute path printed by `command -v keynod`. Do not commit a machine-specific config with your username. Restart Claude Code and check `/mcp` lists `keynod` as connected. See [Claude Code MCP documentation](https://code.claude.com/docs/en/mcp).

### Codex

```bash
codex mcp add keynod -- "$(command -v keynod)" mcp
codex mcp list
```

In `~/.codex/config.toml`, existing Codex local hosts share this MCP configuration. Edit the existing Keynod table (do not create duplicate tables):

```toml
[mcp_servers.keynod]
command = "/Users/YOUR_NAME/.local/bin/keynod"
args = ["mcp"]
tool_timeout_sec = 600
```

Confirm the path and connection in the desktop MCP settings or CLI list; restart the local session as needed. See [OpenAI's MCP guide](https://learn.chatgpt.com/docs/extend/mcp?surface=cli). This is separate from the Keynod plugin/hook integration.

### Grok Build (formerly Cursor)

This is for the editor and the Agents Window on the same Mac as Keynod. Open `~/.cursor/mcp.json`, or create it if it doesn't exist, and merge this entry into the existing `mcpServers` object. Do not overwrite other servers.

```json
{
  "mcpServers": {
    "keynod": {
      "type": "stdio",
      "command": "/Users/YOUR_NAME/.local/bin/keynod",
      "args": ["mcp"]
    }
  }
}
```

Replace the path with the one printed by `command -v keynod`. For a single trusted project you can use `.cursor/mcp.json` in the project instead, but do not commit a machine-specific config with your username.

Open **Customize** in the sidebar and check that `keynod` is there and turned on. Its tools are listed under **Available Tools** in the chat. Grok Build asks before it uses an MCP tool by default; keep it that way for Keynod instead of adding its tools to an allowlist. Then run the [fake-key test](#first-connection-and-fake-key-smoke-test).

To remove Keynod, delete only the `keynod` entry from the file.

Hosted Cloud Agents don't read `~/.cursor/mcp.json` and can't reach the vault on your Mac. See the [official MCP configuration guide](https://docs.grok.com/build/agents-window/mcp#configuration-locations).

### Claude Desktop

In Claude Desktop, go to **Settings → Developer → Edit Config**, and merge the following entry into the existing `mcpServers` object in `~/Library/Application Support/Claude/claude_desktop_config.json`. Do not overwrite other servers.

```json
{
  "mcpServers": {
    "keynod": {
      "command": "/Users/YOUR_NAME/.local/bin/keynod",
      "args": ["mcp"]
    }
  }
}
```

Replace the path, quit and reopen Claude Desktop, and verify it lists the Keynod tools. See the [official local MCP connection guide](https://modelcontextprotocol.io/docs/develop/connect-local-servers).

### Google Antigravity

For Antigravity CLI:

```bash
agy mcp add --type stdio keynod "$(command -v keynod)" mcp
agy mcp list
```

For the App or IDE, open the MCP Servers panel under Customizations (if needed switch the interface to Software Engineering). Use the configuration file path shown in its MCP settings, typically `~/.gemini/config/mcp_config.json`. Merge the entry into the existing `mcpServers` object:

```json
{
  "mcpServers": {
    "keynod": {
      "command": "/Users/YOUR_NAME/.local/bin/keynod",
      "args": ["mcp"],
      "timeoutSeconds": 600
    }
  }
}
```

Reload the MCP panel and confirm connected status and the expected tools. See [Google's official MCP documentation](https://antigravity.google/docs/mcp/).

### Gemini CLI

This is for Gemini CLI on the same Mac as Keynod (local stdio). Add Keynod with an explicit user scope and the absolute lowercase `keynod` CLI path:

```bash
gemini mcp add --scope user keynod -- "$(command -v keynod)" mcp
gemini mcp list
```

To remove only Keynod (same scope), run:

```bash
gemini mcp remove --scope user keynod
```

A local stdio server may show `Disconnected` in an untrusted folder. Only trust a folder that you already know and trust. Do not use the server `--trust` flag or `trust: true`; they bypass Gemini CLI's own tool confirmations.

This setup is documented only here (runtime unverified unless you test it). A connection-list result does not prove tool execution, approval, or cancellation. For a safe local check, use the [fake-key smoke test](#first-connection-and-fake-key-smoke-test) with a synthetic secret.

See the [official Gemini CLI MCP documentation](https://geminicli.com/docs/tools/mcp-server/#managing-mcp-servers-with-gemini-mcp).

### OpenCode v2

This is for OpenCode v2 on the same Mac as Keynod (local stdio). Add Keynod globally with the absolute lowercase `keynod` CLI path:

```bash
opencode mcp add keynod --global -- "$(command -v keynod)" mcp
opencode mcp list
```

The path must point to the `keynod` CLI link (lowercase), not the GUI app executable.

If you edit config directly, use the current v2 `mcp.servers` shape with `type: "local"` and an executable/argument array. Keep other configured servers in place and do not commit a personal machine path or credentials:

```json
{
  "mcp": {
    "servers": {
      "keynod": {
        "type": "local",
        "command": ["/Users/YOUR_NAME/.local/bin/keynod", "mcp"]
      }
    }
  }
}
```

Replace the path with the absolute path printed by `command -v keynod`. To remove Keynod, delete only the `keynod` entry from `mcp.servers` (leave other servers unchanged).

This setup is documented only here. Local macOS only; the client connection and approval flow are unverified unless you test it. For a safe local check, use the [fake-key smoke test](#first-connection-and-fake-key-smoke-test) with a synthetic secret.

See the [OpenCode MCP documentation](https://opencode.ai/docs/mcp-servers/).

### First connection and fake-key smoke test

In your own terminal or Keynod window, add **Keynod demo/Key** with a made-up value (see [quick start](../README.md#quick-start-with-a-fake-key)). Never use a real credential for this test.

1. Ask the local agent to call `list_secrets` with query `Keynod demo`. It should return the reference, not the value.
2. Ask it to call `run_with_secrets` with the following arguments. Verify the exact command in the biometric prompt; approve only this fake-key test:

   ```json
   {
     "command": ["/usr/bin/printenv", "DEMO_TOKEN"],
     "env": {"DEMO_TOKEN":"Keynod demo/Key"}
   }
   ```

   Expected captured output: `<concealed>`.
3. Repeat from a new session if available; deny the approval. Confirm no command runs and the client reports denial. Cancel a pending test request and verify its dialog closes. If your client times out first, allow up to 600 seconds where its settings support it.
4. Remove the synthetic test secret yourself; do not ask agents to delete or reveal secrets.

The server starts the app only when it needs it. Local tool setup does not grant a cloud service direct access to the Mac vault. Each approved command can exercise the secret's permissions, including network operations; read what you approve.

## Tools

| Tool | What it does |
|---|---|
| `list_secrets` | Titles, ids, tags, descriptions and field names, with a `"<secret>/<field>"` reference for each field. Optional `query` (every word must match; `#tag` matches a tag). |
| `request_secret` | Asks you for a key that isn't in Keynod yet: `title`, optional `field` (default `Key`) and `reason`. You type it into a Keynod window on your Mac, or decline. The answer is only `stored "<title>/<field>"`, `declined` or `timed out`. |
| `run_with_secrets` | Runs `command` (an array: program, then arguments; no shell) with `env` and `files` filled from Keynod. Optional `cwd` and `timeout_seconds` (default 300, at most 3600). |
| `mapping_status` | Which `keynod.toml` applies to a folder, what it maps, and whether you allowed it (in a git worktree, also through its main checkout). |

### Naming secrets

`list_secrets` returns metadata, not values: titles, ids, tags, descriptions and field names. That metadata is not confidential — a connected agent sees it, so treat a name the way you would treat anything else that can end up in a chat transcript.

Pick names that help you find the right secret without saying more than that, like `OpenAI/Key` or `Billing test/Key`. Keep customer identifiers, sensitive project names, account numbers and any part of the value itself out of titles, descriptions, tags and field names. The value stays concealed either way; the name is the part the agent sees.

### What none of them do

- **Return a value.** `list_secrets` returns no value at all, not even a plain (non-concealed) field. A key that Key Catcher recognises in a description is replaced before it is listed or searched.
- **Add a secret without you typing it in Keynod's own window.** `request_secret` opens that window and learns only how it ended: not the value, its length or its shape. A title that exists already is refused, so it can't replace a key.
- **Read, change, delete or import a secret, or allow a mapping.** There is no tool for it, and `run_with_secrets` refuses to start `keynod` itself, under any name. `keynod get` and `keynod allow` are refused anyway whenever Claude Code is the caller.

## What a run looks like

Claude calls `run_with_secrets` with, for example:

```json
{
  "command": ["npm", "test"],
  "env": { "OPENAI_API_KEY": "OpenAI/Key" }
}
```

The server starts this in its own process:

```
keynod run --env OPENAI_API_KEY=OpenAI/Key -- npm test
```

1. Keynod asks you to approve it, with Touch ID on your Mac or Face ID on your iPhone (Remote Mode). The dialog shows the real program, its arguments, the folder, the fields, and who is asking: `claude ← keynod mcp`. Because the command came through MCP, every run asks regardless of the MCP client; there is no default 5-minute repeat window. You can let one exact run repeat for some minutes, from Recent Approvals in the app ([how](commands/run.md#letting-a-run-repeat)).
2. The command runs with the values in its environment (or, for `files`, in `0600` temporary files whose paths are in the variables).
3. Its output goes back to Claude with each value, and its base64, base64url, URL-encoded, hex and JSON-string forms, replaced with `<concealed>`. Keys that Key Catcher recognises are replaced too. Long output is cut in the middle (the first and last 32 KB are kept).

With neither `env` nor `files`, the variables come from the project's `keynod.toml`, which you must have allowed in your own terminal with `keynod allow`. Claude can check with `mapping_status`, and you can with `keynod mapping`.

`timeout_seconds` covers the whole run, including the time you take to approve. When it runs out, or Claude cancels the call, the command and everything it started get SIGTERM, then SIGKILL 5 seconds later.

The command runs in `cwd` if given (absolute, or relative to the folder Claude Code started the server in), with stdin closed and the server's environment.

## What a request looks like

When a task needs a key you haven't stored, Claude calls `request_secret` with, for example:

```json
{ "title": "Resend", "field": "Key", "reason": "send the welcome email" }
```

A Keynod window opens on your Mac: what is asked for, who asks and from which folder, and the reason in the agent's own words. Paste the key and confirm with Touch ID, or decline; saying no is fine. Claude can then use `"Resend/Key"` with `run_with_secrets`, which asks you as always. The window closes after 9 minutes, or when the call is cancelled. After three requests in a row without a key, Keynod opens no more for 10 minutes.

If your MCP client limits how long a tool call may take, allow this server 10 minutes. A client that gives up sooner closes the window while you are still fetching the key, and that counts as a request without one.

## Limits

These are the same as for `keynod run` (see [SECURITY.md](../SECURITY.md)):

- An approved command can still do what it likes with a value: write it to a file Claude then reads, send it somewhere, or print it in a form the masking doesn't know (wrapped across lines, encrypted, reversed). Read the command in the approval dialog.
- Masking applies to values of 6 bytes or more for the encoded forms; shorter values are hidden only as they are.

## Troubleshooting

- **`/mcp` shows keynod as failed:** run `keynod mcp --help`. If that works, compare the path it prints with the one in `claude mcp get keynod`.
- **"Keynod isn't running":** open Keynod once; the server starts it on demand like any `keynod` command.
- **A run is refused because a mapping isn't allowed:** read the `keynod.toml`, then run `keynod allow` yourself.
- **Remove it:** `claude mcp remove --scope user keynod`.
