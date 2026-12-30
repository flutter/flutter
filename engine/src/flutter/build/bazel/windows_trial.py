#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A trial of a Windows builder's build under Bazel: its archives beside GN's, and its tests.

    windows_trial.py --builder-file flutter/ci/builders/<file>.json --build "<name>"

A Windows builder's build is GN's until it has been tried here
(ci/builders/windows_*.json: the builds that ship an engine have been, the
host builds and the Android builds' gen_snapshot, and so has the test
builder's build of the host's unit tests; no build is on trial now).
Before one of them is given to Bazel, this script does on a Windows CI
machine what that builder would then do. A build that ships is held against what GN's builder really
uploaded for the same commit; a build whose builder runs tests has them
run:

  * It reads the build from its builder file, by name, and gives its flags
    the form a Bazel build's have there: `--rbe` becomes `--no-rbe --bazel
    --bazel-rbe`. In a presubmit it puts `--no-lto` after flags that lack
    it, as the recipe does for every engine build of a presubmit: GN's
    archives of a presubmit are built so, whatever the build's own flags
    say of link-time optimization. With `--own-flags` it does not: the
    build is then the one a postsubmit makes, with its link-time
    optimization, which no presubmit builds. GN's archive beside it is
    still the presubmit's, so the entries, their modes and what a binary
    exports and imports compare, and the sizes do not.
  * `tools/gn <flags>` writes the build directory -- the build's own, which
    a machine that does not run that build has not got -- and `ninja -C
    <directory> <the build's targets>` runs the build and lays its files
    there (flutter/build/bazel/ci.md). The trial gives the build one word
    of its own, `--keep_going`: a build that fails goes on with whatever
    does not need what failed, and one run names every failure, where a
    builder's own stops at the first. The build has a time limit; one that
    is cut off leaves the compiles the workers finished in their cache, and
    the next run starts with those.
  * A build whose builder runs tests with run_tests.py has those steps run
    here after a build that ended, each as the recipe runs it: `python3
    flutter/testing/run_tests.py <the step's parameters>` from engine/src.
    run_tests.py finds a Bazel build directory there and runs the suites
    of the step's types under Bazel (bazel_ci.run_tests), with the trial's
    `--keep_going` among the directory's options. The report has each
    step's verdict and what Bazel says of each suite. A build that failed
    is followed by its steps all the same, where a builder's own would
    stop: with `--keep_going` it has built what does not need what failed,
    and the suites of that much say more than the failure alone. A build
    that was cut off or not started is followed by none. A test builder's
    build uploads nothing: its tests are what its trial is for.
  * Each archive the builder uploads is then held against GN's: in a
    presubmit the engine's builders have uploaded theirs by the time the
    test builders start, to a bucket anyone can read. The report says, for
    each archive, whether the entries are GN's and in GN's order, which
    have other sizes, modes or bytes, and for each DLL and program in an
    archive which machine it is for, what it exports, which DLLs it
    imports and how its bytes are spread over its sections on either
    side. The whole lists are kept as files.
  * Where both archives hold a binary's PDB, the two links are then held
    against each other piece by piece. A PDB says what its link was made
    of, and llvm-pdbutil lists it: the object files, the pieces of them the
    image is laid out of -- each with a checksum of its bytes -- and the
    names of addresses. The report says how much of each section is the
    same pieces on both sides, and of the code that is not, which object
    files and which names it belongs to. The list in full is kept, zipped.
  * The build directory is removed again.

Nothing here decides anything: the script is a test step that reports, and
its exit status is 0 whatever it found, as windows_probe.py's is.
"""

import argparse
import collections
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

# The seconds the script has in all, and how many of them are kept back
# from the build for what follows it: the comparison and the removal of the
# directory. The builder's step has a longer limit than the first
# (ci/builders/standalone/windows_unopt.json).
BUDGET_SECS = 40 * 60
RESERVE_SECS = 5 * 60
WATCHDOG_GRACE_SECS = 3 * 60

# The script of a builder file's test step that the trial runs after the
# build, as the recipe runs it -- `python3 <script> <the step's parameters>`
# from engine/src -- and the seconds kept back from such a step for the
# removal of the directory. A step of another script is the builder's own
# business: none of them reads the build directory.
RUN_TESTS = 'flutter/testing/run_tests.py'
TESTS_RESERVE_SECS = 60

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

# The line of a listing that says what the tool took the file for, the
# machine in its name: `Format: COFF-ARM64`, `Format: COFF-x86-64`. Every
# listing begins with the file's name and this line. A build for arm64
# ships programs for both machines: the ones that run on the target, and
# the gen_snapshot beside the engine's DLL, which runs on the machine that
# builds an application.
FORMAT_LINE = re.compile(r'^Format: (\S+)$')
NO_FORMAT = 'of a format the listing does not name'

# What a binary's PDB is called in an archive, after the binary's own name.
PDB = '.pdb'

# llvm-pdbutil's listing of a PDB, which says what a link was made of: the
# object files it took (modules), the pieces of them the image is laid out
# of -- each with its section, its size and a checksum of its bytes as the
# object file has them (section contributions) -- and the names the linker
# has for addresses (public symbols). The seconds one listing gets; and the
# lines of one: a part begins with its title over a rule.
PDB_OPTIONS = ['dump', '--modules', '--section-contribs', '--publics']
PDB_LIMIT_SECS = 300
PDB_RULE = re.compile(r'^=+$')
PDB_MODULE = re.compile(r'^Mod (\d+) \| `(.*)`:$')
PDB_OBJECT = re.compile(r'^Obj: `(.*)`:$')
PDB_PIECE = re.compile(
    r'^SC\[(.*)\]\s*\| mod = (\d+), (\d+):(\d+), size = (\d+), data crc = (\d+),'
)
PDB_NAME = re.compile(r'^\d+ \| S_PUB32 \[size = \d+\] `(.*)`$')
PDB_ADDRESS = re.compile(r'^flags = .*, addr = (\d+):(\d+)$')

# A section's name has eight characters at most. After a name of eight the
# listing prints on into what follows it in the section's header -- its
# size, as characters -- so no more than eight are read.
SECTION_NAME = 8

# The section of an image's code, whose pieces the report goes into; how
# many object files or names a line about them lists, how much of a path
# and of a name it shows; and how many lines the list in full has at most.
CODE = '.text'
PIECES_SHOWN = 5
OBJECT_PARTS = 4
NAME_LENGTH = 100
PIECES_KEPT = 200000


class TrialError(Exception):
  """A reason the trial cannot go on, for the report."""


def builder_build(engine_src, builder_file, name):
  """The build `name` of a builder file: its flags, directory, targets, uploads and tests.

  The directory is the one the flags name (`--target-dir`), under out/. The
  uploads are (file under engine/src, path in the bucket) pairs: each of
  the build's `include_paths`, and what is left of it after the archive's
  `base_path`. The tests are the steps that run_tests.py runs (test_steps).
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
      'tests': test_steps(build),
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


def test_steps(build):
  """A build's test steps that run_tests.py runs: (name, parameters) pairs, in their order."""
  found = []
  for test in build.get('tests') or []:
    if isinstance(test, dict) and test.get('script') == RUN_TESTS:
      parameters = [str(word) for word in test.get('parameters') or []]
      found.append((str(test.get('name') or RUN_TESTS), parameters))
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


def presubmit_flags(flags):
  """A build's flags as the recipe hands them to tools/gn in a presubmit.

  Every engine build of a presubmit has the recipe's `no_lto` property, and
  the recipe then puts `--no-lto` after flags that lack it. The archives
  GN's builders upload in a presubmit are built so, and a Bazel build of
  the builder would be: tools/gn finds the build by its own flags and turns
  its link-time optimization off (bazel_ci.match_build).
  """
  flags = list(flags)
  return flags if bazel_ci.NO_LTO_FLAG in flags else flags + [bazel_ci.NO_LTO_FLAG]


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


def shown(names, limit=NAMES_SHOWN):
  """The first `limit` of `names`, and how many more there are."""
  more = len(names) - limit
  return ', '.join(names[:limit]) + (', and %d more' % more if more > 0 else '')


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


def deadline_seconds(environ=None, now=None):
  """How far off the task's deadline is, in seconds, or None where there is none to read.

  LUCI_CONTEXT names a file whose `deadline.soft_deadline` is the time, in
  seconds since the epoch, by which the task's process is to have ended its
  work. The recipe gives a test step a time limit of its own, and the
  deadline a step reads is that step's: on a CI machine a step limited to
  1800 s read 1799, and one limited to 2700 s read 2699, with more than an
  hour of the builder's own time left.
  """
  environ = os.environ if environ is None else environ
  path = environ.get('LUCI_CONTEXT')
  if not path:
    return None
  try:
    with open(path, encoding='utf-8') as context:
      soft = float(json.load(context)['deadline']['soft_deadline'])
  except (OSError, ValueError, AttributeError, KeyError, TypeError):
    return None
  if soft <= 0:
    return None
  return soft - (time.time() if now is None else now)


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


def binary_format(text):
  """The format a listing of llvm-readobj names for its file, None where it names none."""
  for line in text.splitlines():
    found = FORMAT_LINE.match(line.strip())
    if found:
      return found.group(1)
  return None


def binary_lines(label, of_gn, of_bazel):
  """What the report says of a binary both archives have, from each side's facts.

  The facts are (exports, imported DLLs, the PDB's path, sections, size,
  format): first that Bazel's is for another machine than GN's, when it
  is; then how its names differ from GN's, or that they do not; then each
  side's format, size, sections and PDB.
  """
  lines = []
  if of_gn[5] != of_bazel[5]:
    lines.append(
        "binary: %s against GN's: %s where GN's is %s" %
        (label, of_bazel[5] or NO_FORMAT, of_gn[5] or NO_FORMAT)
    )
  differences = []
  for kind, index in (('export(s)', 0), ('imported DLL(s)', 1)):
    differences += windows_probe.name_differences(kind, of_gn[index], of_bazel[index])
  lines += ["binary: %s against GN's: %s" % (label, line) for line in differences]
  if not differences:
    lines.append(
        "binary: %s: GN's %d export(s) and %d imported DLL(s), name for name" %
        (label, len(of_gn[0]), len(of_gn[1]))
    )
  for whose, facts in (('GN', of_gn), ('Bazel', of_bazel)):
    sections = ', '.join('%s %d' % pair for pair in facts[3]) or 'none read'
    machine = facts[5] or NO_FORMAT
    pdb = windows_probe.pdb_words(facts[2])
    lines.append(
        'binary: %s (%s): %s, %d bytes; sections: %s; its PDB: %s' %
        (label, whose, machine, facts[4], sections, pdb)
    )
  return lines


def pdb_listing(lines):
  """What llvm-pdbutil's listing of a PDB says the link was made of.

  (modules, pieces, names). The modules are the object files by their
  numbers: a file's own path, or a library's member as `member of library`.
  The pieces are what the image is laid out of, in the listing's order:
  (section, size, checksum, module's number, address) each. The names are
  the linker's for an address; of several for one, the first in the
  alphabet. An address is a section's number and an offset into it.
  """
  modules, pieces, names = {}, [], {}
  title = previous = module = name = None
  for line in lines:
    line = line.strip()
    if PDB_RULE.match(line):
      title = previous
    elif title == 'Modules':
      found = PDB_MODULE.match(line)
      if found:
        module = int(found.group(1))
        modules[module] = found.group(2)
      elif module is not None:
        found = PDB_OBJECT.match(line)
        if found and found.group(1) not in ('', modules[module]):
          modules[module] += ' of ' + found.group(1)
    elif title == 'Section Contributions':
      found = PDB_PIECE.match(line)
      if found:
        section, number, where, offset, size, checksum = found.groups()
        pieces.append((
            section[:SECTION_NAME], int(size), int(checksum), int(number),
            (int(where), int(offset))
        ))
    elif title == 'Public Symbols':
      found = PDB_NAME.match(line)
      address = PDB_ADDRESS.match(line) if name is not None else None
      if address:
        where = (int(address.group(1)), int(address.group(2)))
        names[where] = min(name, names.get(where, name))
      name = found.group(1) if found else None
    previous = line
  return modules, pieces, names


def object_words(name):
  """An object file's name for a line of the report: the end of its path, and of its library's."""
  return ' of '.join(
      '/'.join(part.replace('\\', '/').split('/')[-OBJECT_PARTS:]) for part in name.split(' of ')
  )


def largest(sizes):
  """The keys of `sizes` from the largest to the smallest; equal ones in their own order."""
  return sorted(sizes, key=lambda key: (-sizes[key], key))


def section_totals(pieces):
  """Each section's [pieces, bytes] by its name, in the order `pieces` first name them."""
  totals = {}
  for piece in pieces:
    total = totals.setdefault(piece[0], [0, 0])
    total[0] += 1
    total[1] += piece[1]
  return totals


def pieces_left(pieces, common):
  """Those of `pieces` the other side has not: what is beyond `common`'s count of a kind."""
  matched = collections.Counter(common)
  left = []
  for piece in pieces:
    if matched[piece[:3]] > 0:
      matched[piece[:3]] -= 1
    else:
      left.append(piece)
  return left


def by_name(pieces, names):
  """The bytes of `pieces` by the name of each one's address; and [pieces, bytes] without one."""
  sizes, nameless = {}, [0, 0]
  for piece in pieces:
    name = names.get(piece[4])
    if name is None:
      nameless[0] += 1
      nameless[1] += piece[1]
    else:
      sizes[name] = sizes.get(name, 0) + piece[1]
  return sizes, nameless


def object_line(whose, pieces, modules):
  """The line about the code only one side has: how much, and in which object files most."""
  sizes = {}
  for piece in pieces:
    sizes[piece[3]] = sizes.get(piece[3], 0) + piece[1]
  most = [
      '%s (%d)' % (object_words(modules.get(number, 'object file %d' % number)), sizes[number])
      for number in largest(sizes)
  ]
  return 'code only %s has: %d piece(s), %d bytes, of %d object file(s)%s' % (
      whose, len(pieces), sum(sizes.values()
                             ), len(sizes), ': ' + shown(most, PIECES_SHOWN) if most else ''
  )


def code_lines(of_gn, of_bazel, left):
  """What the report says of the code that is not the same pieces on both sides.

  Each side's own pieces: how many, and of which object files; then by
  name: the names whose code is another on the two sides, with the bytes
  of each, the names only one side has code for, and the code without one.
  """
  code = [[piece for piece in pieces if piece[0] == CODE] for pieces in left]
  if not code[0] and not code[1]:
    return ["the code is GN's, piece for piece"]
  lines = [
      object_line("GN's", code[0], of_gn[0]),
      object_line("Bazel's", code[1], of_bazel[0]),
  ]
  (theirs,
   their_nameless), (ours,
                     our_nameless) = (by_name(code[0], of_gn[2]), by_name(code[1], of_bazel[2]))
  changes = {name: abs(ours[name] - theirs[name]) for name in theirs if name in ours}
  if changes:
    pairs = [
        '%s (%d, %d)' % (windows_probe.bounded(name, NAME_LENGTH), theirs[name], ours[name])
        for name in largest(changes)
    ]
    lines.append(
        "%d name(s) have other code on the two sides, %+d bytes in Bazel's (GN, Bazel): %s" % (
            len(changes), sum(ours[name] - theirs[name] for name in changes
                             ), shown(pairs, PIECES_SHOWN)
        )
    )
  for whose, sizes, others in (("GN's", theirs, ours), ("Bazel's", ours, theirs)):
    only = {name: size for name, size in sizes.items() if name not in others}
    if only:
      pairs = [
          '%s (%d)' % (windows_probe.bounded(name, NAME_LENGTH), only[name])
          for name in largest(only)
      ]
      lines.append(
          '%d name(s) have code only in %s, %d bytes: %s' %
          (len(only), whose, sum(only.values()), shown(pairs, PIECES_SHOWN))
      )
  lines.append(
      "code without a name: GN's %d piece(s), %d bytes; Bazel's %d, %d" %
      tuple(their_nameless + our_nameless)
  )
  return lines


def pieces_text(sides, left):
  """The pieces only one side has, a line each, as a file keeps them: PIECES_KEPT at most.

  Every section's, each side's by section, object file and name: whose,
  the section, the size, the checksum, the object file, the name.
  """
  rows = []
  for whose, (modules, _, names), pieces in zip(('gn', 'bazel'), sides, left):
    rows += sorted((
        section, modules.get(number, 'object file %d' % number), names.get(address, '-'), size,
        checksum, whose
    ) for section, size, checksum, number, address in pieces)
  lines = [
      '%-5s %-8s %9d %08x %s | %s\n' % (whose, section, size, checksum, module, name)
      for section, module, name, size, checksum, whose in rows[:PIECES_KEPT]
  ]
  if len(rows) > PIECES_KEPT:
    lines.append('and %d more\n' % (len(rows) - PIECES_KEPT))
  return ''.join(lines)


def piece_differences(of_gn, of_bazel):
  """How Bazel's link differs from GN's, piece by piece: the report's lines, and the list in full.

  Each side is a PDB's listing (pdb_listing). A piece is the same on both
  sides when its section, its size and the checksum of its bytes are,
  wherever either link has put it. The lines say, section by section, how
  many pieces and bytes each side has and how many of them are the same;
  then what code_lines says of the code that is not.
  """
  kinds = [collections.Counter(piece[:3] for piece in side[1]) for side in (of_gn, of_bazel)]
  common = kinds[0] & kinds[1]
  left = [pieces_left(side[1], common) for side in (of_gn, of_bazel)]
  totals = [section_totals(side[1]) for side in (of_gn, of_bazel)
           ] + [section_totals(common.elements())]
  lines = []
  for section in list(totals[0]) + [name for name in totals[1] if name not in totals[0]]:
    counts = [tuple(total.get(section, (0, 0))) for total in totals]
    lines.append(
        '%s: GN %d piece(s), %d bytes; Bazel %d, %d; the same on both sides %d, %d' %
        ((section,) + counts[0] + counts[1] + counts[2])
    )
  return lines + code_lines(of_gn, of_bazel, left), pieces_text((of_gn, of_bazel), left)


class Trial:
  """One build's trial: the probe's report and clock, and the build."""

  def __init__(self, probe, build, own_flags=False):
    self.probe = probe
    self.build = build
    self.own_flags = own_flags
    self.out = os.path.join(probe.engine_src, 'out', *build['directory'].split('/'))
    self.kept = os.path.join(probe.scratch, 'kept')
    os.makedirs(self.kept)
    self.readobj = os.path.join(
        probe.engine_src, 'flutter', 'buildtools', windows_probe.PREBUILT_HOST, 'clang', 'bin',
        'llvm-readobj' + windows_probe.EXE
    )
    # (archive, binary, GN's archive, Bazel's) where both archives hold the
    # binary's PDB: compare finds them, compare_pieces reads them.
    self.with_pdbs = []

  @property
  def pdbutil(self):
    """llvm-pdbutil, beside llvm-readobj in the checkout's clang package."""
    return os.path.join(os.path.dirname(self.readobj), 'llvm-pdbutil' + windows_probe.EXE)

  def say(self, text):
    self.probe.say(text)

  def unlike_gns(self):
    """Whether the build tried is one that GN's builder does not make in this run.

    A presubmit's GN build has no link-time optimization, whatever its
    flags say (presubmit_flags); a trial of the build's own flags there
    builds with what they say.
    """
    return (
        self.own_flags and bazel_ci.luci_realm() == bazel_ci.TRY_REALM and
        bazel_ci.NO_LTO_FLAG not in self.build['flags']
    )

  def write_directory(self):
    """tools/gn with the build's flags as a Bazel build's; whether it wrote the two files.

    In a presubmit the flags are the ones the recipe passes there
    (presubmit_flags), unless the trial is of the build's own.
    """
    flags = bazel_flags(self.build['flags'])
    if self.unlike_gns():
      self.say(
          "a presubmit, and the build's own flags all the same: no %s after them" %
          bazel_ci.NO_LTO_FLAG
      )
    elif bazel_ci.luci_realm() == bazel_ci.TRY_REALM:
      as_built = presubmit_flags(flags)
      if as_built != flags:
        self.say(
            "a presubmit: %s after the build's own flags, as the recipe has it" %
            bazel_ci.NO_LTO_FLAG
        )
      flags = as_built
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

  def run_tests(self):
    """The build's run_tests.py steps, each as the recipe runs it, in the time that is left.

    run_tests.py reads the directory's description and runs the suites of
    the step's types under Bazel (bazel_ci.run_tests), the trial's own word
    among the build's options (keep_going). What Bazel says of each suite
    the description has is a line of the report, after each step.
    """
    script = os.path.join(self.probe.engine_src, *RUN_TESTS.split('/'))
    hide = windows_probe.hidden(windows_probe.workers_platform(self.probe.engine_src))
    description = bazel_ci.read_build_directory(self.out) or {}
    types = (description.get('tests') or {}).get('types') or {}
    suites = [label for labels in types.values() for label in labels]
    for index, (name, parameters) in enumerate(self.build['tests'], 1):
      self.say('test step %d: %s: run_tests.py %s' % (index, name, ' '.join(parameters)))
      limit = self.probe.remaining() - TESTS_RESERVE_SECS
      if limit <= 60:
        self.say('test step %d is not started: %d s are left for it' % (index, max(0, limit)))
        continue
      try:
        verdict, output = self.probe.run(
            'tests_%d' % index, [sys.executable, script] + parameters,
            limit,
            cwd=self.probe.engine_src,
            show=40,
            hide=hide
        )
      finally:
        # A step that was cut off has left its server; one that ended has
        # shut its own down (bazel_ci.run_tests on a Windows bot).
        if description:
          bazel_ci.end_server(description)
      self.say('test step %d: %s%s' % (index, verdict, windows_probe.status_note(verdict)))
      for label, words in windows_probe.trial_verdicts(output, suites):
        self.say('test: %s: %s' % (label, windows_probe.bounded(words)))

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
    if self.unlike_gns():
      self.say(
          "archive: %s: GN's is a presubmit's, built without link-time optimization, and "
          'this one is built with it: the sizes are not to be compared' % name
      )
    for line in listing_differences(of_gn, listing):
      self.say('archive: %s: %s' % (name, line))
    names_of_gn = {entry[0] for entry in of_gn}
    names = {entry[0] for entry in listing}
    for entry in listing:
      if entry[0] in names_of_gn and BINARY.search(entry[0]):
        facts = [
            self.binary_facts(name, path, entry[0], whose)
            for whose, path in (('gn', theirs), ('bazel', ours))
        ]
        if None not in facts:
          for line in binary_lines('%s in %s' % (entry[0], name), facts[0], facts[1]):
            self.say(line)
        if entry[0] + PDB in names_of_gn and entry[0] + PDB in names:
          self.with_pdbs.append((name, entry[0], theirs, ours))

  def binary_facts(self, archive, path, name, whose):
    """What llvm-readobj says of the entry `name` of the archive at `path`.

    (exports, imported DLLs, the PDB's path, sections, size, format); None
    when the entry is not unpacked or the tool does not read it, which is
    said.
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
    facts = windows_probe.link_facts(texts[0])
    return facts + (windows_probe.section_sizes(texts[1]), size, binary_format(texts[1]))

  def compare_pieces(self):
    """Each binary whose PDB both archives hold: its link held against GN's, piece by piece."""
    if self.unlike_gns():
      # With link-time optimization the linker makes the objects itself,
      # and GN's archive of a presubmit is built without.
      self.say(
          "pieces: not compared: this build has link-time optimization, and GN's of a presubmit "
          'none'
      )
      return
    if not self.with_pdbs:
      self.say("no binary has its PDB in Bazel's archive and in GN's")
    for archive, name, theirs, ours in self.with_pdbs:
      self.pieces(archive, name, theirs, ours)

  def pieces(self, archive, name, theirs, ours):
    """Says how the link of the binary `name` differs from GN's, by the two archives' PDBs."""
    label = '%s in %s' % (name, archive)
    tag = re.sub('[^A-Za-z0-9_.-]', '_', '%s_%s' % (archive, name))
    sides = []
    for whose, path in (('gn', theirs), ('bazel', ours)):
      listing = self.read_pdb('%s (%s)' % (label, whose), '%s_%s' % (tag, whose), path, name + PDB)
      if listing is None:
        self.say('pieces: %s (%s): its PDB is not read' % (label, whose))
        return
      sides.append(listing)
    lines, text = piece_differences(sides[0], sides[1])
    for line in lines:
      self.say('pieces: %s: %s' % (label, line))
    path = os.path.join(self.kept, 'pieces_%s.txt' % tag)
    with open(path, 'w', encoding='utf-8', errors='replace', newline='\n') as stream:
      stream.write(text)
    self.probe.archive('pieces_' + tag, [path])

  def read_pdb(self, label, tag, path, entry):
    """The PDB `entry` of the archive at `path`, as pdb_listing reads the tool's listing of it.

    Says how much the listing holds; None when there is no listing, or one
    that names no piece.
    """
    directory = tempfile.mkdtemp(prefix='pdb', dir=self.kept)
    try:
      with zipfile.ZipFile(path) as stream:
        extracted = stream.extract(entry, directory)
      # The listing is large, and not kept: what is read from it is.
      verdict, output = self.probe.run(
          'pieces_' + tag, [self.pdbutil] + PDB_OPTIONS + [extracted],
          PDB_LIMIT_SECS,
          show=0,
          big=True
      )
      if verdict != 'exit 0':
        return None
      with open(output, encoding='utf-8', errors='replace') as stream:
        listing = pdb_listing(stream)
    except (OSError, zipfile.BadZipFile, KeyError) as error:
      self.say('pieces: %s: not unpacked: %s' % (tag, windows_probe.bounded(str(error))))
      return None
    finally:
      windows_probe.remove_tree(directory)
    if not listing[1]:
      return None
    self.say(
        'pieces: %s: %d object file(s), %d piece(s), %d name(s)' %
        (label, len(listing[0]), len(listing[1]), len(listing[2]))
    )
    return listing

  def remove_directory(self):
    """Removes the build directory, and says whether it is gone."""
    windows_probe.remove_tree(self.out)
    state = 'is still there' if os.path.lexists(self.out) else 'is removed again'
    self.say('out/%s %s' % (self.build['directory'], state))


def trial(probe, builder_file, name, own_flags=False):
  """The trial of one build, start to end."""
  build = builder_build(probe.engine_src, builder_file, name)
  probe.say(
      '%s of %s: out/%s; %d target(s); %d archive(s) to upload' %
      (name, builder_file, build['directory'], len(build['targets']), len(build['uploads']))
  )
  if build['tests']:
    probe.say('%d step(s) of run_tests.py to run after the build' % len(build['tests']))
  run = Trial(probe, build, own_flags)
  if os.path.lexists(run.out):
    probe.say("out/%s is there already: somebody's build, left alone" % build['directory'])
    return
  try:
    if not run.write_directory():
      probe.say('no build: tools/gn did not write the directory')
      return
    verdict = run.run_build()
    probe.say('the build: %s%s' % (verdict, windows_probe.status_note(verdict)))
    if build['tests'] and verdict.startswith('exit '):
      probe.stage('tests', run.run_tests)
    elif build['tests']:
      probe.say('the tests are not run: the build did not end')
    if build['uploads']:
      probe.stage('archives', run.compare)
      probe.stage('pieces', run.compare_pieces)
    else:
      probe.say("the build uploads nothing: no archive is held against GN's")
  finally:
    run.remove_directory()


def argument_parser():
  """The script's arguments, as a step of a builder file writes them."""
  parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
  parser.add_argument('--build', required=True, help="The build's name in its builder file.")
  parser.add_argument(
      '--builder-file', required=True, help="The build's builder file, under engine/src."
  )
  parser.add_argument('--budget', type=int, default=BUDGET_SECS, help='Seconds for all of it.')
  parser.add_argument(
      '--own-flags',
      action='store_true',
      help="In a presubmit too, the build's own flags: no --no-lto after them."
  )
  parser.add_argument(
      '--engine-src',
      default=os.path.normpath(os.path.join(SCRIPT_DIR, '..', '..', '..')),
      help="The checkout's engine/src; this script's own by default."
  )
  return parser


def main(argv):
  """Runs the trial; the exit status is 0 whatever it found."""
  arguments = argument_parser().parse_args(argv[1:])
  logs_dir = os.environ.get('FLUTTER_LOGS_DIR') or tempfile.mkdtemp(prefix='windows_trial_logs')
  os.makedirs(logs_dir, exist_ok=True)
  probe = windows_probe.Probe(
      os.path.abspath(arguments.engine_src), logs_dir, arguments.budget, prefix=PREFIX
  )
  probe.watchdog(arguments.budget + WATCHDOG_GRACE_SECS)
  probe.say('windows_trial.py at %s' % time.strftime('%Y-%m-%d %H:%M:%S %z'))
  left = deadline_seconds()
  probe.say("the task's deadline: " + ('none to read' if left is None else 'in %d s' % left))
  probe.stage('trial', trial, probe, arguments.builder_file, arguments.build, arguments.own_flags)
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
