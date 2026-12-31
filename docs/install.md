# Installing Keynod

Two ways: a signed DMG (Mac features only), or a build from source (everything, including the iPhone app).

Both need macOS 14 or later. Approvals use Touch ID; on a Mac without a sensor, or with the lid closed, macOS asks for your login password instead.

## From a release (Mac only)

Since v0.2.0, each [release](https://github.com/OnurrUgur/keynod/releases/latest) has `Keynod-<version>.dmg`, signed with Developer ID and notarized by Apple. Check the download, open it, drag Keynod to Applications and open it:

```bash
shasum -a 256 -c Keynod-<version>.dmg.sha256      # the file is intact
spctl --assess --type open --context context:primary-signature -v Keynod-<version>.dmg
# accepted, source=Notarized Developer ID; signed by "Developer ID Application: Onur Ugur (247B5ATBBL)"
```

The DMG is built from the tagged commit on the maintainer's Mac; the signing certificate is not stored in GitHub ([how releases are made](RELEASING.md)).

The first time you open it, **Set Up Keynod** walks you through the rest. Each step shows whether it is done on this Mac:

1. **The `keynod` command**: a button makes the link in `~/.local/bin`. It never replaces a file that isn't a link to Keynod. If your terminal may not look in that folder, it shows the line to add to your shell's startup file; Keynod doesn't edit that file itself.
2. **Try it**: stores a made-up secret, "Keynod test/Key", and shows a `keynod run` line to paste, so you see a Touch ID request and `<concealed>` in the output before you trust Keynod with a real key. Delete the test secret there when you're done.
3. **Your keys**: `keynod import .env`, or add one by hand.
4. **Your agent**: the lines for the Claude Code plugin, the MCP server, and the instructions for other agents.

Close it and it doesn't come back by itself; **Set Up Keynod…** in the Keynod menu opens it again. It doesn't open on a Mac that already has secrets in Keynod.

To link the command by hand instead:

```bash
link=~/.local/bin/keynod
mkdir -p ~/.local/bin
if [ -e "$link" ] || [ -L "$link" ]; then
  echo "Nothing changed, this exists already:"; ls -ld "$link"
else
  ln -s /Applications/Keynod.app/Contents/MacOS/Keynod "$link"
fi
```

If it says that something exists already, look at the line it prints. A link to `/Applications/Keynod.app/Contents/MacOS/Keynod` is the right one, and you are done. Anything else, such as a file, a folder or a link to another place, belongs to something else or is out of date. Check what it is and decide yourself whether to remove it, then run the commands again.

Then check which `keynod` your terminal runs:

```bash
command -v keynod    # should print the path of the link
keynod list          # "no secrets" means it works
```

The DMG gives the Vault, Touch ID, the `keynod` command, Key Catcher, `import` and `keynod.toml`. iPhone approvals (and the Claude Code hooks that go to the iPhone) need the Mac and iPhone apps signed by the same Apple team, so for those build both from source. Why: [RELEASING.md](RELEASING.md#why-the-release-is-mac-only).

## Updating

Since v0.6.0, Keynod shows a new version in its menu and installs it only after your click. The first update on each Mac asks for Touch ID once.

From v0.5.0 or older, download the newest DMG once, quit Keynod and replace the app. That works for every version, and your vault stays where it is. A build from source is updated from source.

If an update is interrupted, open Keynod again: it usually clears this up itself, and otherwise lets you open your vault first. Don't delete Keynod's or Verqod's files by hand.

## From source

You need Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), Python 3 and an Apple Developer Team ID. The tested path is a paid Apple Developer Program membership; the iPhone app's iCloud link needs it. With only a free Apple ID, `make dev` builds a Mac development build with its Personal Team and a vault of its own ([CONTRIBUTING.md](../CONTRIBUTING.md#running-it-without-a-paid-apple-developer-account)). Add your account in Xcode → Settings → Accounts; the Team ID is the 10-character code shown for your team (also on [developer.apple.com/account](https://developer.apple.com/account) under Membership).

```bash
git clone https://github.com/OnurrUgur/keynod.git && cd keynod
python3 scripts/resolve-verqod.py --locked   # when the reviewed public lock is available
cp Local.xcconfig.example Local.xcconfig
```

Run `python3 scripts/resolve-verqod.py --locked` first: it fetches the pinned [Verqod](https://github.com/OnurrUgur/verqod) source next to your checkout ([details](RELEASING.md#verqod-source-resolution)). For the published version, the signed DMG is the easiest install path.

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

Delete the secrets you don't want to keep in Keynod first: they are in your Keychain, and removing the app leaves them there. Run `keynod hooks uninstall` if you installed the hooks (and `claude plugin uninstall keynod@keynod` if you installed the plugin), then quit Keynod and delete `/Applications/Keynod.app`, `~/.local/bin/keynod` and `~/Library/Application Support/Keynod`. If you set up [Stay Awake](stay-awake.md), also run `sudo rm /etc/sudoers.d/keynod-pmset`, which takes its rule from every account on this Mac ([how to remove only yours](stay-awake.md#setup)).
