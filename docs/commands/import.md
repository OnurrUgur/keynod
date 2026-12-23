# `keynod import`

Moves a `.env` file into the Vault: one new secret, one concealed field per variable, in one approval.

```bash
keynod import .env --dry-run          # which variables it would store (names only)
keynod import .env                    # creates the secret "<folder> .env"
keynod import .env --title "My App"   # or choose the title
keynod run --env OPENAI_API_KEY="my-app .env/OPENAI_API_KEY" -- npm start
```

- Reads `NAME=value` lines, with `export`, comments, quotes and multi-line quoted values such as PEM keys. A name set twice keeps its last value; empty values are skipped; `${...}` is stored as written, not expanded.
- Refuses a symlink, anything but a regular UTF-8 file of at most 1 MB, a line that isn't `NAME=value`, an unclosed quote, and two names that differ only in case. Errors name lines and variables, never a value.
- Never prints a value, and never deletes or rewrites the file. Once nothing reads it, delete it yourself.
- Warns when the file is tracked by git or was committed before.
- Refuses more than 200 variables at once, since you approve them by name: split the file and import each part with its own `--title`.
- Refuses a title that already exists: pick another with `--title`.

A key that was ever committed, shared or read by an AI agent isn't safe just because it moved into Keynod: rotate it with its provider.

Next step: name the new fields in a [`keynod.toml`](allow.md) so `keynod run -- npm start` needs no `--env`.
