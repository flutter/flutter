# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A Windows test's launcher: a batch file of one command.

A test built for Windows (`@platforms//os:windows`) is started by a batch
file, not by a shell script: Windows starts neither a `.sh` file nor a file
with a `#!` line. The test rules write the same launcher there in this
form -- one command of quoted words, named by their runfiles paths (the root
.bazelrc lays a runfiles tree for a Windows test: --enable_runfiles), then
the test's own arguments -- and whatever a shell launcher does besides is
done by a program in Python that the command starts
(testing/gtest_parallel_run.py, checkout_script_run.py).
"""

def batch_word(word):
    """A word of a batch file's command.

    In quotes, which cmd.exe takes off a program's name and passes on with
    an argument. It has no way to carry a quote inside them, and expands
    %name%: a word holding either fails the build.

    Args:
      word: the word.

    Returns:
      the word in double quotes.
    """
    if "\"" in word or "%" in word:
        fail("a word of a Windows test launcher can hold neither a quote nor a percent sign: %r" % word)
    return "\"" + word + "\""

def batch_path(path):
    """A runfiles path as cmd.exe wants a program's: with backslashes.

    Args:
      path: the path, with slashes.

    Returns:
      the path with backslashes.
    """
    return path.replace("/", "\\")

def batch_launcher(words):
    """The batch file of a test: one command, and its exit code.

    As a shell launcher's one `exec` line: the words, then the test's own
    arguments (`%*`); the batch file ends with the command's exit code.

    Args:
      words: the command's words, the program first (batch_path).

    Returns:
      the file's content, with the line ends cmd.exe expects.
    """
    return "@echo off\r\n" + " ".join([batch_word(w) for w in words]) + " %*\r\nexit /b %ERRORLEVEL%\r\n"
