#!/usr/bin/env python3
"""Drives the real Stay Awake guard (`Keynod --awake-guard`) with the real sleep setting.

It turns sleep off and on for the whole Mac, so it runs only on GitHub's throwaway macOS machines,
where sudo asks for no password. Usage: test-awake-guard.py <path to the Keynod binary>
"""
import json
import os
import pathlib
import select
import shutil
import signal
import subprocess
import sys
import time

REPOSITORY = pathlib.Path(__file__).resolve().parents[2]
RULE = "/etc/sudoers.d/keynod-pmset"
FOLDER = pathlib.Path.home() / "Library/Application Support/Keynod"
MARK = FOLDER / "stay-awake.json"
REFERENCE = 978307200  # Swift counts dates from 2001


def sleep_is_off():
    """The kernel's value, not the saved one."""
    text = subprocess.run(["ioreg", "-r", "-d", "1", "-c", "IOPMrootDomain"],
                          capture_output=True, text=True, check=True).stdout
    return '"SleepDisabled" = Yes' in text


def set_sleep_off(value):
    subprocess.run(["sudo", "-n", "pmset", "-a", "disablesleep", "1" if value else "0"], check=True)
    wait(lambda: sleep_is_off() == value, "the setting to arrive")


def wait(condition, what, seconds=20):
    end = time.time() + seconds
    while not condition():
        if time.time() > end:
            raise SystemExit(f"FAILED: waited {seconds} s for {what}")
        time.sleep(0.1)


def check(condition, what):
    if not condition:
        raise SystemExit(f"FAILED: {what}")
    print(f"  ok: {what}", flush=True)


class Guard:
    def __init__(self, binary, user=None):
        command = ["sudo", "-H", "-u", user] if user else []
        self.process = subprocess.Popen(command + [binary, "--awake-guard"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def send(self, message):
        self.process.stdin.write(json.dumps(message).encode() + b"\n")
        self.process.stdin.flush()

    def start(self, seconds):
        self.send({"start": {"version": 3, "deadline": time.time() - REFERENCE + seconds, "seconds": seconds, "rules": {"allowsBattery": False}}})

    def event(self, seconds=None):
        """The next one. None when the guard is gone, or silent for this long."""
        if seconds is not None and not select.select([self.process.stdout], [], [], seconds)[0]:
            return None
        line = self.process.stdout.readline()
        return json.loads(line) if line else None


def set_up_rule(user, as_root=False):
    """With the command from the documentation, as someone would paste it. `as_root`: the way the app has macOS run it."""
    lines = (REPOSITORY / "docs/stay-awake.md").read_text().splitlines()
    command = next(line for line in lines if RULE in line and "$(id -un)" in line)
    command = command.replace("$(id -un)", user)
    shell = ["sudo", "/bin/sh", "-c", command.replace("| sudo ", "| ")] if as_root else ["zsh", "-c", command]
    subprocess.run(shell, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)


def without_other_rights(binary):
    """This machine's own account may run anything as root, so only another one shows what the rule does."""
    user, folder = "keynodtest", pathlib.Path("/tmp/keynod-guard-test")
    app = pathlib.Path(binary).resolve().parents[2]
    subprocess.run(["sudo", "sysadminctl", "-addUser", user, "-password", os.urandom(16).hex()], check=True, stderr=subprocess.DEVNULL)
    try:
        subprocess.run(["sudo", "-H", "-u", user, "sh", "-c", 'mkdir -p -m 700 "$HOME/Library/Application Support/Keynod"'], check=True)
        shutil.copytree(app, folder / app.name, symlinks=True)
        binary = str(folder / app.name / pathlib.Path(binary).resolve().relative_to(app))

        guard = Guard(binary, user)
        guard.send({"check": {}})
        check(guard.event() == {"notStarted": {"_0": "needsSetup"}}, "without the rule, Check says so")
        guard = Guard(binary, user)
        guard.start(600)
        check(guard.event() == {"notStarted": {"_0": "needsSetup"}} and not sleep_is_off(), "and no session turns sleep off")
        guard = Guard(binary, user)
        set_sleep_off(True)
        guard.send({"restore": {"anyones": True}})
        check(guard.event() == {"notStarted": {"_0": "needsSetup"}} and sleep_is_off(), "nor is another app's setting undone")
        set_sleep_off(False)

        set_up_rule("somebody")
        set_up_rule(user, as_root=True)
        rule = subprocess.run(["sudo", "cat", RULE], capture_output=True, text=True, check=True).stdout
        check(rule.count("NOPASSWD") == 2 and "somebody" in rule, "the setup command leaves another account's rule")
        guard = Guard(binary, user)
        guard.send({"check": {}})
        check(guard.event() == {"ready": {}} and not sleep_is_off(), "with the rule, Check says that it works")
        guard = Guard(binary, user)
        guard.start(600)
        check(guard.event() == {"on": {}} and sleep_is_off(), "and so does a session")
        subprocess.run(["sudo", "rm", RULE], check=True)
        guard.send({"stop": {}})
        check(guard.event() == {"stuck": {"_0": "needsSetup"}} and sleep_is_off(), "a rule that is gone is named, and nobody says off")
        set_up_rule(user)
        event = guard.event()
        while event == {"stuck": {"_0": "needsSetup"}}:
            event = guard.event()
        check(event == {"off": {"_0": "stopped"}} and not sleep_is_off(), "with the rule back, sleep comes back on by itself")
    finally:
        subprocess.run(["sudo", "rm", "-f", RULE])
        shutil.rmtree(folder, ignore_errors=True)
        subprocess.run(["sudo", "sysadminctl", "-deleteUser", user], stderr=subprocess.DEVNULL)


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def hold(binary):
    """Stands in for a Keynod that is about to be killed."""
    guard = Guard(binary)
    guard.start(600)
    print(json.dumps([guard.event(), guard.process.pid]), flush=True)
    time.sleep(600)


def main(binary):
    FOLDER.mkdir(mode=0o700, parents=True, exist_ok=True)
    check(not sleep_is_off(), "sleep is on before the test")

    print("A session that is stopped")
    guard = Guard(binary)
    guard.start(600)
    check(guard.event() == {"on": {}}, "it says on")
    check(sleep_is_off() and MARK.exists(), "sleep is off, and the mark is there")
    guard.send({"stop": {}})
    check(guard.event() == {"off": {"_0": "stopped"}}, "it says off")
    check(not sleep_is_off() and not MARK.exists(), "sleep is on again")
    check(guard.process.wait(20) == 0, "the guard is gone")

    print("Keynod is killed")
    keynod = subprocess.Popen([sys.executable, __file__, "--hold", binary], stdout=subprocess.PIPE)
    event, pid = json.loads(keynod.stdout.readline())
    check(event == {"on": {}} and sleep_is_off(), "sleep is off")
    keynod.send_signal(signal.SIGKILL)
    keynod.wait()
    # Its closed input tells the guard. Looking for the parent, which it also does, can take 10 seconds.
    wait(lambda: not sleep_is_off(), "sleep to be on again", 5)
    wait(lambda: not alive(pid), "the guard to be gone")
    check(not MARK.exists(), "sleep is on again, and the guard is gone")

    print("The end of a session")
    guard = Guard(binary)
    guard.start(3)
    check(guard.event() == {"on": {}}, "it says on")
    check(guard.event() == {"off": {"_0": "deadline"}} and not sleep_is_off(), "sleep is on again by itself")

    print("A session that is made shorter")
    guard = Guard(binary)
    guard.start(600)
    check(guard.event() == {"on": {}}, "it says on")
    guard.send({"change": {"deadline": time.time() - REFERENCE + 2, "seconds": 2, "rules": {"allowsBattery": False}}})
    check(guard.event() == {"off": {"_0": "deadline"}} and not sleep_is_off(), "sleep is on again at the new end")

    print("The guard is asked to end")
    for number in signal.SIGTERM, signal.SIGHUP:
        guard = Guard(binary)
        guard.start(600)
        check(guard.event() == {"on": {}}, "it says on")
        guard.process.send_signal(number)
        check(guard.event() == {"off": {"_0": "signal"}} and not sleep_is_off(), "sleep is on again first")

    print("Two guards at once")
    guard, other = Guard(binary), Guard(binary)
    guard.start(600)
    check(guard.event() == {"on": {}}, "the first one says on")
    other.start(600)
    check(other.event() == {"notStarted": {"_0": "busy"}} and sleep_is_off(), "the second one changes nothing")
    other = Guard(binary)
    other.start(600)
    time.sleep(1)
    guard.send({"stop": {}})
    check(guard.event() == {"off": {"_0": "stopped"}}, "the first one says off")
    check(other.event() == {"on": {}} and sleep_is_off() and MARK.exists(), "and one that waited goes on from there")
    other.send({"stop": {}})
    check(other.event() == {"off": {"_0": "stopped"}} and not sleep_is_off(), "sleep is on again")

    print("A Mac that gets too hot")
    guard = Guard(binary)
    guard.start(600)
    check(guard.event() == {"on": {}}, "it says on")
    heat = "com.apple.system.thermalpressurelevel"
    subprocess.run(["sudo", "-n", "notifyutil", "-s", heat, "4", "-p", heat])
    answer = guard.event(25)
    subprocess.run(["sudo", "-n", "notifyutil", "-s", heat, "0", "-p", heat])
    check(answer == {"off": {"_0": "hot"}}, f"critical heat ends it (seen: {answer})")
    check(not sleep_is_off(), "sleep is on again")

    print("The guard is killed too")
    guard = Guard(binary)
    guard.start(600)
    check(guard.event() == {"on": {}}, "it says on")
    guard.process.kill()
    guard.process.wait()
    check(sleep_is_off() and MARK.exists(), "sleep stays off, and the mark says whose it is")
    guard = Guard(binary)
    guard.send({"restore": {"anyones": False}})
    check(guard.event() == {"off": {"_0": "restored"}}, "the next guard turns it back on")
    check(not sleep_is_off() and not MARK.exists(), "sleep is on again")

    print("An account that may do nothing else as root")
    without_other_rights(binary)

    print("Another app turned sleep off")
    set_sleep_off(True)
    guard = Guard(binary)
    guard.start(600)
    check(guard.event() == {"notStarted": {"_0": "takenByOther"}}, "it says so")
    check(sleep_is_off() and not MARK.exists(), "and leaves it alone")
    set_sleep_off(False)

    print("Another app turns sleep on during a session")
    guard = Guard(binary)
    guard.start(600)
    check(guard.event() == {"on": {}}, "it says on")
    set_sleep_off(False)
    check(guard.event() == {"off": {"_0": "turnedOnElsewhere"}} and not MARK.exists(), "the session ends")


if __name__ == "__main__":
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise SystemExit("This changes the sleep setting of the whole Mac; it only runs on GitHub's machines.")
    if sys.argv[1] == "--hold":
        hold(sys.argv[2])
    else:
        try:
            main(sys.argv[1])
        finally:
            subprocess.run(["sudo", "-n", "pmset", "-a", "disablesleep", "0"])
