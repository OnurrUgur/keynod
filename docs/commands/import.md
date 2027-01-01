# `keynod import`

Moves a `.env` file into the Vault: one new secret, one concealed field per variable, in one approval.

```bash
keynod import .env --dry-run          # which variables it would store (names only)
keynod import .env                    # creates the secret "<folder> .env"
keynod import .env --title "My App"   # or choose the title
```

From a `.env` to running without it:

```bash
keynod import .env --map      # stores the variables and writes a keynod.toml that names them
keynod allow                  # trust that file (Touch ID)
keynod run -- npm run dev     # your usual command
```

- `--map` writes a [`keynod.toml`](allow.md) next to the file, one line per variable. It holds names, never values. If there is one already, it is left alone and the lines to add are printed. Without `--map`, a terminal asks you at the end.
- `--plain NAME` (repeatable) keeps a setting such as `PORT` as a plain field: `keynod list` shows its value and using it needs no approval. The approval names those variables first and in full; when there are too many for the Touch ID dialog, Keynod's own window lists them all. `--dry-run` suggests which ones look like settings; nothing is stored readable without the flag.
- The next step it prints names your project's own command when a `package.json`, `Makefile` or `Procfile` shows a likely one. No project file is changed.

## From another tool

Read from standard input with `-` (any tool that prints `NAME=value` lines works). `--title` is required because there is no file name to use:

```bash
op inject --in-file .env | keynod import - --title "My App"
doppler secrets download --no-file --format env | keynod import - --title "My App"
```

The values go straight from one tool to Keynod and are not written to a file by Keynod. Same limits and the same single approval as a file import; the approval says "standard input" where it would name the file. `--map` writes the `keynod.toml` in the current folder.

If a value is an unresolved 1Password reference (`op://...` or `{{ op://... }}`), the import stops before approval and names the variables. Resolve references first (for example with `op inject`), then import the real values. `--check` compares names only, so it also works on a `.env` that keeps its references.

## What it does with the file

- Reads `NAME=value` lines, with `export`, comments, quotes and multi-line quoted values such as PEM keys. A name set twice keeps its last value; empty values are skipped; `${...}` is stored as written, not expanded.
- Refuses a symlink, anything but a regular UTF-8 file of at most 1 MB, a line that isn't `NAME=value`, an unclosed quote, and two names that differ only in case. Errors name lines and variables, never a value.
- Never prints a value, and never deletes or rewrites the file. Once nothing reads it, delete it yourself.
- Warns when the file is tracked by git or was committed before.
- Refuses more than 200 variables at once, since you approve them by name: split the file and import each part with its own `--title`.
- Refuses a title that already exists: pick another with `--title`.

## Can the `.env` go?

```bash
keynod import --check .env
```

It lists which of the file's variables are in the Vault and in the project's `keynod.toml`, and prints the missing lines. When every name is mapped it says the file can go, and exits 0. It exits 1 when something is missing, when a variable is mapped under `[files]` (a command then gets a path, not the value), or when the file has text an import doesn't store (`KEY=#abc`, or an earlier value of a name set twice). It compares names only, so it needs no approval, and it can't tell whether the mapped secret holds the same value: check that the `keynod.toml` names the ones you mean. Keynod never deletes the file.

A key that was ever committed, shared or read by an AI agent isn't safe just because it moved into Keynod: rotate it with its provider.

See also: [`allow` and `keynod.toml`](allow.md), [`run`](run.md).
