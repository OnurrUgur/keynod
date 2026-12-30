# Stay Awake

Keeps the Mac awake until 09:00 for work that runs without you, such as a coding agent, a build or a test run, also with the lid closed after a one-time [setup](#setup). The display still turns off and the screen still locks as you have set it.

It needs a charger: on battery it doesn't start, and unplugging ends it. When macOS doesn't say whether a charger is connected, Keynod doesn't assume one, and says that it can't tell. A desktop Mac always counts as connected, except while a UPS runs it.

Click the moon in the top bar of Keynod's window, or **Keep awake overnight** on a paired iPhone. The moon shows the time it ends; click it again to stop. In the menu bar, Keynod's key turns into a moon for as long as it is on.

An update that Keynod installs itself ends the session too, because it restarts Keynod. When you check for updates during a session, Keynod says so first.

A closed Mac with no room for air gets hot. Don't put it in a bag while Stay Awake is on.

## Setup

A Mac without a lid needs none. On a laptop, Stay Awake works without it for as long as the lid is open, and the moon says "Lid open" next to the time. The iPhone can't show that yet, so there Stay Awake doesn't start without the setup, and a session that needs an open lid isn't shown.

Only one macOS setting keeps a Mac with a closed lid awake, `pmset disablesleep`, and it needs administrator rights. This rule lets your account use exactly these two commands without a password, and nothing else:

```bash
echo "$(id -un) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0" | sudo EDITOR=tee visudo -f /etc/sudoers.d/keynod-pmset
```

A session that already runs uses the rule once you stop it and start it again. Any program running as you can use the rule too: it can keep the Mac from sleeping or let it sleep, and nothing more.

To take the rule back, stop Stay Awake first, then:

```bash
sudo rm /etc/sudoers.d/keynod-pmset
```

## Turning sleep back on

Against idle sleep, Keynod holds an ordinary power assertion, which macOS drops when Keynod is gone (`pmset -g assertions` lists it as "Keynod Stay Awake"). The setting for a closed lid is different: macOS keeps it until someone changes it, even when the app that set it crashes, and after a restart. So a small helper, part of Keynod, sets it and stays for as long as the session lasts. It turns sleep back on when the session's time is up, when you stop it, and within seconds when Keynod quits, crashes or is force quit. It then checks with the system that sleep really is on. If the lid is closed by then, it puts the Mac to sleep, unless a display on a charger keeps a closed Mac awake anyway or another session has started.

- **"Still awake · Try again"** means that sleep couldn't be turned back on, for example because the rule above is gone. Keynod keeps trying; clicking tries now. The iPhone doesn't show this yet. When you quit Keynod and sleep doesn't come back on, it warns you first. If you quit all the same, its helper gives up after two minutes: turn sleep on by hand, or open Keynod again.
- **"Sleep is off"** means that something else turned sleep off: another app, or a Keynod up to 0.6.0 that didn't get to turn it on again. Keynod leaves it alone unless you choose **Turn Sleep Back On**, which needs the rule above.
- **After a power cut or a kernel panic** during a session, sleep stays off until you open Keynod again. The same goes if both Keynod and its helper are killed (`killall -9 Keynod`).

By hand, at any time (the first command prints `Yes` while the Mac can't sleep; `No`, or nothing at all, means that it can):

```bash
ioreg -r -d 1 -c IOPMrootDomain | grep SleepDisabled
sudo pmset -a disablesleep 0
```

While sleep is off, macOS also skips the sleep it would force on an overheating Mac or one with an empty battery. That is why Stay Awake runs only on a charger.

The setting has one value for the whole Mac. If another keep-awake app uses it too, the first one to finish turns sleep back on for both.
