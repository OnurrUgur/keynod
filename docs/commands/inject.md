# `keynod inject`

Writes one secret to a file that only you can read (`0600`), after you approve it. Use it when a tool can only read a key from a file.

```bash
keynod inject "Stripe/Live Key" --to .env.local
keynod inject "App Store Connect/Private Key" --to ~/keys/AuthKey.p8 --force
```

- `--to path`: absolute, relative or `~/`. Missing folders are created.
- `--force`: overwrite an existing file (otherwise it refuses).
- Prints the path it wrote, never the value.
- Warns when the file is inside a git work tree and not ignored: add it to `.gitignore`.

The approval names the exact file it will write (symlinks in its folder resolved). The file is opened without following a symlink, and its real path must still be the approved one before a byte is written.

Prefer [`run`](run.md) when you can: a file stays on disk after the command ends.
