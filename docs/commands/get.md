# `keynod get`

Prints a secret's value to stdout, after you approve it. It's for your own terminal, not for AI agents.

```bash
keynod get "Anthropic/Key" --reveal
```

- `--reveal` is required, so the value is never printed by accident.
- Always asks for approval.
- Refused when Claude Code is in the caller's process tree. Other agents aren't detected, so tell them not to use `get` (see the README's agent instructions).

To use a secret in a command or a file, prefer [`run`](run.md) or [`inject`](inject.md).
