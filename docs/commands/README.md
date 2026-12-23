# `keynod` commands

`keynod` is the Mac app's own binary, run through a symlink named `keynod` (`make install` puts it at `~/.local/bin/keynod`, Homebrew in its own `bin`). It talks to the running app over a private socket and never touches the Vault or the Keychain itself; the app asks you, then answers. (`scan` only reads files and needs no app.) `keynod help` prints the same summary.

| Command | What it does | Asks for approval |
| --- | --- | --- |
| [`list`](list.md) | Secrets and their field labels; concealed values are never shown | no |
| [`secret add` / `secret delete`](secret.md) | Create a secret, or delete one permanently | every time |
| [`secret request`](secret.md#request) | For agents: ask you for a missing key, which you type into Keynod's window | every time |
| [`import`](import.md) | Store the variables of a `.env` file as one new secret | every time |
| [`scan`](scan.md) | Find keys that sit in files in plain text; what and where, never a value | no |
| [`run`](run.md) | Run a command with secrets in its environment or in `0600` temporary files | yes¹ |
| [`allow` / `deny`](allow.md) | Trust a project's `keynod.toml`, or take that trust back | `allow` every time |
| [`inject`](inject.md) | Write one secret to a `0600` file | yes¹ |
| [`mapping`](allow.md#checking-a-mapping) | Which `keynod.toml` applies and whether it is allowed | no |
| [`get`](get.md) | Print a value (needs `--reveal`; refused to agents) | every time |
| [`decide` / `code`](decide.md) | Ask your paired iPhone a question or for a code, from a script | on the iPhone |
| [`hooks`](hooks.md) | Install, remove or check the Claude Code hooks | no |
| [`mcp`](../mcp.md) | MCP server for agents: list secrets, ask you for a missing one, run commands, never a value | each run it starts¹ |

¹ Every time inside Claude Code and under `keynod mcp`. Elsewhere, the identical command from the same shell may repeat for 5 minutes without asking. You can [let one exact `run` repeat](run.md#letting-a-run-repeat) for longer, or inside an agent.

## References

Commands name a field as `"<secret>/<field>"`, for example `"OpenAI/Key"` or `"App Store Connect/Private Key"`. The secret matches by its id or by its title (case-insensitive; a unique part of the title is enough). The stable form is `"<id>/<field label>"`; `keynod list` shows each id.

## Approvals

The approval (Touch ID on the Mac, or Face ID on a paired iPhone) names what will happen: the real program `run` executes and its arguments, the file `inject` writes, the fields released, the folder and the caller. A request that doesn't fit the Touch ID dialog in full opens Keynod's own window, which shows all of it with Touch ID inside; on the iPhone the card shows it whole (approve a long one there, not from its notification). (**Settings → Approvals on This Mac** uses that window for every request except `keynod allow`.) Many keys, often? Map them in a [`keynod.toml`](allow.md): look through its list once, and the short dialog is enough after that.

The list of secrets (`vault.json`) carries a seal only the app can make. If it changes outside the app, `keynod` releases nothing until you've checked the list in the Vault and chosen **Keynod › Trust Current Vault…** (Touch ID).

What this protects, and what it doesn't: [SECURITY.md](../../SECURITY.md).
