#!/usr/bin/env python3
"""Hermetic source-pin tests; no credentials, network or app launch."""
import json
import pathlib
import subprocess
import tempfile
import unittest
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
RESOLVE = ROOT / "scripts/resolve-verqod.py"

def run(*args, cwd=None):
    return subprocess.run(args, cwd=cwd, text=True, capture_output=True)

class SourcePinTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.t.name)
        self.source = self.root / "source"
        self.source.mkdir()
        run("git", "init", "-q", cwd=self.source).check_returncode()
        (self.source / "Package.swift").write_text("// synthetic fixture\n")
        (self.source / ".gitignore").write_text(".build/\n")
        run("git", "add", "Package.swift", ".gitignore", cwd=self.source).check_returncode()
        run("git", "-c", "user.name=Fixture", "-c", "user.email=fixture@invalid", "commit", "-qm", "fixture", cwd=self.source).check_returncode()
        self.rev = run("git", "rev-parse", "HEAD", cwd=self.source).stdout.strip()
        self.tree = run("git", "rev-parse", "HEAD^{tree}", cwd=self.source).stdout.strip()
        self.lock = self.root / "lock.json"
        self.lock.write_text(json.dumps({"schema":1,"mode":"private-preview","repository":None,"revision":self.rev,"tree":self.tree}))
        self.target = self.root / "destination"
    def tearDown(self):
        self.t.cleanup()
    def invoke(self, *extra):
        return run(sys.executable, str(RESOLVE), "--lock", str(self.lock), "--destination", str(self.target), "--locked", *extra)
    def test_private_source_exact_materialization(self):
        result = self.invoke("--source", str(self.source))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(run("git", "rev-parse", "HEAD", cwd=self.target).stdout.strip(), self.rev)
        self.assertEqual(run("git", "rev-parse", "HEAD^{tree}", cwd=self.target).stdout.strip(), self.tree)
        self.assertEqual(run("git", "status", "--porcelain", cwd=self.target).stdout, "")
    def test_dirty_sibling_refused_not_overwritten(self):
        self.assertEqual(self.invoke("--source",str(self.source)).returncode,0)
        (self.target/"Package.swift").write_text("dirty")
        self.assertNotEqual(self.invoke("--source",str(self.source)).returncode,0)
        self.assertEqual((self.target/"Package.swift").read_text(),"dirty")
    def test_ignored_artifact_refused_in_locked_checkout(self):
        self.assertEqual(self.invoke("--source",str(self.source)).returncode,0)
        (self.target/".build").mkdir()
        (self.target/".build"/"unexpected").write_text("ignored")
        self.assertNotEqual(self.invoke("--source",str(self.source)).returncode,0)
        self.assertEqual((self.target/".build"/"unexpected").read_text(),"ignored")
    def test_private_release_and_network_absence_refused(self):
        self.assertNotEqual(self.invoke("--release","--source",str(self.source)).returncode,0)
        self.assertNotEqual(self.invoke().returncode,0)
        self.assertFalse(self.target.exists())
    def test_wrong_tree_refused(self):
        value=json.loads(self.lock.read_text());value["tree"]="0"*40
        self.lock.write_text(json.dumps(value))
        self.assertNotEqual(self.invoke("--source",str(self.source)).returncode,0)
        self.assertFalse(self.target.exists())

if __name__ == "__main__":
    unittest.main()
