"""Prepare an iPhone build or publish its tag after a verified installation."""

import argparse
import json
import re
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPECS = [Path("apps/ios/OuraApp") / name for name in ("project.yml", "project-ci.yml")]
VERSION = re.compile(r'^    MARKETING_VERSION: "(\d+\.\d+\.\d+)"$', re.MULTILINE)
BUILD = re.compile(r'^    CURRENT_PROJECT_VERSION: "(\d+)"$', re.MULTILINE)


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def project_version():
    versions = set()
    for path in SPECS:
        text = (ROOT / path).read_text(encoding="utf-8")
        versions_found = VERSION.findall(text)
        builds = BUILD.findall(text)
        if len(versions_found) != 1 or len(builds) != 1:
            raise SystemExit(f"Cannot read the app version and build number. Check {path}.")
        versions.add((versions_found[0], int(builds[0])))
    if len(versions) != 1:
        raise SystemExit("The Xcode projects disagree. Match both versions and build numbers.")
    return versions.pop()


def published_builds():
    refs = git("ls-remote", "--tags", "fork", "refs/tags/ios-v*-build-*")
    tags = {}
    for line in refs.splitlines():
        sha, ref = line.split()
        match = re.fullmatch(r"refs/tags/(ios-v[0-9.]+-build-(\d+))\^\{\}", ref)
        if match:
            tags[int(match[2])] = (match[1], sha)
    if not tags:
        raise SystemExit("No annotated iOS tags found. Check the fork remote and the last installed build.")
    return tags


def prepare(version, build, latest):
    if build == latest:
        build += 1
        for path in SPECS:
            file = ROOT / path
            text = file.read_text(encoding="utf-8")
            text = BUILD.sub(f'    CURRENT_PROJECT_VERSION: "{build}"', text)
            file.write_bytes(text.encode("utf-8"))
        git("commit", "--only", "-m", f"Prepare iOS {version} build {build}", "--", *SPECS)
    elif build != latest + 1:
        raise SystemExit(f"Unexpected build {build}. Check the fork and the last published build {latest}.")
    print(f"Build iOS {version} ({build}) from this commit.")
    print(git("rev-parse", "HEAD"))


def verify_installation(version, build, signing_path, install_path):
    signed = json.loads(signing_path.read_text(encoding="utf-8-sig"))
    installed = json.loads(install_path.read_text(encoding="utf-8-sig"))
    bundle = installed.get("bundleIdentifier")
    if not (signed.get("matched_device") is True
            and installed.get("matchesTargetDevice") is True
            and installed.get("source") == "devicectl device info apps"
            and bundle and signed.get("app_id", "").partition(".")[2] == bundle
            and signed.get("version") == installed.get("version") == version
            and str(signed.get("build")) == str(installed.get("bundleVersion")) == str(build)):
        raise SystemExit("The signing and phone reports do not confirm this build. Check the app, device and versions.")


def publish_tag(commit, version, build, published):
    tag = f"ios-v{version}-build-{build}"
    if published.get(build) == (tag, commit):
        return tag
    if build != max(published) + 1:
        raise SystemExit("This build does not follow the latest phone tag. Check the fork before publication.")
    ref = f"refs/tags/{tag}"
    if git("tag", "--list", tag):
        if git("cat-file", "-t", ref) != "tag" or git("rev-parse", ref + "^{}") != commit:
            raise SystemExit(f"The local tag {tag} differs. Check its target before publication.")
    else:
        git("tag", "-a", tag, commit, "-m", f"Open Oura for iOS {version} ({build})")
    git("push", "--no-follow-tags", "fork", ref)
    if published_builds().get(build) != (tag, commit):
        raise SystemExit(f"Cannot confirm {tag}. Check the remote tag before another installation.")
    return tag


def record(args, version, build, published):
    if args.commit != git("rev-parse", "HEAD"):
        raise SystemExit("The checkout changed. Use the exact commit from the build.")
    verify_installation(version, build, args.signing, args.install)
    tag = publish_tag(args.commit, version, build, published)
    branch = "refs/heads/main"
    git("push", "--no-follow-tags", "fork", f"{args.commit}:{branch}")
    if git("ls-remote", "fork", branch).split() != [args.commit, branch]:
        raise SystemExit(f"Cannot confirm the main branch. Check the fork and {tag}.")
    print(f"Verified {tag} at {args.commit} on the fork.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("prepare", help="Commit the next build number or reuse the pending build.")
    publish = commands.add_parser("record", help="Verify the phone reports and publish the source and tag.")
    publish.add_argument("commit", help="Full commit ID from prepare")
    publish.add_argument("signing", type=Path, help="Local signing report")
    publish.add_argument("install", type=Path, help="Local installation report")
    args = parser.parse_args()
    if git("status", "--porcelain", "--untracked-files=no"):
        raise SystemExit("Tracked files changed. Check and commit the intended changes first.")
    version, build = project_version()
    published = published_builds()
    if args.action == "prepare":
        prepare(version, build, max(published))
    else:
        record(args, version, build, published)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"Git failed during {error.cmd[1]}. Check the Git error above and retry.") from error
