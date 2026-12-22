#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Runs build/zip.py over the files a Bazel zip_bundle's entries name (zip_bundle.bzl).

zip.py stores a symlink as a symlink entry (a macOS framework's), and every
input of a sandboxed action is a symlink, where GN hands the script its build
directory's real files. Each `-i` source is resolved to the file it names
before zip.py sees it -- a directory (the javadoc tree, a tree artifact
whose files the sandbox links one by one) to a copy with its files
resolved, since zip.py keeps a directory's symlinks as symlinks; everything
else is zip.py's own command line. A versioned framework bundle in such a
directory (the universal macOS xcframework's FlutterMacOS.framework; in
profile VMService.framework, an entry of its own) has links of its own,
which that copy resolves with the sandbox's -- and which the sandbox had
already staged as directories: they are made again in the copy
(assemble_directory.py's relink_frameworks), and stored as the links the
recipe's own archive has (`zip -y`). A source that is a symlink output of the
build (a framework bundle's `Versions/Current -> A`, framework.bzl), which
Bazel hands over as the symlink it is, with its relative target, stays one:
that is the entry GN's archive has. The sandbox's own links are absolute.

zip.py stores each file with the mode it has (ZipFile.write), which in GN's
build directory is the file's own and in Bazel's is not: an action's output
is 0555 whatever it holds, a file fetched from CIPD 0600 or 0700. Each
regular file is stored with the mode it ships with instead (modes.py: 0755
for a program, 0644 for the rest), which is the mode GN's archive has.

zip.py's arguments come in a params file, a word a line (`@<file>`), when
Bazel finds them too long for a command line: an archive of some hundreds
of entries makes a longer one than a Windows host starts.

Usage: zip_bundle.py <zip.py> @<params file>
       zip_bundle.py <zip.py> -o <output> -i <source> <destination>...
"""

import os
import runpy
import shutil
import stat
import sys
import tempfile
import zipfile

# assemble_directory.py and modes.py, beside this script.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import assemble_directory  # pylint: disable=wrong-import-position
import modes  # pylint: disable=wrong-import-position


def _store_shipped_modes(windows=None):
  """Has zipfile record a regular file's shipped mode in place of its own.

  ZipFile.write, which zip.py calls for every file, builds the entry with
  ZipInfo.from_file: the file's st_mode in the upper half of external_attr.
  The shipped mode is asked for under the entry's name, which on a Windows
  host (`windows`: this host by default) is what decides it (modes.py).
  """
  from_file = zipfile.ZipInfo.from_file.__func__

  def shipped(cls, filename, arcname=None, **kwargs):
    info = from_file(cls, filename, arcname, **kwargs)
    if not info.is_dir():
      mode = modes.shipped_mode(filename, windows=windows, name=arcname)
      info.external_attr = (stat.S_IFREG | mode) << 16
    return info

  zipfile.ZipInfo.from_file = classmethod(shipped)


def expanded(arguments):
  """The arguments, with the lines of each `@<file>` among them in its place.

  A params file has one argument a line, as Bazel writes it for the rule
  (its `multiline` format: nothing is quoted, so a line is the argument as
  it is, spaces and all).
  """
  out = []
  for argument in arguments:
    if argument.startswith('@'):
      with open(argument[1:], encoding='utf-8') as params:
        out.extend(line.rstrip('\n') for line in params)
    else:
      out.append(argument)
  return out


def main(argv):
  script = argv[1]
  args = expanded(argv[2:])
  with tempfile.TemporaryDirectory() as resolved_trees:
    for i, arg in enumerate(args):
      if arg == '-i' and i + 2 < len(args):
        source = args[i + 1]
        if os.path.islink(source) and not os.path.isabs(os.readlink(source)):
          continue
        source = os.path.realpath(source)
        if os.path.isdir(source):
          # Under the entry's own name: a bundle that is the entry itself
          # (VMService.framework) is known for one by its name.
          name = os.path.basename(args[i + 2].rstrip('/')) or 'tree'
          copy = os.path.join(resolved_trees, str(i), name)
          shutil.copytree(source, copy, symlinks=False)
          assemble_directory.relink_frameworks(copy)
          source = copy
        args[i + 1] = source
    _store_shipped_modes()
    sys.argv = [script] + args
    runpy.run_path(script, run_name='__main__')


if __name__ == '__main__':
  main(sys.argv)
