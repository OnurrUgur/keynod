# `keynod list`

Shows your secrets: titles, ids, descriptions, `#tags`, field labels and plain (non-concealed) values. Concealed values are never shown, only `(concealed)` or `(concealed file <name>)`. It asks for no approval, which makes it the safe first step for an AI agent.

```bash
keynod list                 # every secret
keynod list stripe live     # only secrets matching every word
keynod list --json          # the same, as JSON
```

A query matches every word against the title, description, tags, field labels and plain values, ignoring case.

```text
OpenAI  [3F2A9C1E-0B7D-4C1A-9E55-2D8B6A1F0C33]
  tags: #ai
  Key: (concealed)
```

Use the title (or the id) and a field label as a reference: `"OpenAI/Key"`.

See also: [`run`](run.md), [`secret add`](secret.md).
