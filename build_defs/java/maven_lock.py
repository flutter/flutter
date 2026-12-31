#!/usr/bin/env python3
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Writes maven.lock.bzl: Maven artifacts, pinned by sha256, from a list of coordinates.

The list (android_tests.artifacts beside this file) is a dependency closure
Gradle resolved, one `group:artifact:version` per line; this tool finds each
one's file -- the `.aar` or the `.jar`, at maven.google.com first and Maven
Central second, as test_runner/build.gradle's repositories are ordered -- and
records its URL and sha256. A coordinate with neither file is a BOM (a POM
alone) and is left out with a note. The `maven_artifacts` repository rule
(maven.bzl) fetches the files from the lock.

    python3 maven_lock.py --list android_tests.artifacts --output maven.lock.bzl \\
        --source ../../engine/src/flutter/shell/platform/android/test_runner/build.gradle \\
        --source ../../engine/src/flutter/tools/androidx/files.json

The list is Gradle's answer about two files of the tree -- the test runner's
build.gradle and the embedding's own dependencies -- and nothing else tells
when it is out of date: a roll that changes either leaves the list, the lock
and the tests' class path behind (Play Core gave way to Play Feature
Delivery this way, and the tests stopped compiling). So the lock records
each `--source` file's sha256 by the name it was given, and `--check`, which
fetches nothing, fails when a source is no longer the file the list was
resolved from, or when the list and the lock name different artifacts:

    python3 build_defs/java/maven_lock.py --check \\
        --list build_defs/java/android_tests.artifacts --output build_defs/java/maven.lock.bzl

(from the repository's root: a source is found by its name in the lock,
taken from the lock's directory).
"""

import argparse
import hashlib
import os
import sys
import urllib.error
import urllib.request

REPOSITORIES = ["https://maven.google.com", "https://repo1.maven.org/maven2"]
PACKAGINGS = ["aar", "jar"]


def fetch(url):
    try:
        with urllib.request.urlopen(url) as response:
            return response.read()
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise


def read_list(path):
    coordinates = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#"):
                coordinates.append(line)
    return coordinates


def sha256_of(path):
    """The sha256 of a source's text: of its bytes with LF line ends, whichever the checkout gave it."""
    with open(path, "rb") as f:
        return hashlib.sha256(f.read().replace(b"\r\n", b"\n")).hexdigest()


def check(list_path, lock_path):
    """What is wrong between the list, the lock and the lock's sources: messages, none when current."""
    lock = {}
    with open(lock_path, encoding="utf-8") as f:
        exec(f.read(), lock)  # pylint: disable=exec-used
    problems = []
    listed = set(read_list(list_path))
    pinned = set(lock.get("MAVEN_ARTIFACTS", {}))
    without_files = set(lock.get("WITHOUT_FILES", []))
    for coordinate in sorted(listed - pinned - without_files):
        problems.append("%s is in the list and not in the lock" % coordinate)
    for coordinate in sorted((pinned | without_files) - listed):
        problems.append("%s is in the lock and not in the list" % coordinate)
    directory = os.path.dirname(os.path.abspath(lock_path))
    sources = lock.get("SOURCES", {})
    if not sources:
        problems.append("the lock records no source file of the list")
    for name, recorded in sorted(sources.items()):
        path = os.path.normpath(os.path.join(directory, name))
        if not os.path.exists(path):
            problems.append("%s, which the list was resolved from, is gone" % name)
        elif sha256_of(path) != recorded:
            problems.append("%s is not the file the list was resolved from" % name)
    return problems


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--list", required=True, help="The coordinates, one per line; # comments.")
    parser.add_argument("--output", required=True, help="The .bzl file to write (with --check, to read).")
    parser.add_argument(
        "--source",
        action="append",
        default=[],
        help="A file the list was resolved from, by its path from the lock's directory; its sha256 is recorded.",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Fetch and write nothing: fail when the lock is not the list's or a source has changed.",
    )
    args = parser.parse_args(argv)

    if args.check:
        problems = check(args.list, args.output)
        for problem in problems:
            print("%s: %s" % (args.output, problem), file=sys.stderr)
        if problems:
            print(
                "Resolve the tests' closure again (the list's header says how), edit the list, and rerun maven_lock.py.",
                file=sys.stderr,
            )
            return 1
        return 0

    coordinates = read_list(args.list)
    directory = os.path.dirname(os.path.abspath(args.output))
    sources = {}
    for name in args.source:
        sources[name] = sha256_of(os.path.normpath(os.path.join(directory, name)))

    entries = {}
    without_files = []
    for coordinate in coordinates:
        group, artifact, version = coordinate.split(":")
        path = "%s/%s/%s/%s-%s" % (group.replace(".", "/"), artifact, version, artifact, version)
        found = None
        for repository in REPOSITORIES:
            for packaging in PACKAGINGS:
                url = "%s/%s.%s" % (repository, path, packaging)
                content = fetch(url)
                if content is not None:
                    found = (packaging, url, hashlib.sha256(content).hexdigest())
                    break
            if found:
                break
        if found is None:
            print(f"note: {coordinate}: no .aar or .jar (a BOM); left out", file=sys.stderr)
            without_files.append(coordinate)
            continue
        entries[coordinate] = found
        print(f"{coordinate} {found[0]} {found[2][:12]}", file=sys.stderr)

    with open(args.output, "w", encoding="utf-8") as out:
        out.write("# GENERATED by build_defs/java/maven_lock.py from android_tests.artifacts; do not edit.\n")
        out.write('"""The Maven artifacts of the Android embedding\'s Java tests, pinned.\n\n')
        out.write("Each entry is the artifact's packaging (aar or jar), its file's URL and the\n")
        out.write("file's sha256 (maven.bzl's maven_artifacts fetches them). SOURCES are the\n")
        out.write("files the list was resolved from, each with its sha256 on that day, and\n")
        out.write("WITHOUT_FILES the list's coordinates that have no file (BOMs): what\n")
        out.write("maven_lock.py --check reads.\n")
        out.write('"""\n\n')
        out.write("SOURCES = {\n")
        for name, sha256 in sorted(sources.items()):
            out.write(f'    "{name}": "{sha256}",\n')
        out.write("}\n\n")
        out.write("WITHOUT_FILES = [\n")
        for coordinate in sorted(without_files):
            out.write(f'    "{coordinate}",\n')
        out.write("]\n\n")
        out.write("MAVEN_ARTIFACTS = {\n")
        for coordinate, (packaging, url, sha256) in sorted(entries.items()):
            out.write(f'    "{coordinate}": {{\n')
            out.write(f'        "packaging": "{packaging}",\n')
            out.write(f'        "sha256": "{sha256}",\n')
            out.write(f'        "url": "{url}",\n')
            out.write("    },\n")
        out.write("}\n")
    print(f"{len(entries)} artifacts -> {args.output}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
