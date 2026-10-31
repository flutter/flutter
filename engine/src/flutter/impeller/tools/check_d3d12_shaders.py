# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Compiles every HLSL file impellerc emitted for the Direct3D 12 backend.

The engine build only translates GLSL to HLSL text; the backend compiles it at
runtime. This script closes the loop at build time by running the Windows SDK
shader compiler over the translated sources, so a shader that d3dcompiler
rejects fails here instead of in an app.

Usage:
  check_d3d12_shaders.py --build-dir out/host_debug_unopt [--fxc PATH]
                         [--dxc PATH] [--verbose]
"""

import argparse
import glob
import os
import re
import subprocess
import sys

STAGE_PROFILES = {
    'vert': 'vs',
    'frag': 'ps',
    'comp': 'cs',
}

# SPIRV-Cross emits the entry point as the last function definition in the
# file, named after the renamed SPIR-V entry point.
FUNCTION_RE = re.compile(r'^(?:\[numthreads\([^)]*\)\]\s*)?[A-Za-z_][\w:<>]*\s+'
                         r'([A-Za-z_]\w*)\s*\([^;]*$', re.MULTILINE)


def find_sdk_tool(name):
  roots = [
      os.environ.get('WindowsSdkDir'),
      r'C:\Program Files (x86)\Windows Kits\10',
  ]
  candidates = []
  for root in roots:
    if not root:
      continue
    for path in glob.glob(os.path.join(root, 'bin', '10.*', 'x64', name)):
      candidates.append(path)
  if not candidates:
    return None
  # Newest SDK wins.
  return sorted(candidates)[-1]


def entry_point(source):
  matches = FUNCTION_RE.findall(source)
  if not matches:
    return None
  return matches[-1]


def stage_of(path):
  parts = os.path.basename(path).split('.')
  # name.vert.hlsl or name.vert.spv.hlsl style; take the first known stage.
  for part in parts:
    if part in STAGE_PROFILES:
      return part
  return None


def compile_one(tool, is_dxc, path, profile, entry):
  if is_dxc:
    cmd = [tool, '-T', profile.replace('5_1', '6_0'), '-E', entry, '-Fo',
           os.devnull, path]
  else:
    cmd = [tool, '/nologo', '/T', profile, '/E', entry, '/Fo', os.devnull,
           path]
  result = subprocess.run(cmd, capture_output=True, text=True)
  return result.returncode, (result.stdout + result.stderr).strip()


def main():
  parser = argparse.ArgumentParser()
  parser.add_argument('--build-dir', required=True)
  parser.add_argument('--fxc', default=None)
  parser.add_argument('--dxc', default=None,
                      help='Also compile with DXC at shader model 6.0.')
  parser.add_argument('--verbose', action='store_true')
  args = parser.parse_args()

  fxc = args.fxc or find_sdk_tool('fxc.exe')
  if not fxc or not os.path.exists(fxc):
    print('fxc.exe not found; pass --fxc', file=sys.stderr)
    return 2
  dxc = args.dxc
  if dxc and not os.path.exists(dxc):
    print('dxc.exe not found at', dxc, file=sys.stderr)
    return 2

  # impellerc writes each archive's HLSL under a d3d12/ intermediates
  # directory; hand-written .hlsl fixtures elsewhere are inputs, not outputs.
  pattern = os.path.join(args.build_dir, 'gen', 'flutter', 'impeller', '**',
                         'd3d12', '*.hlsl')
  files = sorted(glob.glob(pattern, recursive=True))
  # Written to exceed the thread group limit; the backend rejects it before it
  # reaches the shader compiler, so fxc never sees it either.
  files = [f for f in files if 'oversized_workgroup_test' not in f]
  if not files:
    print('No HLSL files under', pattern, file=sys.stderr)
    return 2

  failures = []
  for path in files:
    stage = stage_of(path)
    if stage is None:
      failures.append((path, 'cannot infer shader stage from file name'))
      continue
    with open(path, encoding='utf-8') as f:
      source = f.read()
    entry = entry_point(source)
    if entry is None:
      failures.append((path, 'cannot find entry point'))
      continue
    profile = STAGE_PROFILES[stage] + '_5_1'
    code, output = compile_one(fxc, False, path, profile, entry)
    if code != 0:
      failures.append((path, 'fxc %s %s\n%s' % (profile, entry, output)))
    elif args.verbose:
      print('ok  fxc', profile, os.path.relpath(path, args.build_dir))
    if dxc:
      code, output = compile_one(dxc, True, path, profile, entry)
      if code != 0:
        failures.append((path, 'dxc %s %s\n%s' % (profile, entry, output)))
      elif args.verbose:
        print('ok  dxc', profile, os.path.relpath(path, args.build_dir))

  print('%d HLSL files, %d failures' % (len(files), len(failures)))
  for path, message in failures:
    print('FAIL', os.path.relpath(path, args.build_dir))
    print('    ' + message.replace('\n', '\n    '))
  return 1 if failures else 0


if __name__ == '__main__':
  sys.exit(main())
