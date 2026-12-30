# Keynod discoverability and developer adoption

Use precise terminology: **Keynod — open-source API key vault and MCP server for macOS**. It is intended for developers who use Claude Code, Codex, Cursor or Google Antigravity locally and want to avoid putting raw credentials in chat or a plaintext project file. A command that receives the key can still misuse it. Do not promise that agents can never obtain a secret, that every platform is supported, or that a scanner score guarantees security.

## Repository and web metadata

Recommended repository description: "Open-source macOS API key vault and local MCP server for AI coding agents. User-approved Keychain access via Touch ID."

Relevant GitHub topics: `macos`, `swift`, `swiftui`, `api-key`, `secrets-manager`, `secret-management`, `developer-tools`, `ai-agents`, `ai-coding-agents`, `claude-code`, `claude-desktop`, `codex`, `antigravity`, `mcp`, `model-context-protocol`, `keychain`, `touch-id`, `open-source`. These help navigation; they are not ranking guarantees. GitHub's [topic documentation](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/classifying-your-repository-with-topics) explains how to classify a repository.

The existing [Keynod website](https://xsphyrex.com/keynod/) should link directly to [client-specific MCP setup](mcp.md) and the [security model](../SECURITY.md) via the public repo after the updated documentation is released. Keep the title and H1 descriptive rather than an absolute security promise. Ensure canonical URLs, sitemap and crawlability remain correct. The site is not maintained in this repository.

No special AI keyword file is required for Google Search's AI features; [Google's official AI search guidance](https://developers.google.com/search/docs/fundamentals/ai-optimization-guide) prioritizes accessible, useful and accurately structured content. Publish real installation examples, compatibility boundaries, changelog, FAQ and test evidence. Verify what search engines can crawl; do not infer rank, traffic or citation counts from listings.

## Release checklist for discoverability

- Validate the README links, installation instructions and a harmless test separately for each advertised client.
- On 28 December 2026 the [official MCP Registry API](https://registry.modelcontextprotocol.io/v0.1/servers?search=io.github.OnurrUgur%2Fkeynod) listed `io.github.OnurrUgur/keynod` at v0.4.0 (latest, active; published 24 December), while Keynod’s published GitHub release was v0.5.0. Verify that the registry entry matches the current published version and local transport/launch instructions. A directory listing is not proof of safe operation. Update only after separately authorizing a real release.
- Update public GitHub description/topics and website copy after review; no marketing metadata should imply unfinished functionality has shipped.
- Track organic release downloads, repository traffic and genuine external usage separately; CI clones, stars and directory mentions are not active users.
- The update library lives in its own repository, [Verqod](https://github.com/OnurrUgur/verqod). Keynod ships with it since v0.6.0.
