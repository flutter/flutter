# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Runs a script of the tree as checkout_script_test does, under `bazel test` on Windows.

On the other hosts the test's launcher is a shell script
(checkout_script_test.bzl, whose opening is checkout_view.bzl's prologue). A
Windows test is started by a batch file, which has no shell to hand that
prologue to; this is the same launcher for it, in the language of the
scripts it runs:

- the view: under TEST_TMPDIR, real directories down to the script's own
  directory, a link to everything beside that path in the runfiles, and the
  directory itself a copy, which the script may write in. A link is a
  symbolic link where the account may make one; otherwise a junction to a
  directory and a hard link to a file, and a copy when neither can be made;
- HOME and USERPROFILE name a directory of the test's own, and
  FLUTTER_BUILD_DIRECTORY the view's build directory, which exists;
- `{build_directory}` in one of the script's arguments is that directory,
  and `{engine_src}` the view's engine/src;
- with --in-checkout there is no view: the working directory is the script's
  directory in the source tree, found through the runfiles' symbolic link
  or, where the runfiles are copies, in the runfiles manifest.

The script runs under the interpreter that runs this file, told to write no
bytecode beside the sources, and its exit code is this program's. The
script and the build directory are named by their runfiles paths.

Usage: checkout_script_run.py [--in-checkout] <script> <build directory> [arguments...]
"""

import os
import shutil
import subprocess
import sys

try:
  import _winapi
except ImportError:  # Any host but Windows.
  _winapi = None

IN_CHECKOUT = '--in-checkout'
BUILD_DIRECTORY = '{build_directory}'
ENGINE_SRC = '{engine_src}'


def link(source, destination, symlink=os.symlink):
  """Makes `destination` stand for `source`; returns how.

  A symbolic link ('symlink') where the account may make one; otherwise, for
  a directory, a junction ('junction', Windows) or a copy ('copy'), and for a
  file a hard link ('hardlink') or a copy.
  """
  directory = os.path.isdir(source)
  try:
    symlink(source, destination, target_is_directory=directory)
    return 'symlink'
  except OSError:
    pass
  if directory:
    if _winapi is not None:
      try:
        _winapi.CreateJunction(source, destination)
        return 'junction'
      except OSError:
        pass
    shutil.copytree(source, destination)
    return 'copy'
  try:
    os.link(source, destination)
    return 'hardlink'
  except OSError:
    shutil.copyfile(source, destination)
    return 'copy'


def make_view(root, tree, directory, symlink=os.symlink):
  """The writable view of the runfiles directory `root` at `tree`.

  Real directories down to `directory` (a runfiles path with slashes), a
  link (see link) to every entry beside that path, and the directory itself
  a copy. Returns the copy's path.
  """
  path = ''
  for part in [part for part in directory.split('/') if part]:
    os.makedirs(os.path.join(tree, path), exist_ok=True)
    for name in sorted(os.listdir(os.path.join(root, path))):
      if name != part:
        link(os.path.join(root, path, name), os.path.join(tree, path, name), symlink=symlink)
    path = os.path.join(path, part)
  copy = os.path.join(tree, path)
  shutil.copytree(os.path.join(root, path), copy)
  return copy


def inside(directory, path):
  """Whether `path` lies under `directory` (both real paths)."""
  try:
    common = os.path.commonpath([directory, path])
  except ValueError:  # Two drives.
    return False
  return os.path.normcase(common) == os.path.normcase(directory)


def manifest_entry(manifest, key):
  """The file a runfiles manifest names for the runfiles path `key`, or None.

  A line is the runfiles path, a space and the file; a line that begins with
  a space carries a path with a space in it, written with `\\s` for a space,
  `\\n` for a line end and `\\b` for a backslash.
  """
  with open(manifest, encoding='utf-8') as lines:
    for line in lines:
      line = line.rstrip('\r\n')
      escaped = line.startswith(' ')
      name, _, target = (line[1:] if escaped else line).partition(' ')
      if escaped:
        name, target = [
            word.replace('\\s', ' ').replace('\\n', '\n').replace('\\b', '\\')
            for word in (name, target)
        ]
      if name == key:
        return target or None
  return None


def manifests(root, environment):
  """The runfiles manifests there may be for the runfiles directory `root`, the likeliest first."""
  found = []
  if environment.get('RUNFILES_MANIFEST_FILE'):
    found.append(environment['RUNFILES_MANIFEST_FILE'])
  runfiles = os.path.dirname(root)
  found += [os.path.join(runfiles, 'MANIFEST'), runfiles + '_manifest']
  return [manifest for manifest in found if os.path.isfile(manifest)]


def source_file(root, script, environment):
  """The file of the source tree that the runfiles path `script` stands for.

  Through the runfiles' symbolic link where there is one; where the file in
  the runfiles is a copy (its real path stays under the runfiles), by the
  runfiles manifest, which names the source. A file found by neither is
  returned as it lies in the runfiles.
  """
  runfiles = os.path.realpath(os.path.dirname(root))
  real = os.path.realpath(os.path.join(root, script))
  if not inside(runfiles, real):
    return real
  key = os.path.basename(root) + '/' + script
  for manifest in manifests(root, environment):
    target = manifest_entry(manifest, key)
    if target and os.path.isfile(target):
      return os.path.realpath(target)
  return real


def checkout_run(root, script, arguments, environment):
  """Where and how the script runs in the checkout itself: (directory, script, arguments).

  None, with a message, for an argument that names the view.
  """
  for argument in arguments:
    if BUILD_DIRECTORY in argument or ENGINE_SRC in argument:
      sys.stderr.write(
          'checkout_script_run.py: %s: a test in the checkout has no view to name\n' % argument
      )
      return None
  directory, name = os.path.split(source_file(root, script, environment))
  return directory, name, arguments


def view_run(root, script, build_directory, arguments, environment):
  """Where and how the script runs in a view of its own: (directory, script, arguments).

  The view is made under the test's temporary directory; its build directory
  is made and named to the script (FLUTTER_BUILD_DIRECTORY, in
  `environment`), and the arguments' placeholders are expanded.
  """
  tree = os.path.join(environment['TEST_TMPDIR'], 'tree')
  directory = make_view(root, tree, os.path.dirname(script))
  view_build_directory = os.path.join(tree, *build_directory.split('/'))
  os.makedirs(view_build_directory, exist_ok=True)
  environment['FLUTTER_BUILD_DIRECTORY'] = view_build_directory
  engine_src = os.path.join(tree, 'engine', 'src')
  arguments = [
      argument.replace(BUILD_DIRECTORY, view_build_directory).replace(ENGINE_SRC, engine_src)
      for argument in arguments
  ]
  return directory, os.path.basename(script), arguments


def main(argv, environment=None, root=None):
  environment = dict(os.environ if environment is None else environment)
  words = argv[1:]
  in_checkout = words[:1] == [IN_CHECKOUT]
  if in_checkout:
    words = words[1:]
  if len(words) < 2:
    sys.stderr.write(__doc__.rsplit('\n\n', maxsplit=1)[-1])
    return 2
  script, build_directory, arguments = words[0], words[1], words[2:]
  # The runfiles directory of this repository: bazel test's working directory.
  root = os.path.abspath(os.getcwd() if root is None else root)
  temporary = environment.get('TEST_TMPDIR')
  if not temporary:
    sys.stderr.write(
        'checkout_script_run.py: TEST_TMPDIR is not set; this is a launcher for `bazel test`\n'
    )
    return 2
  home = os.path.join(temporary, 'home')
  os.makedirs(home, exist_ok=True)
  environment['HOME'] = home
  environment['USERPROFILE'] = home
  environment['PYTHONDONTWRITEBYTECODE'] = '1'
  if in_checkout:
    run = checkout_run(root, script, arguments, environment)
  else:
    run = view_run(root, script, build_directory, arguments, environment)
  if run is None:
    return 2
  directory, name, arguments = run
  return subprocess.call([sys.executable, name] + arguments, cwd=directory, env=environment)


if __name__ == '__main__':
  sys.exit(main(sys.argv))
