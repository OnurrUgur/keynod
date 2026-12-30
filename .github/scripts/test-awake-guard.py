#!/usr/bin/env python3
"""Drives the real Stay Awake guard (`Keynod --awake-guard`) with the real sleep setting.

It turns sleep off and on for the whole Mac, so it runs only on GitHub's throwaway macOS machines,
where sudo asks for no password. Usage: test-awake-guard.py <path to the Keynod binary>
"""
import json
import os
import pathlib
import select
import signal
import subprocess
import sys
import time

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
    def __init__(self, binary):
        self.process = subprocess.Popen([binary, "--awake-guard"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)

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
    wait(lambda: not sleep_is_off(), "sleep to be on again")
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
    guard = Guard(binary)
    guard.start(600)
    check(guard.event() == {"on": {}}, "it says on")
    guard.process.send_signal(signal.SIGTERM)
    check(guard.event() == {"off": {"_0": "signal"}} and not sleep_is_off(), "sleep is on again first")

    # Only a look: nobody promises that a virtual Mac passes heat on.
    print("A Mac that gets too hot")
    guard = Guard(binary)
    guard.start(600)
    check(guard.event() == {"on": {}}, "it says on")
    heat = "com.apple.system.thermalpressurelevel"
    subprocess.run(["sudo", "-n", "notifyutil", "-s", heat, "4", "-p", heat])
    answer = guard.event(25)
    subprocess.run(["sudo", "-n", "notifyutil", "-s", heat, "0", "-p", heat])
    print("  seen:", answer)
    if answer is None:
        guard.send({"stop": {}})
        guard.event()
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
