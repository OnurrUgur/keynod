# Stay Awake

Keeps the Mac awake for as long as you choose, for work that runs without you, such as a coding agent, a build or a test run. With a one-time [setup](#setup) it also works with the lid closed.

## Using it

Click the moon in the top bar of Keynod's window, or the moon in the menu bar's popover, to open **Keep Mac Awake**. Opening it changes nothing.

1. Pick how long: 15 or 30 minutes, 1, 2 or 4 hours, until the next 09:00, until another time of day, or a length of your own. A session lasts from 1 minute to 26 hours.
2. Check the line below, such as "Ends tomorrow at 02:15". A time of day that has passed means tomorrow.
3. Click **Start**.

While it runs, the panel shows the time left and the end. **Extend** adds to it, **Change…** picks another end from now, and **Stop** ends it. The moon shows the end, and in the menu bar Keynod's key turns into a moon.

On a paired iPhone, **Keep awake overnight** starts a session until the next 09:00, and the lit button stops any session.

The end is a moment, not a clock reading. It stays the same when you travel to another time zone, and setting the Mac's clock back doesn't move it. Times are shown in your region's format, with 12 or 24 hours as you have set it.

## What it doesn't change

- The display still turns off, and the screen still locks as you have set it. Approvals still need Touch ID or your iPhone. If you leave the Mac, turn on Remote Mode, so that requests go to the iPhone. Remote Mode by itself also keeps an open Mac from falling asleep, on battery too, for as long as it is on; the panel says so.
- An update that Keynod installs itself ends the session, because it restarts Keynod. When you check for updates during a session, Keynod says so first. Quitting Keynod ends it too, and it doesn't come back by itself.

## Power and heat

- **On a charger** by default: on battery a session doesn't start, and unplugging ends it. When macOS doesn't say whether a charger is connected, Keynod doesn't assume one, and says that it can't tell. A desktop Mac always counts as connected, except while a UPS runs it.
- **On battery** when you turn on **Allow on battery**. That counts for one session, and Keynod doesn't remember it. Unplugged, it doesn't start at 20% or less, and it ends at 20%, or when macOS doesn't say how full the battery is. The iPhone's button can't allow it yet.
- **On a charger that is too weak**, a session ends when the battery is at 10% and doesn't charge.
- **A hot Mac** ends any session once macOS calls the heat critical. On battery with the lid closed, one step earlier: the Mac may be in a bag.

These limits matter because macOS, while sleep is turned off for a closed lid, also skips the sleep it would force on a Mac that is overheating or has an empty battery. They are no promise that a closed Mac stays cool. It needs room for air: don't carry it in a bag while Stay Awake is on.

## Setup

A Mac without a lid needs none. On a laptop, Stay Awake works without it for as long as the lid is open, and the moon says "Lid open" next to the time. The iPhone can't show that yet, so there Stay Awake doesn't start without the setup, and a session that needs an open lid isn't shown.

Only one macOS setting keeps a Mac with a closed lid awake, `pmset disablesleep`, and it needs administrator rights. This rule lets your account use exactly these two commands without a password, and nothing else:

```bash
echo "$(id -un) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0" | sudo VISUAL=tee EDITOR=tee visudo -f /etc/sudoers.d/keynod-pmset
```

While the rule isn't there, the panel shows the same command with a **Copy** button. You run it yourself in Terminal, from an administrator account; Terminal asks for its password, Keynod never does. Open the panel again, and Keynod tries the rule in a way that changes nothing; **Check** does the same. If your account name has a space or a backslash in it, use the panel's command: it names your account by its number. A second account on the same Mac needs its rule in a file of its own, such as `keynod-pmset-2`.

If a session already runs, a closed lid is covered from then on. Any program running as you can use the rule too: it can keep the Mac from sleeping, and nothing more.

Also turn on **Launch at Login** in the Keynod menu. After a power cut during a session, sleep stays off until Keynod opens again.

To take the rule back, stop Stay Awake first, then:

```bash
sudo rm /etc/sudoers.d/keynod-pmset
```

## Turning sleep back on

Against idle sleep, Keynod holds an ordinary power assertion, which macOS drops when Keynod is gone (`pmset -g assertions` lists it as "Keynod Stay Awake"). The setting for a closed lid is different: macOS keeps it until someone changes it, even when the app that set it crashes, and after a restart. So a small helper, part of Keynod, sets it and stays for as long as the session lasts. It turns sleep back on when the session's time is up, when power or heat doesn't allow it any more, when you stop it, and within seconds when Keynod quits, crashes or is force quit. It then checks with the system that sleep really is on. If the lid is closed by then, it puts the Mac to sleep.

- **"Still awake · Try again"** means that sleep couldn't be turned back on, for example because the rule above is gone. Keynod keeps trying; **Try Again** in the panel tries now. The iPhone doesn't show this yet. If you quit Keynod then, it warns you, and its helper gives up after two minutes: turn sleep on by hand, or open Keynod again.
- **"Sleep is off"** means that something else turned sleep off: another app, or a Keynod up to 0.6.0 that didn't get to turn it on again. Keynod leaves it alone unless you click **Turn Sleep Back On** in the panel.
- **After a power cut or a kernel panic** during a session, sleep stays off until you open Keynod again. The same goes if both Keynod and its helper are killed (`killall -9 Keynod`).

By hand, at any time (0 means that the Mac can sleep):

```bash
ioreg -r -d 1 -c IOPMrootDomain | grep SleepDisabled
sudo pmset -a disablesleep 0
```

The setting has one value for the whole Mac. If another keep-awake app uses it too, the first one to finish turns sleep back on for both.
