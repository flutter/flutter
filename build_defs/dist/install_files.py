#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Lays an install's files into GN's build directory, for a Windows host (install.bzl).

    install_files.py <manifest> [<destination>]

An install's own executable is a shell script on Linux and macOS. Windows
starts no shell script, and has none of the script's tools: there the
executable is a batch file of one command, which starts this program with
the install's manifest -- a JSON file the rule writes:

    {
      "name": "windows_host_debug",
      "manifest": "<the manifest's own runfiles path>",
      "default": "engine/src/out/ci/host_debug",
      "staging": "windows_host_debug.files",
      "symlink_targets": "windows_host_debug.files/symlink_targets",
      "entries": [["file", "zip_archives/windows-x64/artifacts.zip"],
                  ["directory", "gen/dart-pkg/sky_engine"],
                  ["symlink", "FlutterMacOS.framework/Versions/Current"]]
    }

It does what the script does, step for step. The destination is the
argument, or the manifest's default; a relative one is under the checkout
(BUILD_WORKSPACE_DIRECTORY, which `bazel run` sets). What is at an entry's
path goes first, before any directory is made; then the directories; then
each entry is copied from the runfiles tree, where the rule put it under the
staging directory by its index in the list -- a directory with what is in
it, a symlink as the link its line of the targets file names; and at the end
every file gets the mode it ships with (modes.py).

The runfiles tree is found from the manifest: its path ends with the
manifest's runfiles path. So the program runs from any directory.
"""

import json
import os
import shutil
import stat
import sys

# modes.py, beside this script.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import modes  # pylint: disable=wrong-import-position


class InstallError(Exception):
  """A reason the install cannot run, for the user."""


def read_manifest(path):
  """The manifest at `path` and the root of the runfiles tree that holds it."""
  with open(path, encoding='utf-8') as manifest_file:
    manifest = json.load(manifest_file)
  absolute = os.path.abspath(path).replace('\\', '/')
  own = manifest['manifest']
  if not absolute.endswith('/' + own):
    raise InstallError(f'{path} is not at {own} of a runfiles tree')
  return manifest, absolute[:-len(own) - 1]


def destination(manifest, argument, environ):
  """Where the install lays its files: `argument`, else the manifest's default.

  A relative path is under the checkout, which `bazel run` names in
  BUILD_WORKSPACE_DIRECTORY; without it the install does not run.
  """
  checkout = environ.get('BUILD_WORKSPACE_DIRECTORY')
  if not checkout:
    raise InstallError(f"{manifest['name']} runs under bazel run")
  chosen = argument or manifest['default']
  return chosen if os.path.isabs(chosen) else os.path.join(checkout, chosen)


def _writable(path):
  """Makes `path` writable: Windows removes no read-only file."""
  os.chmod(path, stat.S_IMODE(os.lstat(path).st_mode) | stat.S_IWUSR)


def _remove_file(path):
  """Removes the file or link at `path`, read-only or not."""
  try:
    os.remove(path)
  except PermissionError:
    _writable(path)
    os.remove(path)


def _remove_tree(path):
  """Removes the directory at `path` with all that is in it, read-only or not."""
  for directory, names, files in os.walk(path, topdown=False):
    _writable(directory)
    for name in files:
      _remove_file(os.path.join(directory, name))
    for name in names:
      inner = os.path.join(directory, name)
      if os.path.islink(inner):
        _remove_file(inner)
      else:
        os.rmdir(inner)
  os.rmdir(path)


def remove_existing(dest, entries):
  """Removes what is at each entry's path: `rm -f` for a file, `rm -rf` for the rest.

  A file's path that holds a directory is an error, as it is for `rm -f`.
  """
  for kind, path in entries:
    full = os.path.join(dest, path)
    if not os.path.lexists(full):
      continue
    if kind != 'file' and os.path.isdir(full) and not os.path.islink(full):
      _remove_tree(full)
    else:
      _remove_file(full)


def make_directories(dest, entries):
  """Makes each entry's directory: a directory entry's own, the others' parents."""
  directories = {path if kind == 'directory' else os.path.dirname(path) for kind, path in entries}
  for directory in sorted(directories):
    os.makedirs(os.path.join(dest, directory) if directory else dest, exist_ok=True)


def symlink_targets(root, manifest):
  """The targets of the manifest's symlink entries, by index: the targets file's lines."""
  path = manifest.get('symlink_targets')
  if not path:
    return {}
  targets = {}
  with open(os.path.join(root, path), encoding='utf-8') as targets_file:
    for line in targets_file:
      index, _, target = line.rstrip('\n').partition('\t')
      targets[int(index)] = target
  return targets


def _copy_file(source, target):
  """`cp -f`: the content and the mode; a target that cannot be written is replaced."""
  try:
    shutil.copy(source, target)
  except PermissionError:
    _remove_file(target)
    shutil.copy(source, target)


def _copy_directory(source, target):
  """`cp -r source/. target`, then every directory writable.

  Bazel's output directories are read-only and a copy keeps the mode; the
  next install must be able to replace what is inside.
  """
  shutil.copytree(source, target, symlinks=True, copy_function=shutil.copy, dirs_exist_ok=True)
  for directory, _, _ in os.walk(target):
    _writable(directory)


def copy_entries(root, manifest, dest):
  """Copies each entry from the staging directory, where it is under its index."""
  targets = symlink_targets(root, manifest)
  for index, (kind, path) in enumerate(manifest['entries']):
    source = os.path.join(root, manifest['staging'], str(index))
    target = os.path.join(dest, path)
    if kind == 'directory':
      _copy_directory(source, target)
    elif kind == 'symlink':
      os.symlink(targets[index], target)
    else:
      _copy_file(source, target)


def install(manifest_path, argument, environ):
  """Lays the files of the manifest at `manifest_path`; the destination and their number."""
  manifest, root = read_manifest(manifest_path)
  dest = destination(manifest, argument, environ)
  entries = manifest['entries']
  remove_existing(dest, entries)
  make_directories(dest, entries)
  copy_entries(root, manifest, dest)
  modes.set_shipped_modes(dest, [path for kind, path in entries if kind != 'symlink'])
  return dest, len(entries)


def main(argv):
  if len(argv) not in (2, 3):
    print('usage: install_files.py <manifest> [<destination>]', file=sys.stderr)
    return 2
  try:
    dest, count = install(argv[1], argv[2] if len(argv) == 3 else None, os.environ)
  except InstallError as error:
    print(error, file=sys.stderr)
    return 1
  print(f'{count} files into {dest}')
  return 0


if __name__ == '__main__':
  sys.exit(main(sys.argv))
