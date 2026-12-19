#!/usr/bin/env python3
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of test_manifest.py: the merged manifest of a Robolectric test module."""

import os
import shutil
import tempfile
import unittest
import xml.etree.ElementTree as ET

import test_manifest

ANDROID = "{http://schemas.android.com/apk/res/android}"

SOURCE = """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">

  <application>

    <activity android:name="a.b.FirstActivity" />

    <!-- What a library adds, and the tests must not see. -->
    <meta-data
        android:name="com.google.android.gms.version"
        tools:node="remove" />

    <activity android:name="a.b.SecondActivity" tools:ignore="MissingClass" />

  </application>

</manifest>
"""


class MergeTest(unittest.TestCase):

    def merged(self, text):
        root = ET.fromstring(text)
        test_manifest.merge(root, "io.flutter.app.test", "24", "37")
        return root

    def test_names_the_package_and_the_sdk_levels(self):
        root = self.merged(SOURCE)
        self.assertEqual(root.get("package"), "io.flutter.app.test")
        # First, before the application, where the plugin's merger puts it.
        self.assertEqual([child.tag for child in root], ["uses-sdk", "application"])
        uses_sdk = root.find("uses-sdk")
        self.assertEqual(uses_sdk.get(ANDROID + "minSdkVersion"), "24")
        self.assertEqual(uses_sdk.get(ANDROID + "targetSdkVersion"), "37")

    def test_an_element_marked_for_removal_leaves(self):
        application = self.merged(SOURCE).find("application")
        self.assertEqual(application.findall("meta-data"), [])
        self.assertEqual(
            [activity.get(ANDROID + "name") for activity in application.findall("activity")],
            ["a.b.FirstActivity", "a.b.SecondActivity"],
        )

    def test_no_tools_attribute_is_left(self):
        for element in self.merged(SOURCE).iter():
            for name in element.attrib:
                self.assertFalse(name.startswith("{http://schemas.android.com/tools}"), name)

    def test_another_instruction_is_refused(self):
        source = SOURCE.replace('tools:node="remove"', 'tools:node="replace"')
        with self.assertRaisesRegex(ValueError, 'tools:node="replace"'):
            self.merged(source)

    def test_a_file_that_is_no_manifest_is_refused(self):
        with self.assertRaisesRegex(ValueError, "not <manifest>"):
            self.merged("<resources/>")


class MainTest(unittest.TestCase):

    def setUp(self):
        self.directory = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.directory)

    def test_writes_the_merged_file(self):
        source = os.path.join(self.directory, "source.xml")
        output = os.path.join(self.directory, "merged.xml")
        with open(source, "w", encoding="utf-8") as stream:
            stream.write(SOURCE)
        status = test_manifest.main([
            "--manifest",
            source,
            "--output",
            output,
            "--package",
            "io.flutter.app.test",
            "--min-sdk",
            "24",
            "--target-sdk",
            "37",
        ])
        self.assertEqual(status, 0)
        with open(output, encoding="utf-8") as stream:
            text = stream.read()
        # The prefix the tools read, and no trace of the merger's namespace.
        self.assertIn('xmlns:android="http://schemas.android.com/apk/res/android"', text)
        self.assertIn('android:name="a.b.FirstActivity"', text)
        self.assertIn('package="io.flutter.app.test"', text)
        self.assertNotIn("tools", text)
        self.assertNotIn("com.google.android.gms.version", text)
        self.assertEqual(ET.parse(output).getroot().tag, "manifest")

    def test_reports_an_instruction_it_does_not_carry_out(self):
        source = os.path.join(self.directory, "source.xml")
        output = os.path.join(self.directory, "merged.xml")
        with open(source, "w", encoding="utf-8") as stream:
            stream.write(SOURCE.replace('tools:node="remove"', 'tools:node="removeAll"'))
        status = test_manifest.main([
            "--manifest", source, "--output", output, "--package", "p", "--min-sdk", "24", "--target-sdk", "37"
        ])
        self.assertEqual(status, 1)
        self.assertFalse(os.path.exists(output))


if __name__ == "__main__":
    unittest.main()
