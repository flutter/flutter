#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A trial of a Windows builder's build under Bazel, beside the archives GN's builder uploaded.

    windows_trial.py --build "ci\\host_debug"

The Windows builds that ship an engine are GN's (ci/builders/windows_*.json).
Before one of them is given to Bazel, this script does on a Windows CI
machine what that builder would then do, and holds the result against what
GN's builder really uploaded for the same commit:

  * It reads the build from its builder file, by name, and gives its flags
    the form a Bazel build's have there: `--rbe` becomes `--no-rbe --bazel
    --bazel-rbe`.
  * `tools/gn <flags>` writes the build directory -- the build's own, which
    a machine that does not run that build has not got -- and `ninja -C
    <directory> <the build's targets>` runs the build and lays its files
    there (flutter/build/bazel/ci.md). The trial gives the build one word
    of its own, `--keep_going`: a build that fails goes on with whatever
    does not need what failed, and one run names every failure, where a
    builder's own stops at the first. The build has a time limit; one that
    is cut off leaves the compiles the workers finished in their cache, and
    the next run starts with those.
  * Each archive the builder uploads is then held against GN's: in a
    presubmit the engine's builders have uploaded theirs by the time the
    test builders start, to a bucket anyone can read. The report says, for
    each archive, whether the entries are GN's and in GN's order, which
    have other sizes, modes or bytes, and for each DLL and program in an
    archive what it exports, which DLLs it imports and how its bytes are
    spread over its sections on either side. The whole lists are kept as
    files.
  * The build directory is removed again.

Nothing here decides anything: the script is a test step that reports, and
its exit status is 0 whatever it found, as windows_probe.py's is.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import zipfile

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)
import bazel_ci  # pylint: disable=wrong-import-position
import windows_probe  # pylint: disable=wrong-import-position

# What the files this script keeps in the logs directory are named with.
PREFIX = 'windows_trial_'

# The builder file of the Windows builds that upload an x64 engine.
BUILDER_FILE = 'flutter/ci/builders/windows_host_engine.json'

# The seconds the script has in all, and how many of them are kept back
# from the build for what follows it: the comparison and the removal of the
# directory. The builder's step has a longer limit than the first
# (ci/builders/standalone/windows_unopt.json).
BUDGET_SECS = 40 * 60
RESERVE_SECS = 5 * 60
WATCHDOG_GRACE_SECS = 3 * 60

# The seconds tools/gn gets (it writes two files), one download of an
# archive, and one run of llvm-readobj.
GN_LIMIT_SECS = 180
DOWNLOAD_LIMIT_SECS = 240
READOBJ_LIMIT_SECS = 120

# Where a presubmit's engine builders upload their archives
# (bazel_ci.TRY_ENGINE_REALM names the bucket): under the commit's revision,
# at the archive's path below the build directory's zip_archives/.
STORAGE = 'https://storage.googleapis.com/%s/flutter_infra_release/flutter/%s/%s'

# A build directory's name under out/, as a builder file's --target-dir has
# it: a plain relative path.
TARGET_DIRECTORY = re.compile(r'^[A-Za-z0-9_]+(/[A-Za-z0-9_]+)*$')

# How many names a line of the report lists before it says how many more
# there are; the files have them all.
NAMES_SHOWN = 8

# The word the trial adds to the build's options (the docstring says why).
KEEP_GOING = '--keep_going'

# A line of a build's output that names a failure -- Bazel's, ninja's, a
# compiler's or a linker's -- and how many of them the report quotes; the
# build's output is a file of the logs directory, whole.
FAILURE_LINE = re.compile(r'\bERROR: |\bFAILED: |\berror[ :]')
FAILURES_SHOWN = 40

# What is a DLL or a program among an archive's entries.
BINARY = re.compile(r'\.(dll|exe)$', re.IGNORECASE)

# llvm-readobj's two listings of a binary: its ties to others, and its
# sections (windows_probe.link_facts and section_sizes read them).
LISTINGS = (
    ('links', ['--coff-exports', '--coff-imports', '--coff-debug-directory']),
    ('sections', ['--sections']),
)


class TrialError(Exception):
  """A reason the trial cannot go on, for the report."""


def builder_build(engine_src, builder_file, name):
  """The build `name` of a builder file: its flags, directory, targets and uploads.

  The directory is the one the flags name (`--target-dir`), under out/. The
  uploads are (file under engine/src, path in the bucket) pairs: each of
  the build's `include_paths`, and what is left of it after the archive's
  `base_path`.
  """
  path = os.path.join(engine_src, *builder_file.split('/'))
  try:
    with open(path, encoding='utf-8') as stream:
      builds = json.load(stream)['builds']
  except (OSError, ValueError, KeyError, TypeError) as error:
    raise TrialError('%s is not read: %s' % (builder_file, error)) from error
  found = [build for build in builds if isinstance(build, dict) and build.get('name') == name]
  if len(found) != 1:
    raise TrialError('%s has %d builds named %s' % (builder_file, len(found), name))
  build = found[0]
  flags = [str(flag) for flag in build.get('gn') or []]
  where = flags.index('--target-dir') + 1 if '--target-dir' in flags else len(flags)
  if where >= len(flags) or not TARGET_DIRECTORY.match(flags[where]):
    raise TrialError("%s's flags name no build directory (--target-dir)" % name)
  if '--bazel' in flags:
    raise TrialError('%s is a Bazel build already: nothing to try' % name)
  return {
      'name': name,
      'flags': flags,
      'directory': flags[where],
      'targets': [str(target) for target in (build.get('ninja') or {}).get('targets') or []],
      'uploads': uploads(build),
  }


def uploads(build):
  """What a build uploads: (file under engine/src, path in the bucket) pairs, in their order."""
  found = []
  for archive in build.get('archives') or []:
    base = archive.get('base_path') or ''
    for include in archive.get('include_paths') or []:
      if base and include.startswith(base) and include.endswith('.zip'):
        found.append((include, include[len(base):]))
  return found


def bazel_flags(flags):
  """A build's flags as its builder file writes them for a Bazel build.

  `--rbe` starts the recipe's own proxy around ninja, which a Bazel build
  has no use for: the file says `--no-rbe` to the recipe and, after
  `--bazel`, `--bazel-rbe` for the build's actions (bazel_ci.py). A build
  without `--rbe` runs on the machine under either.
  """
  remote = '--rbe' in flags
  written = ['--no-rbe' if flag == '--rbe' else flag for flag in flags]
  return written + ['--bazel'] + (['--bazel-rbe'] if remote else [])


def failure_lines(path):
  """The lines of the build's output at `path` that name a failure, in their order."""
  try:
    with open(path, encoding='utf-8', errors='replace') as stream:
      return [line.strip() for line in stream if FAILURE_LINE.search(line)]
  except OSError:
    return []


def archive_listing(path):
  """An archive's entries in its order, (name, size, CRC, mode) each; None without an archive."""
  try:
    with zipfile.ZipFile(path) as archive:
      return [(entry.filename, entry.file_size, entry.CRC, (entry.external_attr >> 16) & 0o7777)
              for entry in archive.infolist()]
  except (OSError, zipfile.BadZipFile):
    return None


def listing_text(listing):
  """A listing as a file keeps it: a line an entry, in the archive's order."""
  return ''.join(
      '%12d %08x %04o %s\n' % (size, crc, mode, name) for name, size, crc, mode in listing
  )


def shown(names):
  """The first NAMES_SHOWN of `names`, and how many more there are."""
  more = len(names) - NAMES_SHOWN
  return ', '.join(names[:NAMES_SHOWN]) + (', and %d more' % more if more > 0 else '')


def order_line(of_gn, of_bazel):
  """Whether the names both archives have come in the same order; the line that says so."""
  both = len(set(of_gn) & set(of_bazel))
  return 'the %d names both have are %s' % (both, windows_probe.order_words(of_gn, of_bazel))


def listing_differences(of_gn, of_bazel):
  """How Bazel's archive differs from GN's, entry by entry: the lines of the report.

  The names only one of them has; whether the names both have come in the
  same order; and of those names, how many entries have the same bytes
  (the same size and CRC), which have another size, which the same size
  and other bytes, and which another mode.
  """
  theirs = {entry[0]: entry for entry in of_gn}
  ours = {entry[0]: entry for entry in of_bazel}
  lines = windows_probe.name_differences('entries', list(theirs), list(ours))
  lines.append(order_line([entry[0] for entry in of_gn], [entry[0] for entry in of_bazel]))
  common = [name for name in theirs if name in ours]
  sizes = [name for name in common if theirs[name][1] != ours[name][1]]
  contents = [name for name in common if theirs[name][1:3] != ours[name][1:3] and name not in sizes]
  modes = [name for name in common if theirs[name][3] != ours[name][3]]
  lines.append(
      '%d of them have the same bytes; %d another size; %d the same size and other bytes' %
      (len(common) - len(sizes) - len(contents), len(sizes), len(contents))
  )
  if sizes:
    pairs = ['%s (%d, %d)' % (name, theirs[name][1], ours[name][1]) for name in sizes]
    lines.append('another size (GN, Bazel): ' + shown(pairs))
  if contents:
    lines.append('the same size and other bytes: ' + shown(contents))
  if modes:
    pairs = ['%s (%o, %o)' % (name, theirs[name][3], ours[name][3]) for name in modes]
    lines.append('%d have another mode (GN, Bazel): %s' % (len(modes), shown(pairs)))
  else:
    lines.append("the modes are GN's")
  return lines


def download(url, target, limit, opener=urllib.request.urlopen):
  """Fetches `url` into the file `target` within `limit` seconds; None, or why it is not there."""
  deadline = time.time() + limit
  try:
    with opener(url, timeout=limit) as response, open(target, 'wb') as out:
      while True:
        block = response.read(1 << 20)
        if not block:
          return None
        out.write(block)
        if time.time() > deadline:
          return 'not fetched within %d s' % limit
  except (OSError, urllib.error.URLError, ValueError) as error:
    return windows_probe.bounded(str(error))


def revision(repo_root):
  """The checkout's revision, which a presubmit's archives are uploaded under, or None."""
  try:
    result = subprocess.run(['git', '-C', repo_root, 'rev-parse', 'HEAD'],
                            check=False,
                            capture_output=True,
                            text=True)
  except OSError:
    return None
  text = result.stdout.strip()
  return text if result.returncode == 0 and re.fullmatch(r'[0-9a-f]{40}', text) else None


def binary_lines(label, of_gn, of_bazel):
  """What the report says of a binary both archives have, from each side's facts.

  The facts are (exports, imported DLLs, the PDB's path, sections, size):
  first how Bazel's names differ from GN's, or that they do not; then each
  side's size, sections and PDB.
  """
  differences = []
  for kind, index in (('export(s)', 0), ('imported DLL(s)', 1)):
    differences += windows_probe.name_differences(kind, of_gn[index], of_bazel[index])
  lines = ["binary: %s against GN's: %s" % (label, line) for line in differences]
  if not differences:
    lines.append(
        "binary: %s: GN's %d export(s) and %d imported DLL(s), name for name" %
        (label, len(of_gn[0]), len(of_gn[1]))
    )
  for whose, facts in (('GN', of_gn), ('Bazel', of_bazel)):
    sections = ', '.join('%s %d' % pair for pair in facts[3]) or 'none read'
    lines.append(
        'binary: %s (%s): %d bytes; sections: %s; its PDB: %s' %
        (label, whose, facts[4], sections, windows_probe.pdb_words(facts[2]))
    )
  return lines


class Trial:
  """One build's trial: the probe's report and clock, and the build."""

  def __init__(self, probe, build):
    self.probe = probe
    self.build = build
    self.out = os.path.join(probe.engine_src, 'out', *build['directory'].split('/'))
    self.kept = os.path.join(probe.scratch, 'kept')
    os.makedirs(self.kept)
    self.readobj = os.path.join(
        probe.engine_src, 'flutter', 'buildtools', windows_probe.PREBUILT_HOST, 'clang', 'bin',
        'llvm-readobj' + windows_probe.EXE
    )

  def say(self, text):
    self.probe.say(text)

  def write_directory(self):
    """tools/gn with the build's flags as a Bazel build's; whether it wrote the two files."""
    flags = bazel_flags(self.build['flags'])
    self.say('the flags: ' + ' '.join(flags))
    script = os.path.join(self.probe.engine_src, 'flutter', 'tools', 'gn')
    verdict, _ = self.probe.run(
        'gn', [sys.executable, script] + flags, GN_LIMIT_SECS, cwd=self.probe.engine_src, show=8
    )
    written = [
        name for name in (bazel_ci.NINJA_FILE, bazel_ci.BAZEL_JSON)
        if os.path.isfile(os.path.join(self.out, name))
    ]
    self.say('written into out/%s: %s' % (self.build['directory'], ', '.join(written) or 'nothing'))
    if verdict != 'exit 0' or len(written) != 2:
      return False
    self.keep_going()
    return True

  def keep_going(self):
    """Adds KEEP_GOING to the options of the directory's description, which the build reads."""
    path = os.path.join(self.out, bazel_ci.BAZEL_JSON)
    with open(path, encoding='utf-8') as stream:
      description = json.load(stream)
    description['options'] = list(description.get('options') or []) + [KEEP_GOING]
    with open(path, 'w', encoding='utf-8') as stream:
      json.dump(description, stream, indent=2)
      stream.write('\n')
    self.say("the build's options, the trial's own last: " + ' '.join(description['options']))

  def run_build(self):
    """ninja over the directory, for the build's targets, in the time that is left; its verdict."""
    ninja = windows_probe.find_ninja(self.probe.engine_src) or 'ninja'
    limit = self.probe.remaining() - RESERVE_SECS
    if limit <= 60:
      self.say('the build is not started: %d s are left for it' % max(0, limit))
      return 'not run'
    command = [ninja, '-C', 'out/' + self.build['directory']] + self.build['targets']
    # The build names the workers' platform to Bazel; what a message may
    # quote of it is taken out of the output, as the probe takes it out.
    hide = windows_probe.hidden(windows_probe.workers_platform(self.probe.engine_src))
    try:
      verdict, output = self.probe.run(
          'build', command, limit, cwd=self.probe.engine_src, show=40, hide=hide
      )
      if verdict != 'exit 0':
        self.say_failures(output)
    finally:
      # A build that was cut off has left its server; one that ended has
      # shut its own down (bazel_ci.run_install on a Windows bot).
      description = bazel_ci.read_build_directory(self.out)
      if description is not None:
        bazel_ci.end_server(description)
    return verdict

  def say_failures(self, output):
    """The lines of a build's output that name a failure: how many, and the first of them."""
    lines = failure_lines(output)
    more = len(lines) - FAILURES_SHOWN
    self.say(
        "the build's output has %d line(s) that name a failure%s" %
        (len(lines), ' (the first %d follow)' % FAILURES_SHOWN if more > 0 else '')
    )
    for line in lines[:FAILURES_SHOWN]:
      self.say('   ! ' + windows_probe.bounded(line))

  def compare(self):
    """Each archive the builder uploads, as the build laid it, beside GN's of the same commit."""
    commit = revision(self.probe.repo_root)
    presubmit = bazel_ci.luci_realm() == bazel_ci.TRY_REALM and commit is not None
    if not presubmit:
      self.say("GN's archives are not fetched: this is no presubmit of a commit")
    for local, remote in self.build['uploads']:
      name = remote.split('/')[-1]
      ours = os.path.join(self.probe.engine_src, *local.split('/'))
      listing = archive_listing(ours)
      if listing is None:
        self.say('archive: %s: not there (%s)' % (name, local))
        continue
      self.say('archive: %s: %d bytes, %d entries' % (name, os.path.getsize(ours), len(listing)))
      self.probe.keep('entries_bazel_' + name + '.txt', listing_text(listing))
      if presubmit:
        self.against_gn(name, STORAGE % (bazel_ci.TRY_ENGINE_REALM, commit, remote), ours, listing)

  def against_gn(self, name, url, ours, listing):
    """Fetches GN's archive from `url` and says how Bazel's, at `ours`, differs from it."""
    theirs = os.path.join(self.kept, 'gn_' + name)
    why = download(url, theirs, DOWNLOAD_LIMIT_SECS)
    of_gn = None if why else archive_listing(theirs)
    if of_gn is None:
      self.say("archive: %s: GN's is not fetched: %s" % (name, why or 'it is no archive'))
      return
    self.say(
        "archive: %s: GN's has %d bytes, %d entries" % (name, os.path.getsize(theirs), len(of_gn))
    )
    self.probe.keep('entries_gn_' + name + '.txt', listing_text(of_gn))
    for line in listing_differences(of_gn, listing):
      self.say('archive: %s: %s' % (name, line))
    names_of_gn = {entry[0] for entry in of_gn}
    for entry in listing:
      if entry[0] in names_of_gn and BINARY.search(entry[0]):
        facts = [
            self.binary_facts(name, path, entry[0], whose)
            for whose, path in (('gn', theirs), ('bazel', ours))
        ]
        if None not in facts:
          for line in binary_lines('%s in %s' % (entry[0], name), facts[0], facts[1]):
            self.say(line)

  def binary_facts(self, archive, path, name, whose):
    """What llvm-readobj says of the entry `name` of the archive at `path`.

    (exports, imported DLLs, the PDB's path, sections, size); None when the
    entry is not unpacked or the tool does not read it, which is said.
    """
    directory = tempfile.mkdtemp(prefix=whose, dir=self.kept)
    label = '%s in %s (%s)' % (name, archive, whose)
    try:
      with zipfile.ZipFile(path) as stream:
        extracted = stream.extract(name, directory)
      size = os.path.getsize(extracted)
      texts = []
      tag = re.sub('[^A-Za-z0-9_.-]', '_', '%s_%s_%s' % (archive, name, whose))
      for kind, options in LISTINGS:
        verdict, output = self.probe.run(
            '%s_%s' % (kind, tag), [self.readobj] + options + [extracted],
            READOBJ_LIMIT_SECS,
            show=0
        )
        if verdict != 'exit 0':
          self.say('binary: %s: not read' % label)
          return None
        with open(output, encoding='utf-8', errors='replace') as stream:
          texts.append(stream.read())
    except (OSError, zipfile.BadZipFile, KeyError) as error:
      self.say('binary: %s: not unpacked: %s' % (label, windows_probe.bounded(str(error))))
      return None
    finally:
      windows_probe.remove_tree(directory)
    return windows_probe.link_facts(texts[0]) + (windows_probe.section_sizes(texts[1]), size)

  def remove_directory(self):
    """Removes the build directory, and says whether it is gone."""
    windows_probe.remove_tree(self.out)
    state = 'is still there' if os.path.lexists(self.out) else 'is removed again'
    self.say('out/%s %s' % (self.build['directory'], state))


def trial(probe, builder_file, name):
  """The trial of one build, start to end."""
  build = builder_build(probe.engine_src, builder_file, name)
  probe.say(
      '%s of %s: out/%s; %d target(s); %d archive(s) to upload' %
      (name, builder_file, build['directory'], len(build['targets']), len(build['uploads']))
  )
  run = Trial(probe, build)
  if os.path.lexists(run.out):
    probe.say("out/%s is there already: somebody's build, left alone" % build['directory'])
    return
  try:
    if not run.write_directory():
      probe.say('no build: tools/gn did not write the directory')
      return
    verdict = run.run_build()
    probe.say('the build: %s%s' % (verdict, windows_probe.status_note(verdict)))
    probe.stage('archives', run.compare)
  finally:
    run.remove_directory()


def main(argv):
  """Runs the trial; the exit status is 0 whatever it found."""
  parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
  parser.add_argument('--build', required=True, help="The build's name in its builder file.")
  parser.add_argument(
      '--builder-file', default=BUILDER_FILE, help='The builder file, under engine/src.'
  )
  parser.add_argument('--budget', type=int, default=BUDGET_SECS, help='Seconds for all of it.')
  parser.add_argument(
      '--engine-src',
      default=os.path.normpath(os.path.join(SCRIPT_DIR, '..', '..', '..')),
      help="The checkout's engine/src; this script's own by default."
  )
  arguments = parser.parse_args(argv[1:])
  logs_dir = os.environ.get('FLUTTER_LOGS_DIR') or tempfile.mkdtemp(prefix='windows_trial_logs')
  os.makedirs(logs_dir, exist_ok=True)
  probe = windows_probe.Probe(
      os.path.abspath(arguments.engine_src), logs_dir, arguments.budget, prefix=PREFIX
  )
  probe.watchdog(arguments.budget + WATCHDOG_GRACE_SECS)
  probe.say('windows_trial.py at %s' % time.strftime('%Y-%m-%d %H:%M:%S %z'))
  probe.stage('trial', trial, probe, arguments.builder_file, arguments.build)
  probe.finish()
  probe.report.close()
  windows_probe.remove_tree(probe.scratch)
  return 0


if __name__ == '__main__':
  try:
    main(sys.argv)
  except BaseException as failure:  # pylint: disable=broad-except
    print('windows_trial.py: %s: %s' % (type(failure).__name__, failure), flush=True)
  sys.exit(0)
