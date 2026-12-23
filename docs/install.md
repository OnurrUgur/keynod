# Installing Keynod

Three ways: Homebrew or the signed DMG (the same app, Mac features only), or a build from source (everything, including the iPhone app).

All need macOS 14 or later. Approvals use Touch ID; on a Mac without a sensor, or with the lid closed, macOS asks for your login password instead.

## With Homebrew (Mac only)

```bash
brew install --cask onurrugur/keynod/keynod
keynod list    # "no secrets" means the command reaches the app
```

This downloads the release's DMG, checks it against the SHA-256 in the [cask](https://github.com/OnurrUgur/homebrew-keynod), puts Keynod in Applications and links the `keynod` command. The first launch shows macOS's usual question about an app from the internet: open Keynod once from Applications before you use the command.

- **Write the name in full**, as above. Homebrew 6 asks you to trust a tap that isn't its own, and the full name trusts this one cask, not everything a tap could add.
- **Update:** `brew upgrade --cask keynod`. It quits Keynod first; the next `keynod` command starts the new one. The Vault stays, and so do the Claude Code hooks, because the command's path doesn't change.
- **Already have Keynod in Applications?** Homebrew won't replace an app it didn't install. From the DMG: quit Keynod, delete it from Applications, then install it with Homebrew; your secrets stay. Built from source: its secrets belong to your own Apple team, so see [Moving from a build of your own](#moving-from-a-build-of-your-own-to-a-release) first.

## From a release (Mac only)

Since v0.2.0, each [release](https://github.com/OnurrUgur/keynod/releases/latest) has `Keynod-<version>.dmg`, signed with Developer ID and notarized by Apple. Check the download, open it, drag Keynod to Applications and open it:

```bash
shasum -a 256 -c Keynod-<version>.dmg.sha256      # the file is intact
spctl --assess --type open --context context:primary-signature -v Keynod-<version>.dmg
# accepted, source=Notarized Developer ID; signed by "Developer ID Application: Onur Ugur (247B5ATBBL)"
```

The DMG is built from the tagged commit on the maintainer's Mac; the signing certificate is not stored in GitHub ([how releases are made](RELEASING.md)).

The first time you open it (in versions after 0.3.0), **Set Up Keynod** walks you through the rest. Each step shows whether it is done on this Mac:

1. **The `keynod` command**: a button makes the link in `~/.local/bin`. It never replaces a file that isn't a link to Keynod. If your terminal may not look in that folder, it shows the line to add to your shell's startup file; Keynod doesn't edit that file itself.
2. **Try it**: stores a made-up secret, "Keynod test/Key", and shows a `keynod run` line to paste, so you see a Touch ID request and `<concealed>` in the output before you trust Keynod with a real key. Delete the test secret there when you're done.
3. **Your keys**: `keynod import .env`, or add one by hand.
4. **Your agent**: the lines for the Claude Code plugin, the MCP server, and the instructions for other agents.

Close it and it doesn't come back by itself; **Set Up Keynod…** in the Keynod menu opens it again. It doesn't open on a Mac that already has secrets in Keynod.

To link the command by hand instead, or in 0.3.0:

```bash
mkdir -p ~/.local/bin && ln -sf /Applications/Keynod.app/Contents/MacOS/Keynod ~/.local/bin/keynod
keynod list    # "no secrets" means it works
```

The DMG gives the Vault, Touch ID, the `keynod` command, Key Catcher, `import` and `keynod.toml`. iPhone approvals (and the Claude Code hooks that go to the iPhone) need the Mac and iPhone apps signed by the same Apple team, so for those build both from source. Why: [RELEASING.md](RELEASING.md#why-the-release-is-mac-only).

## From source

You need Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and an Apple Developer Team ID. The tested path is a paid Apple Developer Program membership; the iPhone app's iCloud link needs it. With only a free Apple ID, `make dev` builds a Mac development build with its Personal Team and a vault of its own ([CONTRIBUTING.md](../CONTRIBUTING.md#running-it-without-a-paid-apple-developer-account)). Add your account in Xcode → Settings → Accounts; the Team ID is the 10-character code shown for your team (also on [developer.apple.com/account](https://developer.apple.com/account) under Membership).

```bash
git clone https://github.com/OnurrUgur/keynod.git && cd keynod
cp Local.xcconfig.example Local.xcconfig
```

Edit `Local.xcconfig` (it is git-ignored, so your Team ID never ends up in the repo):

```
KEYNOD_TEAM_ID = ABCDE12345                       // your Team ID
KEYNOD_BUNDLE_PREFIX = com.yourname.keynod        // any reverse-DNS prefix you own
KEYNOD_ENTITLEMENTS = Keynod/KeynodMac.entitlements  // Mac only, no iCloud
```

Then build and install:

```bash
make install   # builds, copies to /Applications/Keynod.app, starts it, links ~/.local/bin/keynod
keynod list    # "no secrets" means the command reaches the app
```

Make sure `~/.local/bin` is on your `PATH` (`echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc`).

Why a Team ID: the Vault lives in the Data Protection Keychain, and macOS only lets apps signed with a keychain access group use it. A build without one starts and shows an alert, but every save and read fails with `-34018`, so `make build` and `make install` stop early when `KEYNOD_TEAM_ID` or `KEYNOD_ENTITLEMENTS` is empty. `make test` needs no Team ID.

### With the iPhone app

```bash
# In Local.xcconfig: KEYNOD_TEAM_ID, KEYNOD_BUNDLE_PREFIX, KEYNOD_ICLOUD_CONTAINER (registered to your team),
# and KEYNOD_ENTITLEMENTS = Keynod/Keynod.entitlements
make install
make phone     # builds and installs KeynodPhone on your connected iPhone
```

Then pair them: [iPhone Face ID approvals](../README.md#iphone-face-id-approvals).

To pair the iPhone with another Mac too, install the same version there, signed in to the same iCloud account, and choose **⋯ → Pair Another Mac…** on the iPhone. The Macs paired before stay paired, and unpairing one leaves the others alone. A Mac paired by an older version keeps working after either app is updated. Only one Mac on an older version fits on an iPhone; the iPhone says so when you scan the code of a second one, and updating Keynod on that Mac solves it.

## Moving from a build of your own to a release

A Keynod you built keeps its secrets in your own team's keychain group, which a release can't read. In your build, choose **Export Vault…** and quit it; rename `~/Library/Application Support/Keynod` to `Keynod-old`; install the release and choose **Import Vault…**.

## Uninstalling

Delete the secrets you don't want to keep in Keynod first: they are in your Keychain, and removing the app leaves them there. Run `keynod hooks uninstall` if you installed the hooks (and `claude plugin uninstall keynod@keynod` if you installed the plugin).

With Homebrew: `brew uninstall --cask keynod`, or with `--zap` to put Keynod's data folder and preferences in the Trash too. `--zap` doesn't remove Keychain items either.

Otherwise quit Keynod and delete `/Applications/Keynod.app`, `~/.local/bin/keynod` and `~/Library/Application Support/Keynod`.
