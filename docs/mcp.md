# Keynod MCP server

`keynod mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server built into the `keynod` command. It lets Claude Code (or another MCP client) find your secrets by name and run commands with them, without a value ever reaching the agent.

It adds no new way to get a value. Every command it runs goes through `keynod run`, with the same approval, the same checks in the app, and the same output masking.

## Set it up

You need Keynod installed with `keynod` on your PATH: Homebrew puts it there, `make install` links it at `~/.local/bin/keynod` ([install guide](install.md)).

For all your projects:

```bash
claude mcp add --scope user keynod -- "$(command -v keynod)" mcp
```

Your shell fills in the full path of your `keynod`; Claude Code may start with a shorter `PATH` than your terminal's. `keynod mcp --help` prints the same line with the path written out.

For one project, shared with everyone who clones it, add a `.mcp.json` at its root:

```json
{
  "mcpServers": {
    "keynod": { "command": "keynod", "args": ["mcp"] }
  }
}
```

Restart Claude Code, then check that `/mcp` lists `keynod` as connected. The server doesn't start Keynod until a tool needs it; then it starts the app the way `keynod` always does.

## Tools

| Tool | What it does |
|---|---|
| `list_secrets` | Titles, ids, tags, descriptions and field names, with a `"<secret>/<field>"` reference for each field. Optional `query` (every word must match; `#tag` matches a tag). |
| `request_secret` | Asks you for a key that isn't in Keynod yet: `title`, optional `field` (default `Key`) and `reason`. You type it into a Keynod window on your Mac, or decline. The answer is only `stored "<title>/<field>"`, `declined` or `timed out`. |
| `run_with_secrets` | Runs `command` (an array: program, then arguments; no shell) with `env` and `files` filled from Keynod. Optional `cwd` and `timeout_seconds` (default 300, at most 3600). |
| `mapping_status` | Which `keynod.toml` applies to a folder, what it maps, and whether you allowed it (in a git worktree, also through its main checkout). |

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

1. Keynod asks you to approve it, with Touch ID on your Mac or Face ID on your iPhone (Remote Mode). The dialog shows the real program, its arguments, the folder, the fields, and who is asking: `claude ← keynod mcp`. Because Claude Code is in the chain, every run asks; there is no 5-minute repeat window. You can let one exact run repeat for some minutes, from Recent Approvals in the app ([how](commands/run.md#letting-a-run-repeat)).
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
