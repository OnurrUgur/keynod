# `keynod allow` / `keynod deny` and `keynod.toml`

A `keynod.toml` says which Keynod field goes into which variable for a project. It holds no values, so it's safe to commit:

```toml
# keynod.toml: which Keynod secrets this project uses. No values; safe to commit.
[env]
OPENAI_API_KEY = "OpenAI/Key"
STRIPE_SECRET_KEY = "Stripe/Live Key"

[files]
ASC_KEY_PATH = "App Store Connect/Private Key"   # a 0600 temp file; the variable holds its path
```

Then `keynod run -- npm start` (with no `--env` or `--file`) uses the nearest `keynod.toml` from the current folder up, stopping at your home folder. With `--env` or `--file`, the mapping isn't read.

## Allowing a mapping

A repository you clone could ship a mapping that asks for your Stripe key next to a script that sends it somewhere. So, like `direnv allow`, a mapping releases nothing until you allow it:

```bash
keynod allow                    # this folder's (or a parent's) keynod.toml
keynod allow path/to/keynod.toml
keynod deny                     # take the trust back (no approval needed)
```

- `keynod allow` prints what the file maps, then asks for approval. The dialog names the file and every reference in it.
- Run it in your own terminal: it is refused inside Claude Code and under `keynod mcp`, where an agent could have just edited the file, and to a detached process.
- The allowance covers that file's real path and its exact contents (SHA-256). Any change, including a `git pull` that adds a line, needs a new `keynod allow`.
- A `run` still needs its own approval, naming each field it releases (you can [let one exact run repeat](run.md#letting-a-run-repeat)).

## Checking a mapping

```bash
keynod mapping                  # which keynod.toml applies here, what it maps, whether it is allowed
keynod mapping path/to/keynod.toml
```

It asks for nothing and changes nothing. The MCP server's `mapping_status` tool answers the same question for an agent.

## The file

The parser accepts only `[env]` and `[files]` tables of `NAME = "<secret>/<field>"` lines (a strict subset of TOML) and names the line of anything else. Allowed files are kept by the app in `allowed-maps.json`, sealed like `vault.json`.

See also: [`run`](run.md), [`import`](import.md).
