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
- A longer mapping, such as a whole project's `.env`, doesn't fit the dialog. Keynod's own window then lists every variable with the secret and field it gets; look through it, choose **Allow…** and confirm with Touch ID. In Remote Mode the iPhone's card names the file and every secret and field instead, if they fit there.
- Run it in your own terminal: it is refused inside Claude Code and under `keynod mcp`, where an agent could have just edited the file, and to a detached process.
- The allowance covers that file's real path (and the same file in the repository's [git worktrees](#git-worktrees)) and its exact contents (SHA-256). Any change, including a `git pull` that adds a line, needs a new `keynod allow`.
- A `run` still needs its own approval (you can [let one exact run repeat](run.md#letting-a-run-repeat)). The dialog names each field it releases. When they don't all fit, it says how many of the keys you looked through it uses ("15 keys you allowed in ~/acme/keynod.toml: …"), so one approval covers the whole project. The iPhone's card lists them all.
- If a secret in a long mapping is renamed, replaced or added later, `run` asks you to `keynod allow` the file again: you haven't seen that name yet.

## Git worktrees

A `keynod.toml` you allowed in a repository's main checkout also works in its git worktrees, such as the ones `claude --worktree` makes: commit the file, allow it once, and there is no `.env` to copy into each worktree.

```
$ cd ~/Projects/acme/.claude/worktrees/fix-login
$ keynod mapping
~/Projects/acme/.claude/worktrees/fix-login/keynod.toml: allowed through ~/Projects/acme (this is a git worktree of it)
```

- It has to be the same file, byte for byte, at the same place in the repository. A worktree whose branch changes it needs its own `keynod allow`.
- The folder has to be a real worktree of that repository. A copy or a clone needs its own `keynod allow`.
- `keynod deny` in the main checkout covers its worktrees, except one you also allowed by itself: run `keynod deny` there too.
- A `run` still needs its own approval, which shows the folder it runs in.

Keynod itself reads git's small `.git` files for this. If the project is in Documents or on the Desktop, macOS may ask once whether Keynod may read there; if you say no, allow each worktree by hand.

## Checking a mapping

```bash
keynod mapping                  # which keynod.toml applies here, what it maps, whether it is allowed
keynod mapping path/to/keynod.toml
```

It asks for nothing and changes nothing. The MCP server's `mapping_status` tool answers the same question for an agent.

## The file

The parser accepts only `[env]` and `[files]` tables of `NAME = "<secret>/<field>"` lines (a strict subset of TOML) and names the line of anything else. Allowed files are kept by the app in `allowed-maps.json`, sealed like `vault.json`.

See also: [`run`](run.md), [`import`](import.md).
