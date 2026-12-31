# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of checkout_script_run.py: the view, the script's run, the checkout's directory."""

import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

import checkout_script_run

# A script that reports how it was run, writes beside itself and ends with
# the status it is told.
SCRIPT = """import json
import os
import sys

with open('fixture.txt', encoding='utf-8') as fixture:
  read = fixture.read()
with open(os.environ['REPORT'], 'w', encoding='utf-8') as report:
  json.dump({
      'cwd': os.getcwd(),
      'argv': sys.argv[1:],
      'home': os.environ.get('HOME'),
      'profile': os.environ.get('USERPROFILE'),
      'build_directory': os.environ.get('FLUTTER_BUILD_DIRECTORY'),
      'bytecode': os.environ.get('PYTHONDONTWRITEBYTECODE'),
      'fixture': read,
  }, report)
with open('written.txt', 'w', encoding='utf-8') as written:
  written.write('by the script')
sys.exit(int(os.environ.get('STATUS', '0')))
"""

THING = 'engine/src/flutter/tools/thing'


def write(path, content=''):
  os.makedirs(os.path.dirname(path), exist_ok=True)
  with open(path, 'w', encoding='utf-8') as file:
    file.write(content)


def refuse(*_args, **_kwargs):
  raise OSError('a required privilege is not held by the client')


class CheckoutScriptRunTest(unittest.TestCase):

  def setUp(self):
    self.directory = os.path.realpath(tempfile.mkdtemp(prefix='checkout_script_run_test'))
    self.addCleanup(shutil.rmtree, self.directory, ignore_errors=True)
    self.root = os.path.join(self.directory, 'runfiles', '_main')
    self.temporary = os.path.join(self.directory, 'test_tmp')
    os.makedirs(self.temporary)
    self.report = os.path.join(self.directory, 'report.json')
    self.environment = dict(os.environ, TEST_TMPDIR=self.temporary, REPORT=self.report)
    # What the launcher of this test itself exported, or a caller set.
    for name in ('STATUS', 'RUNFILES_MANIFEST_FILE', 'FLUTTER_BUILD_DIRECTORY'):
      self.environment.pop(name, None)

  def in_root(self, path):
    return os.path.join(self.root, *path.split('/'))

  def in_tree(self, path):
    return os.path.join(self.temporary, 'tree', *path.split('/'))

  def lay_runfiles(self):
    write(self.in_root('top.txt'), 'top')
    write(self.in_root('engine/src/beside_flutter.txt'), 'beside')
    write(self.in_root('engine/src/flutter/tools/other/o.txt'), 'other')
    write(self.in_root(THING + '/script.py'), SCRIPT)
    write(self.in_root(THING + '/fixture.txt'), 'the fixture')
    write(self.in_root(THING + '/sub/deep.txt'), 'deep')

  def run_main(self, *words, **environment):
    status = checkout_script_run.main(['checkout_script_run.py'] + list(words),
                                      environment=dict(self.environment, **environment),
                                      root=self.root)
    if not os.path.exists(self.report):
      return status, None
    with open(self.report, encoding='utf-8') as report:
      return status, json.load(report)


class ViewTest(CheckoutScriptRunTest):

  def test_script_runs_in_a_copy_of_its_directory(self):
    self.lay_runfiles()
    status, report = self.run_main(THING + '/script.py', 'engine/src/out/host_debug_unopt')
    self.assertEqual(status, 0)
    self.assertEqual(os.path.realpath(report['cwd']), os.path.realpath(self.in_tree(THING)))
    self.assertEqual(report['fixture'], 'the fixture')
    self.assertEqual(report['argv'], [])
    # What the script wrote is in the view, not in the runfiles.
    self.assertTrue(os.path.isfile(self.in_tree(THING + '/written.txt')))
    self.assertFalse(os.path.exists(self.in_root(THING + '/written.txt')))
    self.assertFalse(os.path.islink(self.in_tree(THING)))
    self.assertFalse(os.path.islink(self.in_tree(THING + '/fixture.txt')))
    with open(self.in_tree(THING + '/sub/deep.txt'), encoding='utf-8') as deep:
      self.assertEqual(deep.read(), 'deep')

  def test_view_is_real_down_the_path_and_links_beside_it(self):
    self.lay_runfiles()
    copy = checkout_script_run.make_view(self.root, os.path.join(self.temporary, 'tree'), THING)
    self.assertEqual(copy, self.in_tree(THING))
    for real in ('engine', 'engine/src', 'engine/src/flutter', 'engine/src/flutter/tools', THING):
      self.assertTrue(os.path.isdir(self.in_tree(real)), real)
      self.assertFalse(os.path.islink(self.in_tree(real)), real)
    for beside in ('top.txt', 'engine/src/beside_flutter.txt', 'engine/src/flutter/tools/other'):
      self.assertTrue(os.path.exists(self.in_tree(beside)), beside)
      self.assertTrue(os.path.samefile(self.in_tree(beside), self.in_root(beside)), beside)
    with open(self.in_tree('engine/src/flutter/tools/other/o.txt'), encoding='utf-8') as other:
      self.assertEqual(other.read(), 'other')

  def test_script_at_the_runfiles_root_gets_a_copy_of_everything(self):
    write(self.in_root('script.py'), SCRIPT)
    write(self.in_root('fixture.txt'), 'at the root')
    status, report = self.run_main('script.py', 'out/host_debug')
    self.assertEqual(status, 0)
    self.assertEqual(report['fixture'], 'at the root')
    self.assertFalse(os.path.exists(self.in_root('written.txt')))

  def test_environment_of_the_script(self):
    self.lay_runfiles()
    status, report = self.run_main(THING + '/script.py', 'engine/src/out/host_debug_unopt')
    self.assertEqual(status, 0)
    home = os.path.join(self.temporary, 'home')
    self.assertEqual(report['home'], home)
    self.assertEqual(report['profile'], home)
    self.assertTrue(os.path.isdir(home))
    self.assertEqual(report['build_directory'], self.in_tree('engine/src/out/host_debug_unopt'))
    self.assertTrue(os.path.isdir(report['build_directory']))
    self.assertEqual(report['bytecode'], '1')

  def test_arguments_and_their_placeholders(self):
    self.lay_runfiles()
    status, report = self.run_main(
        THING + '/script.py', 'engine/src/out/host_release', '--variant', 'host_release',
        '--out={build_directory}/gen', '{engine_src}/flutter', 'a word with spaces'
    )
    self.assertEqual(status, 0)
    self.assertEqual(
        report['argv'], [
            '--variant',
            'host_release',
            '--out=' + self.in_tree('engine/src/out/host_release') + '/gen',
            self.in_tree('engine/src') + '/flutter',
            'a word with spaces',
        ]
    )

  def test_exit_code_is_the_scripts(self):
    self.lay_runfiles()
    status, _ = self.run_main(THING + '/script.py', 'engine/src/out/host_debug', STATUS='3')
    self.assertEqual(status, 3)

  def test_usage(self):
    with mock.patch('sys.stderr'):
      self.assertEqual(checkout_script_run.main(['checkout_script_run.py'], environment={}), 2)
      self.assertEqual(
          checkout_script_run.main(['checkout_script_run.py', '--in-checkout', 'a.py'],
                                   environment={}), 2
      )
      # Not under `bazel test`.
      self.assertEqual(
          checkout_script_run.main(['checkout_script_run.py', 'a.py', 'out'], environment={}), 2
      )


class LinkTest(CheckoutScriptRunTest):

  def test_symbolic_link_where_one_may_be_made(self):
    self.lay_runfiles()
    made = []

    def symlink(source, destination, target_is_directory=False):
      made.append((source, destination, target_is_directory))

    how = checkout_script_run.link(
        self.in_root('top.txt'), os.path.join(self.temporary, 'top.txt'), symlink=symlink
    )
    self.assertEqual(how, 'symlink')
    how = checkout_script_run.link(
        self.in_root('engine'), os.path.join(self.temporary, 'engine'), symlink=symlink
    )
    self.assertEqual(how, 'symlink')
    self.assertEqual(
        made, [
            (self.in_root('top.txt'), os.path.join(self.temporary, 'top.txt'), False),
            (self.in_root('engine'), os.path.join(self.temporary, 'engine'), True),
        ]
    )

  def test_file_is_a_hard_link_without_symbolic_links(self):
    self.lay_runfiles()
    destination = os.path.join(self.temporary, 'top.txt')
    how = checkout_script_run.link(self.in_root('top.txt'), destination, symlink=refuse)
    self.assertEqual(how, 'hardlink')
    self.assertFalse(os.path.islink(destination))
    self.assertTrue(os.path.samefile(destination, self.in_root('top.txt')))

  def test_file_is_a_copy_without_links_of_either_kind(self):
    self.lay_runfiles()
    destination = os.path.join(self.temporary, 'top.txt')
    with mock.patch.object(os, 'link', refuse):
      how = checkout_script_run.link(self.in_root('top.txt'), destination, symlink=refuse)
    self.assertEqual(how, 'copy')
    self.assertFalse(os.path.samefile(destination, self.in_root('top.txt')))
    with open(destination, encoding='utf-8') as top:
      self.assertEqual(top.read(), 'top')

  def test_directory_is_a_junction_or_a_copy_without_symbolic_links(self):
    self.lay_runfiles()
    destination = os.path.join(self.temporary, 'engine')
    how = checkout_script_run.link(self.in_root('engine'), destination, symlink=refuse)
    # A junction is Windows' alone.
    self.assertEqual(how, 'junction' if os.name == 'nt' else 'copy')
    self.assertFalse(os.path.islink(destination))
    with open(os.path.join(destination, 'src', 'beside_flutter.txt'), encoding='utf-8') as beside:
      self.assertEqual(beside.read(), 'beside')

  def test_directory_is_a_copy_where_a_junction_fails(self):
    self.lay_runfiles()
    destination = os.path.join(self.temporary, 'engine')
    winapi = mock.Mock()
    winapi.CreateJunction.side_effect = OSError('no junction')
    with mock.patch.object(checkout_script_run, '_winapi', winapi):
      how = checkout_script_run.link(self.in_root('engine'), destination, symlink=refuse)
    self.assertEqual(how, 'copy')
    winapi.CreateJunction.assert_called_once_with(self.in_root('engine'), destination)
    self.assertTrue(os.path.isfile(os.path.join(destination, 'src', 'beside_flutter.txt')))

  def test_directory_is_a_junction_where_one_can_be_made(self):
    self.lay_runfiles()
    destination = os.path.join(self.temporary, 'engine')
    winapi = mock.Mock()
    with mock.patch.object(checkout_script_run, '_winapi', winapi):
      how = checkout_script_run.link(self.in_root('engine'), destination, symlink=refuse)
    self.assertEqual(how, 'junction')
    winapi.CreateJunction.assert_called_once_with(self.in_root('engine'), destination)

  def test_view_without_symbolic_links(self):
    self.lay_runfiles()
    with mock.patch.object(checkout_script_run, '_winapi', None):
      checkout_script_run.make_view(
          self.root, os.path.join(self.temporary, 'tree'), THING, symlink=refuse
      )
    self.assertFalse(os.path.islink(self.in_tree('top.txt')))
    self.assertTrue(os.path.samefile(self.in_tree('top.txt'), self.in_root('top.txt')))
    self.assertFalse(os.path.islink(self.in_tree('engine/src/flutter/tools/other')))
    self.assertTrue(os.path.isfile(self.in_tree('engine/src/flutter/tools/other/o.txt')))
    self.assertTrue(os.path.isfile(self.in_tree(THING + '/fixture.txt')))


class InCheckoutTest(CheckoutScriptRunTest):

  def setUp(self):
    super().setUp()
    self.source = os.path.join(self.directory, 'checkout', 'engine', 'tools', 'thing')
    write(os.path.join(self.source, 'script.py'), SCRIPT)
    write(os.path.join(self.source, 'fixture.txt'), 'of the checkout')

  def lay_copy(self):
    write(self.in_root('engine/tools/thing/script.py'), SCRIPT)
    write(self.in_root('engine/tools/thing/fixture.txt'), 'of the runfiles')

  def manifest_line(self):
    return '_main/engine/tools/thing/script.py ' + os.path.join(self.source, 'script.py') + '\n'

  def test_through_the_runfiles_symbolic_link(self):
    os.makedirs(self.in_root('engine/tools/thing'))
    try:
      os.symlink(
          os.path.join(self.source, 'script.py'), self.in_root('engine/tools/thing/script.py')
      )
    except OSError:
      self.skipTest('this account may not make symbolic links')
    status, report = self.run_main('--in-checkout', 'engine/tools/thing/script.py', '', 'a', 'b')
    self.assertEqual(status, 0)
    self.assertEqual(os.path.realpath(report['cwd']), self.source)
    self.assertEqual(report['fixture'], 'of the checkout')
    self.assertEqual(report['argv'], ['a', 'b'])
    # It runs in the checkout itself: no view, no build directory.
    self.assertTrue(os.path.isfile(os.path.join(self.source, 'written.txt')))
    self.assertIsNone(report['build_directory'])
    self.assertFalse(os.path.exists(os.path.join(self.temporary, 'tree')))
    self.assertEqual(report['home'], os.path.join(self.temporary, 'home'))
    self.assertEqual(report['bytecode'], '1')

  def test_through_the_manifest_where_the_runfiles_are_copies(self):
    self.lay_copy()
    write(
        os.path.join(self.directory, 'runfiles', 'MANIFEST'),
        'other/file /nowhere\n' + self.manifest_line()
    )
    status, report = self.run_main('--in-checkout', 'engine/tools/thing/script.py', '')
    self.assertEqual(status, 0)
    self.assertEqual(os.path.realpath(report['cwd']), self.source)
    self.assertEqual(report['fixture'], 'of the checkout')

  def test_through_the_manifest_the_environment_names(self):
    self.lay_copy()
    manifest = os.path.join(self.directory, 'elsewhere', 'the.runfiles_manifest')
    write(manifest, self.manifest_line())
    status, report = self.run_main(
        '--in-checkout', 'engine/tools/thing/script.py', '', RUNFILES_MANIFEST_FILE=manifest
    )
    self.assertEqual(status, 0)
    self.assertEqual(os.path.realpath(report['cwd']), self.source)

  def test_in_the_runfiles_where_nothing_names_the_source(self):
    self.lay_copy()
    status, report = self.run_main('--in-checkout', 'engine/tools/thing/script.py', '')
    self.assertEqual(status, 0)
    self.assertEqual(
        os.path.realpath(report['cwd']), os.path.realpath(self.in_root('engine/tools/thing'))
    )
    self.assertEqual(report['fixture'], 'of the runfiles')

  def test_placeholder_of_the_view_is_refused(self):
    self.lay_copy()
    with mock.patch('sys.stderr'):
      status, report = self.run_main(
          '--in-checkout', 'engine/tools/thing/script.py', '', '--out={build_directory}'
      )
    self.assertEqual(status, 2)
    self.assertIsNone(report)


class ManifestTest(CheckoutScriptRunTest):

  def test_entry(self):
    manifest = os.path.join(self.directory, 'MANIFEST')
    write(
        manifest, '_main/a.py /src/a.py\n'
        '_main/empty \n'
        ' _main/with\\sspace.py /src/with\\sspace\\band\\bbackslash.py\n'
        '_main/b.py C:/src/b.py\r\n'
    )
    self.assertEqual(checkout_script_run.manifest_entry(manifest, '_main/a.py'), '/src/a.py')
    self.assertEqual(checkout_script_run.manifest_entry(manifest, '_main/b.py'), 'C:/src/b.py')
    self.assertIsNone(checkout_script_run.manifest_entry(manifest, '_main/empty'))
    self.assertIsNone(checkout_script_run.manifest_entry(manifest, '_main/absent.py'))
    self.assertEqual(
        checkout_script_run.manifest_entry(manifest, '_main/with space.py'),
        '/src/with space\\and\\backslash.py'
    )

  def test_inside(self):
    here = os.path.join(self.directory, 'a')
    self.assertTrue(checkout_script_run.inside(here, os.path.join(here, 'b', 'c')))
    self.assertTrue(checkout_script_run.inside(here, here))
    self.assertFalse(checkout_script_run.inside(here, os.path.join(self.directory, 'ab', 'c')))
    self.assertFalse(checkout_script_run.inside(here, self.directory))


if __name__ == '__main__':
  unittest.main()
