Keynod @VERSION@ for macOS 14 or later, signed with Developer ID and notarized by Apple.

**Install** with Homebrew: `brew install --cask onurrugur/keynod/keynod`

**Or by hand:** open `Keynod-@VERSION@.dmg`, drag Keynod to Applications and open it. Then put the `keynod` command on your `PATH`:

```bash
mkdir -p ~/.local/bin && ln -sf /Applications/Keynod.app/Contents/MacOS/Keynod ~/.local/bin/keynod
```

**This build is Mac only:** the Vault, Touch ID, the `keynod` command and Key Catcher. iPhone approvals and the Claude Code hooks that go to the iPhone need the Mac and iPhone apps signed by the same Apple team, so for those build both from source (see the README).

**Built Keynod yourself before?** Its secrets are tied to your own Apple team, so this build can't read them. In your build, choose **Export Vault…**, quit it, and rename `~/Library/Application Support/Keynod` to `Keynod-old`. Then install this one and choose **Import Vault…**.

**Check the download:** `shasum -a 256 -c Keynod-@VERSION@.dmg.sha256` checks the file is intact, and `spctl --assess --type open --context context:primary-signature -v Keynod-@VERSION@.dmg` shows it is notarized and signed by "Developer ID Application: Onur Ugur (247B5ATBBL)". The DMG is built from the tagged commit on the maintainer's Mac; the signing certificate is not stored in GitHub or CI (docs/RELEASING.md in @REPO@).
