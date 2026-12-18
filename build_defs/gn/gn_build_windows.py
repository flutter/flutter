# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""gn_build.py's part for a Windows host: what reclient's proxy needs differently there.

gn_build.py starts reclient's proxy around a wrapped GN build whose
compiles go to the RBE workers (its Reproxy). What a Windows host needs
for it is here, apart: gn_build.py loads this file on a Windows host only,
and it is an input of a wrapped build there only (gn_build.bzl), so that a
change of it leaves every other host's wrapped builds as they were -- and
this part is found out on a bot, a run at a time.
"""

import json
import os

# The file with the proxy's environment, which bazel_ci.py writes on a bot,
# is at Bazel's output user root under this name: an action's environment
# names no home directory on a Windows host, and the machine's outlives the
# task.
WRAP_RBE_ENV_NAME = 'wrap_rbe_env.json'


def wrap_rbe_env_path(execroot, path=os.path):
  """Where bazel_ci.py left the proxy's environment; None where the place cannot be told.

  WRAP_RBE_ENV_NAME at the output user root, which is two directories
  above the execution roots: `execroot`, the action's working directory,
  is <output user root>/<base>/execroot/<workspace>. Anywhere else there is
  no telling.
  """
  workspaces = path.dirname(execroot)
  if path.basename(workspaces) != 'execroot':
    return None
  return path.join(path.dirname(path.dirname(workspaces)), WRAP_RBE_ENV_NAME)


def rbe_exec_root(root, path=os.path):
  """reclient's exec root for a wrapped build, or None: the build then compiles on the machine.

  reclient takes no input from outside its exec root, which GN makes its
  own root (rbe.gni's rbe_exec_root): on the other hosts all a compile
  reads is linked under it. A Windows host's Visual Studio package is not.
  build/vs_toolchain.py finds its own real place through the link and
  reads the record beside it (new_win_toolchain.json), the checkout's; so
  GN is told of the package where depot_tools laid it, and the compiles
  reach it by a path that leads out of the GN root (setup_toolchain.py's
  /winsysroot, relative to the build directory). The exec root is the
  directory that holds both, the GN root and the package: on a bot the
  task's directory, which has the checkout and Bazel's output base. Read
  as GN's script reads it. None where there is no such record or no such
  directory (another drive).
  """
  script = path.realpath(path.join(root, 'build', 'vs_toolchain.py'))
  record = path.join(path.dirname(script), 'new_win_toolchain.json')
  try:
    with open(record, encoding='utf-8') as stream:
      package = json.load(stream)['path']
    return path.commonpath([path.realpath(root), path.realpath(package)])
  except (OSError, ValueError, KeyError, TypeError):
    return None


def programs(reclient_dir, path=os.path):
  """bootstrap and reproxy, by their real paths.

  reproxy looks for the dependency scanner beside itself, and finds its
  own place by resolving its path's links (reclient's
  pathtranslator.BinaryRelToAbs: Go's filepath.EvalSymlinks). Since Go 1.23
  that call fails on a path with a junction among its directories, and a
  repository under Bazel's execution root, where `reclient_dir` is, is a
  junction on Windows: started through it, the proxy stops with
  "`scandeps_server` was not found in the same directory as `reproxy`: The
  system cannot find the path specified", the file being there (a bot's
  first run with a proxy said so).
  """
  return tuple(
      path.realpath(path.join(reclient_dir, name + '.exe')) for name in ('bootstrap', 'reproxy')
  )


def address(pid):
  """The proxy's address: a named pipe of its own (the recipe's proxy has reproxy.pipe)."""
  return 'pipe://reproxy-%d.pipe' % pid


def environment(tmp):
  """The proxy's environment besides every host's: a Windows program's temporary directory."""
  return {'TMP': tmp, 'TEMP': tmp}


def gn_args(root, proxy_address):
  """GN's arguments for the proxy besides the rule's; None if it cannot serve.

  The exec root (rbe_exec_root) and the proxy's address, as GN strings:
  the host's rewrapper configuration names the pipe of the recipe's proxy,
  and GN's default exec root is its own root.
  """
  exec_root = rbe_exec_root(root)
  if not exec_root:
    return None
  return {
      'rbe_exec_root': '"%s"' % exec_root.replace('\\', '/'),
      'rbe_server_address': '"%s"' % proxy_address,
  }
