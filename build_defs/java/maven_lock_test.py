#!/usr/bin/env python3
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of maven_lock.py --check: the list, the lock and the files the list was resolved from."""

import os
import shutil
import tempfile
import unittest

import maven_lock

LOCK = '''"""A lock."""

SOURCES = {
    "sources/build.gradle": "%(gradle)s",
    "sources/files.json": "%(files)s",
}

WITHOUT_FILES = [
    "org.example:bom:1.0",
]

MAVEN_ARTIFACTS = {
    "org.example:first:1.0": {
        "packaging": "jar",
        "sha256": "00",
        "url": "https://example.invalid/first-1.0.jar",
    },
    "org.example:second:2.0": {
        "packaging": "aar",
        "sha256": "11",
        "url": "https://example.invalid/second-2.0.aar",
    },
}
'''

LIST = """# A comment.
org.example:first:1.0

org.example:second:2.0
org.example:bom:1.0
"""


class CheckTest(unittest.TestCase):

    def setUp(self):
        self.directory = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.directory)
        os.mkdir(os.path.join(self.directory, "sources"))
        self.write("sources/build.gradle", "testImplementation 'org.example:first:1.0'\n")
        self.write("sources/files.json", "[]\n")
        self.write("the.list", LIST)
        self.write(
            "the.lock.bzl",
            LOCK % {
                "gradle": self.sha256("sources/build.gradle"),
                "files": self.sha256("sources/files.json"),
            },
        )

    def path(self, name):
        return os.path.join(self.directory, name)

    def write(self, name, text):
        with open(self.path(name), "w", encoding="utf-8") as stream:
            stream.write(text)

    def sha256(self, name):
        # As the lock's writer records it (maven_lock.main): of the text
        # with LF line ends. write() goes through the host's text mode, so
        # a Windows host's file has CRLF ends on the disk, as a checkout's
        # has there.
        return maven_lock.sha256_of(self.path(name))

    def problems(self):
        return maven_lock.check(self.path("the.list"), self.path("the.lock.bzl"))

    def test_a_current_lock_has_no_problem(self):
        self.assertEqual(self.problems(), [])
        self.assertEqual(
            maven_lock.main(["--check", "--list", self.path("the.list"), "--output", self.path("the.lock.bzl")]),
            0,
        )

    def test_a_coordinate_the_lock_lacks(self):
        self.write("the.list", LIST + "org.example:third:3.0\n")
        self.assertEqual(self.problems(), ["org.example:third:3.0 is in the list and not in the lock"])

    def test_a_coordinate_the_list_dropped(self):
        self.write("the.list", LIST.replace("org.example:second:2.0\n", ""))
        self.assertEqual(self.problems(), ["org.example:second:2.0 is in the lock and not in the list"])

    def test_a_coordinate_without_a_file_is_the_lock_s_too(self):
        self.write("the.list", LIST.replace("org.example:bom:1.0\n", ""))
        self.assertEqual(self.problems(), ["org.example:bom:1.0 is in the lock and not in the list"])

    def test_a_source_that_changed(self):
        self.write("sources/build.gradle", "testImplementation 'org.example:other:1.0'\n")
        self.assertEqual(
            self.problems(),
            ["sources/build.gradle is not the file the list was resolved from"],
        )
        self.assertEqual(
            maven_lock.main(["--check", "--list", self.path("the.list"), "--output", self.path("the.lock.bzl")]),
            1,
        )

    def test_a_source_with_a_windows_checkout_s_line_ends_is_the_same_file(self):
        with open(self.path("sources/build.gradle"), "wb") as stream:
            stream.write(b"testImplementation 'org.example:first:1.0'\r\n")
        self.assertEqual(self.problems(), [])

    def test_a_source_that_is_gone(self):
        os.remove(self.path("sources/files.json"))
        self.assertEqual(self.problems(), ["sources/files.json, which the list was resolved from, is gone"])

    def test_a_lock_without_sources(self):
        with open(self.path("the.lock.bzl"), encoding="utf-8") as stream:
            text = stream.read()
        start = text.index("SOURCES = {")
        end = text.index("}\n", start) + 2
        self.write("the.lock.bzl", text[:start] + text[end:])
        self.assertEqual(self.problems(), ["the lock records no source file of the list"])


if __name__ == "__main__":
    unittest.main()
