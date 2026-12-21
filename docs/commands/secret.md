# `keynod secret add` / `keynod secret delete`

## Add

Creates a new secret. Always asks for approval. It never changes an existing secret, and refuses a title (or a Key ID field) that already exists.

```bash
keynod secret add --title "OpenAI" --concealed "Key"
keynod secret add --title "Anthropic" --details "Production #ai" \
  --field "Org=acme" --concealed "Key" --file "Cert=./key.p8"
```

- `--title "T"`: required.
- `--details "text #tags"`: a description; words starting with `#` become tags.
- `--field "Label=value"`: a plain field, shown by `keynod list`.
- `--concealed "Label"`: a concealed field. Without `=value` you type the value without echo (or pipe it on stdin), so the key never sits in the process list or your shell history. Prefer that to `--concealed "Label=value"`.
- `--file "Label=path"`: stores a file (for example an App Store Connect `.p8`) as a concealed field.

Every option except `--title` can be repeated. You can also add secrets in the app, or with **Save to Vault** on the [Key Catcher](../../README.md#key-catcher) card.

## Delete

```bash
keynod secret delete "OpenAI"
keynod secret delete 3F2A9C1E-0B7D-4C1A-9E55-2D8B6A1F0C33 "Old Stripe"
```

Deletes secrets and their values for good. Takes exact ids or full titles only (no partial matches), and asks for approval every time.

See also: [`list`](list.md), [`import`](import.md).
