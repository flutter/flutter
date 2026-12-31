# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""The prebuilt Dart SDK's programs among the SDK's files, on any host.

The SDK's repository names a program by one label on every host
(`//:bin/dart`; engine/src/flutter/build/bazel/third_party/dart_sdk/
BUILD.dart_sdk.bazel): on a Windows host the label is an alias of
`bin/dart.exe`, and the file behind a label has the host's own name. A rule
that picks the program out of the SDK's files has to know both.
"""

def sdk_dart(files):
    """The SDK's `dart` among the SDK's files: `bin/dart`, in a Windows host's SDK `bin/dart.exe`.

    Args:
      files: the files of the SDK (its `//:dart`).

    Returns:
      The program's file, or None unless the files hold exactly one.
    """
    found = [
        file
        for file in files
        if file.basename in ("dart", "dart.exe") and file.dirname.endswith("/bin")
    ]
    return found[0] if len(found) == 1 else None
