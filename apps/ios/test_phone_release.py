"""Test iPhone releases with a local Git remote and sample device reports."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


TAG44 = "ios-v0.1.3-build-44"
TAG45 = "ios-v0.1.3-build-45"
CLI = Path("apps/ios/phone_release.py")
SPECS = [CLI.parent / "OuraApp" / name for name in ("project.yml", "project-ci.yml")]


def settings(build):
    return ('settings:\n  base:\n    MARKETING_VERSION: "0.1.3"\n'
            f'    CURRENT_PROJECT_VERSION: "{build}"\n')


class PhoneReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.repo = root / "repo"
        self.fork = root / "fork.git"
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=str(root / "gitconfig"),
                        GIT_ALLOW_PROTOCOL="file")
        (self.repo / SPECS[0].parent).mkdir(parents=True)
        shutil.copyfile(Path(__file__).with_name(CLI.name), self.repo / CLI)
        for path in SPECS:
            (self.repo / path).write_text(settings(44), encoding="utf-8")
        self.git("init", "-b", "main")
        self.git("config", "user.name", "Release Test")
        self.git("config", "user.email", "release@example.invalid")
        self.git("add", "apps")
        self.git("commit", "-m", "Build 44")
        self.git("tag", "-a", TAG44, "-m", "Installed build 44")
        self.git("init", "--bare", "-b", "main", self.fork)
        self.git("remote", "add", "fork", self.fork)
        self.git("push", "-u", "fork", "main", TAG44)
        self.initial = self.git("rev-parse", "HEAD")
        self.signing = root / "signing.json"
        self.install = root / "install.json"
        self.signing.write_text(json.dumps({
            "matched_device": True, "app_id": "TEAMID1234.test.myapp", "version": "0.1.3", "build": "45",
        }), encoding="utf-8")
        self.install.write_text(json.dumps({
            "source": "devicectl device info apps", "matchesTargetDevice": True,
            "bundleIdentifier": "test.myapp", "version": "0.1.3", "bundleVersion": "45",
        }), encoding="utf-8")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env, text=True).strip()

    def remote(self, *args):
        return self.git("--git-dir", self.fork, *args)

    def release(self, *args, success):
        result = subprocess.run([sys.executable, CLI, *args], cwd=self.repo, env=self.env,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result.stdout

    def prepare(self, build):
        output = self.release("prepare", success=True)
        commit = self.git("rev-parse", "HEAD")
        self.assertIn(commit, output)
        self.assertCountEqual(self.git("diff", "--name-only", "HEAD^", "HEAD").splitlines(),
                              [path.as_posix() for path in SPECS])
        for path in SPECS:
            self.assertEqual(self.git("show", f"HEAD:{path.as_posix()}"), settings(build).strip())
        return commit

    def assert_unpublished(self):
        self.assertEqual(self.remote("rev-parse", "main"), self.initial)
        self.assertEqual(self.remote("tag", "--list"), TAG44)

    def test_prepare_and_record_twice_then_prepare_next_build(self):
        self.git("tag", "-a", "unrelated", "-m", "Local tag")
        commit = self.prepare(45)
        self.assertEqual(self.prepare(45), commit)
        self.assert_unpublished()
        args = ("record", commit, self.signing, self.install)
        self.release(*args, success=True)
        self.assertEqual(self.remote("rev-parse", "main"), commit)
        self.assertEqual(self.remote("cat-file", "-t", TAG45), "tag")
        self.assertEqual(self.remote("rev-parse", TAG45 + "^{}"), commit)
        self.assertEqual(self.remote("tag", "--list").splitlines(), [TAG44, TAG45])
        refs = self.remote("show-ref")
        self.release(*args, success=True)
        self.assertEqual(self.remote("show-ref"), refs)
        self.assertNotEqual(self.prepare(46), commit)
        self.assertEqual(self.remote("show-ref"), refs)

    def test_record_rejects_wrong_reports_and_changed_commit(self):
        commit = self.prepare(45)
        args = ("record", commit, self.signing, self.install)
        for path, key, value in [(self.signing, "matched_device", False),
                                 (self.install, "bundleIdentifier", "test.other"),
                                 (self.install, "bundleVersion", "44")]:
            with self.subTest(field=key):
                original = path.read_text(encoding="utf-8")
                path.write_text(json.dumps({**json.loads(original), key: value}), encoding="utf-8")
                self.release(*args, success=False)
                self.assert_unpublished()
                path.write_text(original, encoding="utf-8")
        self.git("commit", "--allow-empty", "-m", "Change after the build")
        self.release(*args, success=False)
        self.assert_unpublished()
        self.assertEqual(self.git("tag", "--list"), TAG44)

    def test_failed_push_keeps_the_release_available_for_retry(self):
        commit = self.prepare(45)
        args = ("record", commit, self.signing, self.install)
        self.remote("config", "receive.hideRefs", "refs/tags/" + TAG45)
        self.release(*args, success=False)
        self.remote("config", "--unset", "receive.hideRefs")
        self.assert_unpublished()
        local_tag = self.git("rev-parse", TAG45)
        self.remote("config", "receive.hideRefs", "refs/heads/main")
        self.release(*args, success=False)
        self.remote("config", "--unset", "receive.hideRefs")
        self.assertEqual(self.remote("rev-parse", "main"), self.initial)
        self.assertEqual(self.remote("rev-parse", TAG45), local_tag)
        self.release(*args, success=True)
        self.assertEqual(self.remote("rev-parse", TAG45), local_tag)
        self.assertEqual(self.remote("rev-parse", "main"), commit)

    def test_prepare_rejects_different_build_numbers(self):
        (self.repo / SPECS[1]).write_text(settings(43), encoding="utf-8")
        self.git("commit", "-am", "Change only one project")
        commit = self.git("rev-parse", "HEAD")
        self.release("prepare", success=False)
        self.assertEqual(self.git("rev-parse", "HEAD"), commit)
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.assert_unpublished()


if __name__ == "__main__":
    unittest.main()
