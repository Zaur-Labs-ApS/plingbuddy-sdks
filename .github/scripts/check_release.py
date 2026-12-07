"""Check that the repository is ready to release a version, and write its notes.

Every SDK shares one version: the release tag. This checks that each place
that names it does, and that each changelog has a dated section for it, so a
tag can't publish one SDK at a version another one doesn't have.

Usage: python3 .github/scripts/check_release.py <version> [--notes <file>]

With --notes, the three changelogs' sections for the version are written to
the file as the GitHub release's notes. Exits with 1 and lists every problem
when something doesn't match.
"""

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

VERSION_PATTERN = re.compile(r"^\d+\.\d+\.\d+$")

# Each file, and the pattern whose one group has to be the version.
VERSION_SOURCES = [
    ("android/plingbuddy-android/build.gradle.kts", r'^version = "([^"]+)"$'),
    ("flutter/android/build.gradle.kts", r'"com\.plingbuddy:plingbuddy-android:([^"]+)"'),
    ("PlingBuddySDK.podspec", r"^\s*s\.version\s*=\s*'([^']+)'"),
    ("PlingBuddyExtension.podspec", r"^\s*s\.version\s*=\s*'([^']+)'"),
    ("flutter/ios/plingbuddy.podspec", r"^\s*s\.version\s*=\s*'([^']+)'"),
    ("flutter/ios/plingbuddy/Package.swift", r'plingbuddy-sdks\.git", exact: "([^"]+)"'),
    ("flutter/pubspec.yaml", r"^version: (\S+)$"),
    # Where the published Flutter example gets the iOS SDK without this repository.
    ("flutter/example/ios/Podfile", r":tag => '([^']+)'"),
    # The install steps in the docs.
    ("docs/ios/index.md", r"(?:from: \"|:tag => ')([^\"']+)"),
    ("docs/ios/notifications.md", r":tag => '([^']+)'"),
    ("docs/android/index.md", r'"com\.plingbuddy:plingbuddy-android:([^"]+)"'),
    ("docs/flutter/index.md", r"(?:flutter pub add plingbuddy:|:tag => ')([^'\s]+?)(?:'|\s)"),
    ("docs/flutter/ios-setup.md", r":tag => '([^']+)'"),
]

CHANGELOGS = [
    ("iOS", "ios/CHANGELOG.md"),
    ("Android", "android/CHANGELOG.md"),
    ("Flutter", "flutter/CHANGELOG.md"),
]


def version_problems(version):
    """Return a message for every file that doesn't name the version wherever it names one."""
    problems = []
    for relative_path, pattern in VERSION_SOURCES:
        text = (ROOT / relative_path).read_text()
        found = re.findall(pattern, text, flags=re.MULTILINE)
        if not found or set(found) != {version}:
            problems.append(f"{relative_path}: expected {version}, found {found or 'nothing'}")
    return problems


def changelog_section(text, version):
    """Return the body of the changelog's section for the version, or None."""
    match = re.search(
        rf"^## {re.escape(version)}\n(.*?)(?=^## |\Z)", text, flags=re.MULTILINE | re.DOTALL
    )
    return match.group(1).strip() if match else None


def changelog_problems_and_notes(version):
    """Return the changelogs' problems and the release notes made from them."""
    problems = []
    notes = []
    for platform_name, relative_path in CHANGELOGS:
        section = changelog_section((ROOT / relative_path).read_text(), version)
        if section is None:
            problems.append(f"{relative_path}: no '## {version}' section")
            continue
        if not re.match(r"^Released \d{4}-\d{2}-\d{2}\.", section):
            problems.append(f"{relative_path}: the {version} section doesn't start with 'Released YYYY-MM-DD.'")
        notes.append(f"## {platform_name}\n\n{section}\n")
    return problems, "\n".join(notes)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("version")
    parser.add_argument("--notes", type=Path, help="write the release notes to this file")
    arguments = parser.parse_args()

    if not VERSION_PATTERN.match(arguments.version):
        print(f"{arguments.version} isn't a release version such as 1.2.0", file=sys.stderr)
        return 1

    problems = version_problems(arguments.version)
    changelog_problems, notes = changelog_problems_and_notes(arguments.version)
    problems += changelog_problems
    if problems:
        for problem in problems:
            print(f"::error::{problem}")
        return 1

    if arguments.notes:
        arguments.notes.write_text(notes)
    print(f"Everything names {arguments.version}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
