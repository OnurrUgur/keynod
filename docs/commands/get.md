# `keynod get`

Prints a secret's value to stdout, after you approve it. It's for your own terminal, not for AI agents.

```bash
keynod get "Anthropic/Key" --reveal
```

- `--reveal` is required, so the value is never printed by accident.
- Always asks for approval.
- Refused when Claude Code or `keynod mcp` is in the caller's process tree, and to a caller detached from its shell (its parent is launchd, as with `(keynod get … &)`, a LaunchAgent or a cron job). Other agents' shell commands aren't detected, so tell them not to use `get` (see the README's agent instructions).

To use a secret in a command or a file, prefer [`run`](run.md) or [`inject`](inject.md).
