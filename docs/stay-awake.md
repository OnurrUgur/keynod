# Stay Awake

Keeps the Mac awake for as long as you choose, for work that runs without you, such as a coding agent, a build or a test run: with the lid closed too, on a charger or on battery. The first time, macOS asks for an administrator's password [once](#setup).

## Using it

Click the moon in the top bar of Keynod's window, or the moon in the menu bar's popover, to open **Keep Mac Awake**. Opening it changes nothing.

1. Pick how long: 15 or 30 minutes, 1, 2 or 4 hours, until the next 09:00, until another time of day, or a length of your own. A session lasts from 1 minute to 26 hours.
2. Check the line below, such as "Ends tomorrow at 02:15". A time of day that has passed means tomorrow.
3. Click **Start**. Then you can close the lid.

While it runs, the panel shows the time left and the end. **Extend** adds to it, **Change…** picks another end, and **Stop** ends it. The moon shows the end. In the menu bar, Keynod's key turns into a moon: a full one when the Mac stays awake with the lid closed too, an outline when only an open lid keeps it awake, and a warning sign when sleep couldn't be turned back on.

When a session ends for a reason you didn't ask for, such as a battery at 20%, the moon says so until you open the panel, and the panel says it with the time until the next session starts.

The end is a moment, not a clock reading. It stays the same when you travel to another time zone. Setting the Mac's clock back doesn't make a session longer: the end moves back with it. Times are shown in your region's format, with 12 or 24 hours as you have set it.

### From your iPhone

On a [paired iPhone](install.md#with-the-iphone-app), **Keep awake…** on the Mac's card offers the same lengths, from 3 minutes, and the same **Allow on battery**, and shows the end before you send it, in the iPhone's time. When the Mac is in another time zone, its time stands next to it. **Change…** and **Stop** work on any session, wherever it was started.

The Mac decides, with the same limits as for a session started there, and answers. Until then the card says "Waiting for your Mac…", and after 45 seconds that there is no answer yet. If the Mac refuses, or can't tell within 45 seconds whether it worked, the card says so, and nothing starts later. It also says when a session lasts only while the lid is open, when it may use the battery, and when normal sleep couldn't be turned back on.

- A Mac that is asleep or offline doesn't get the command. One that arrives more than a few minutes late starts nothing. One that you gave before someone started, changed or stopped a session at the Mac changes nothing there.
- During a session the Mac reports every five minutes. When it stops for longer than twelve, the card shows the end only as the Mac's last report, and says when that was. Don't rely on the session then: the Mac may have lost power. When the time is up, the card says "Ending…" until the Mac reports that it can sleep again.
- Only one of the two apps newer than 0.6.0? Then the iPhone has the older button, **Keep awake overnight**, until the next 09:00, on battery too when the Mac is newer. On a laptop it needs the [setup](#setup).

## What it doesn't change

- The display still turns off, and the screen still locks as you have set it. Closing the lid locks it too, within ten seconds: the Mac doesn't go to sleep then, so nothing else would ask for your password when someone opens it. That is so whenever closing the lid would have put the Mac to sleep, not with a display on a charger. Approvals still need Touch ID or your iPhone. If you leave the Mac, turn on Remote Mode, so that requests go to the iPhone. Remote Mode by itself also keeps an open Mac from falling asleep, on battery too, for as long as it is on; the panel says so.
- An update that Keynod installs itself ends the session, because it restarts Keynod. When you check for updates during a session, Keynod says so first. Quitting Keynod ends it too, and it doesn't come back by itself.

## Power and heat

- **On a charger or on battery**: unplugging changes nothing. Unplugged, a session doesn't start at 20% or less, and it ends at 20%, or when macOS doesn't say how full the battery is.
- **Only on a charger** when you turn off **Allow on battery**. That counts for one session. Then it doesn't start on battery, and unplugging ends it. When macOS doesn't say whether a charger is connected, Keynod doesn't assume one, and says that it can't tell. A desktop Mac always counts as connected, except while a UPS runs it.
- **On a charger that is too weak**, a session ends when the battery is at 10% and doesn't charge.
- **A hot Mac** ends any session once macOS calls the heat critical, whatever the power source and the lid. A Mac that is only warm from long work goes on.

These limits matter because macOS, while sleep is turned off for a closed lid, also skips the sleep it would force on a Mac that is overheating or has an empty battery. They are no promise that a closed Mac stays cool. It needs room for air: don't carry it in a bag while Stay Awake is on.

## Setup

A Mac without a lid needs none. On a laptop, the first **Start** opens macOS's own dialog for an administrator's password. Enter it once, and every session after that works with the lid closed, without asking again.

The password goes to macOS, not to Keynod. It is needed because only one macOS setting keeps a Mac with a closed lid awake, `pmset disablesleep`, and that takes administrator rights. With the password, Keynod adds one line to `/etc/sudoers.d/keynod-pmset`, which lets your account use exactly the two commands `/usr/bin/pmset -a disablesleep 1` and `… 0` without a password, and nothing else. Any program running as you can use them too: it can keep the Mac from sleeping or let it sleep, and nothing more. If your account isn't an administrator, an administrator can enter their name and password in the dialog. A second account on the same Mac is asked once too, and gets its own line.

If you cancel the dialog, the session still runs, but only while the lid is open: the panel and the moon say so. **Set Up…** in the panel asks again, and so does the next **Start**. A session started from the iPhone never opens the dialog.

To add the line yourself instead, run this in Terminal:

```bash
echo "$(id -un) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0" | sudo VISUAL='/usr/bin/tee -a' EDITOR='/usr/bin/tee -a' /usr/sbin/visudo -f /etc/sudoers.d/keynod-pmset
```

Also turn on **Launch at Login** in the Keynod menu. After a power cut during a session, sleep stays off until Keynod opens again.

To take the rule back, stop Stay Awake first, then:

```bash
sudo rm /etc/sudoers.d/keynod-pmset
```

The file holds a line for each account that did the setup, so this takes the rule from all of them, and a session of another account couldn't turn sleep back on. If others on this Mac use Stay Awake, run `sudo visudo -f /etc/sudoers.d/keynod-pmset` instead and delete only the line that starts with your account's name, or with `#` and your account's number.

## Turning sleep back on

Against idle sleep, Keynod holds an ordinary power assertion, which macOS drops when Keynod is gone (`pmset -g assertions` lists it as "Keynod Stay Awake"). The setting for a closed lid is different: macOS keeps it until someone changes it, even when the app that set it crashes, and after a restart. So a small helper, part of Keynod, sets it and stays for as long as the session lasts. It turns sleep back on when the session's time is up, when power or heat doesn't allow it any more, when you stop it, and within seconds when Keynod quits, crashes or is force quit. It then checks with the system that sleep really is on. If the lid is closed by then, it puts the Mac to sleep, unless an update is being installed, a display on a charger keeps a closed Mac awake anyway, another session has started or someone else turned sleep back on. A Mac that is too hot goes to sleep with a display too.

- **"Still awake · Try again"** means that sleep couldn't be turned back on, for example because the rule above is gone. Keynod keeps trying; **Try Again** in the panel or on the iPhone tries now. When you quit Keynod and sleep doesn't come back on, it warns you first. If you quit all the same, its helper gives up after two minutes: turn sleep on by hand, or open Keynod again.
- **"Sleep is off"** means that something else turned sleep off: another app, or a Keynod up to 0.6.0 that didn't get to turn it on again. Keynod leaves it alone unless you click **Turn Sleep Back On** in the panel, which needs the rule above.
- **After a power cut or a kernel panic** during a session, sleep stays off until you open Keynod again. The same goes if both Keynod and its helper are killed (`killall -9 Keynod`).

By hand, at any time (the first command prints `Yes` while the Mac can't sleep; `No`, or nothing at all, means that it can):

```bash
ioreg -r -d 1 -c IOPMrootDomain | grep SleepDisabled
sudo pmset -a disablesleep 0
```

The setting has one value for the whole Mac. If another keep-awake app uses it too, the first one to finish turns sleep back on for both.
