# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.
"""Runs a GN build inside a Bazel action.

This is the action behind the `gn_build` rule (gn_build.bzl); read that file
first. The rule hands over one JSON parameter file and this script:

  1. assembles a GN source root in a scratch directory, made of symlinks to
     the action's inputs, laid out as `gn` expects them (`.gn`, `build/`,
     `flutter/third_party/dart/`, ...);
  2. writes `args.gn` and runs `gn gen` on that root for one root target;
  3. runs `ninja` on the target -- or, for a build asked for its archives
     alone, on the archives' object files, which leaves aside what the
     target has beyond them (the `data_deps` of a library whose runtime
     files the Bazel side takes from elsewhere);
  4. copies the requested build products to the declared outputs, and
     creates one archive per requested GN library target from the object
     files of its dependency closure.

Everything is addressed relative to the action's working directory (the
execution root), so no path outside it ends up in a command line, in
`build.ninja` or in an output. A Windows host is the exception: its scratch
directory is at the output base, by an absolute path (_scratch_directory).
"""

import hashlib
import json
import os
import posixpath
import re
import shutil
import subprocess
import sys
import time

try:
    import pwd
except ImportError:
    # Windows. The reclient proxy asks who runs it on the other hosts only
    # (Reproxy).
    pwd = None

_OUT_DIR_NAME = "bazel"  # //out/bazel inside the scratch root.


def _log(message):
    print(message, file=sys.stderr)


def _run(argv, cwd=None, log_path=None, env=None):
    """Runs a command; on failure prints its output and exits."""
    if log_path:
        with open(log_path, "w") as log:
            result = subprocess.run(argv, cwd=cwd, stdout=log, stderr=subprocess.STDOUT, env=env)
        if result.returncode != 0:
            with open(log_path, errors="replace") as log:
                tail = log.readlines()[-200:]
            _log("".join(tail))
    else:
        result = subprocess.run(argv, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
        if result.returncode != 0:
            _log(result.stdout.decode(errors="replace"))
    if result.returncode != 0:
        _log("gn_build: command failed (%d): %s" % (result.returncode, " ".join(argv)))
        sys.exit(1)


# ---------------------------------------------------------------------------
# Remote compilation through reclient
# ---------------------------------------------------------------------------


# The credentials the proxy runs with, when the action's environment (the
# strict one: PATH and what --action_env adds) names none. A bot's task
# authenticates through LUCI's emulated metadata server, whose address
# (GCE_METADATA_HOST, a port of the task's) and RBE_use_gce_credentials
# the recipe gives its own reproxy in the environment; a Bazel action sees
# none of it, and reclient's Application Default Credentials then find the
# VM's real metadata server and an account without the scopes (every
# wrapped build of the first presubmit, 11-04). bazel_ci.py writes the
# task's variables to this file, beside the user's caches, before every
# Bazel command on a bot, and the proxy's environment takes them from here
# -- read at run time, not an input of the action, so that the port does
# not change the action's key from task to task. No secrets: an address
# on the loopback interface and two switches.
WRAP_RBE_ENV_FILE = os.path.join(".cache", "flutter_engine_bazel", "wrap_rbe_env.json")

# On a Windows host the file is at Bazel's output user root instead, under
# this name: an action's environment names no home directory there, and
# the machine's outlives the task.
WRAP_RBE_ENV_NAME = "wrap_rbe_env.json"


def _wrap_rbe_env_path(windows=False, execroot=None, path=os.path):
    """Where bazel_ci.py left the proxy's environment; None where the place cannot be told.

    WRAP_RBE_ENV_FILE in the home directory of who runs the action. On a
    Windows host, WRAP_RBE_ENV_NAME at the output user root, which is two
    directories above the execution roots: `execroot`, the action's
    working directory, is <output user root>/<base>/execroot/<workspace>.
    Anywhere else there is no telling.
    """
    if not windows:
        return os.path.join(pwd.getpwuid(os.getuid()).pw_dir, WRAP_RBE_ENV_FILE)
    workspaces = path.dirname(execroot)
    if path.basename(workspaces) != "execroot":
        return None
    return path.join(path.dirname(path.dirname(workspaces)), WRAP_RBE_ENV_NAME)


def _rbe_exec_root(root, windows, path=os.path):
    """reclient's exec root for a wrapped build on a Windows host; None where GN's default serves.

    reclient takes no input from outside its exec root, which GN makes its
    own root (rbe.gni's rbe_exec_root): on the other hosts all a compile
    reads is linked under it. A Windows host's Visual Studio package is
    not. build/vs_toolchain.py finds its own real place through the link
    and reads the record beside it (new_win_toolchain.json), the
    checkout's; so GN is told of the package where depot_tools laid it,
    and the compiles reach it by a path that leads out of the GN root
    (setup_toolchain.py's /winsysroot, relative to the build directory).
    The exec root there is the directory that holds both, the GN root and
    the package: on a bot the task's directory, which has the checkout and
    Bazel's output base. Read as GN's script reads it. None too where
    there is no such record or no such directory (another drive): the
    build then compiles on the machine.
    """
    if not windows:
        return None
    script = path.realpath(path.join(root, "build", "vs_toolchain.py"))
    record = path.join(path.dirname(script), "new_win_toolchain.json")
    try:
        with open(record) as f:
            package = json.load(f)["path"]
        return path.commonpath([path.realpath(root), path.realpath(package)])
    except (OSError, ValueError, KeyError, TypeError):
        return None


class Reproxy:
    """reclient's proxy, started around the wrapped build when the parameters ask for RBE (gn_build.bzl's rbe).

    What the recipe does around a GN build on a bot (the rbe recipe module:
    `bootstrap --re_proxy=reproxy --cfg=reclient-<os>.cfg`, the environment,
    `bootstrap --shutdown`), done here around ninja, so that the wrapped
    build's compiles go to the workers through the rewrapper GN puts in
    front of the compiler (`use_rbe`: build/toolchain/rbe.gni). The proxy
    listens on a socket of its own under /tmp (a sandboxed action's /tmp is
    its own; the path has to be short, a Unix socket's limit being 108
    bytes), logs and keeps its dependency cache under the scratch
    directory, and authenticates as its environment says: a bot's
    metadata server (WRAP_RBE_ENV_FILE) or a developer's
    GOOGLE_APPLICATION_CREDENTIALS (--action_env). Without either, or when
    it cannot start, the build goes on without it, locally, and says so: a
    proxy without credentials fails every compile outright
    (`remote_local_fallback` does not cover Unauthenticated), and a wrapped
    build is better slow than failed.

    On a Windows host (`windows`) the programs have their `.exe`, and the
    proxy listens on a named pipe of its own. GN's rewrapper has to be
    told that address, since the host's rewrapper configuration names the
    pipe of the recipe's proxy, and an exec root that holds the Visual
    Studio package too (_rbe_exec_root): both are GN arguments there
    (gn_args). `execroot` is the action's working directory.
    """

    def __init__(self, params, scratch, windows=False, execroot=None):
        self.params = params
        self.windows = windows
        exe = ".exe" if windows else ""
        self.bootstrap = os.path.abspath(os.path.join(params["reclient_dir"], "bootstrap" + exe))
        self.reproxy = os.path.abspath(os.path.join(params["reclient_dir"], "reproxy" + exe))
        self.cfg = os.path.abspath(params["bootstrap_cfg"])
        logs = os.path.abspath(os.path.join(scratch, "reproxy"))
        tmp = os.path.join(logs, "tmp")
        os.makedirs(tmp, exist_ok=True)
        # The scanner refuses a temporary directory others could read.
        os.chmod(tmp, 0o700)
        self.logs = logs
        self.env = dict(os.environ)
        self.credentials = None
        self.env_path = _wrap_rbe_env_path(windows, execroot or os.getcwd())
        if self.env_path and os.path.exists(self.env_path):
            with open(self.env_path) as f:
                self.env.update({str(key): str(value) for key, value in json.load(f).items()})
            self.credentials = self.env_path
        elif self.env.get("GOOGLE_APPLICATION_CREDENTIALS"):
            self.credentials = "GOOGLE_APPLICATION_CREDENTIALS"
        if not windows and not self.env.get("USER"):
            # The strict action environment has no USER; the scanner compares
            # it with the owner of its files.
            self.env["USER"] = pwd.getpwuid(os.getuid()).pw_name
        address = "pipe://reproxy-%d.pipe" if windows else "unix:///tmp/reproxy-%d.sock"
        self.address = address % os.getpid()
        self.env.update({
            "RBE_server_address": self.address,
            "RBE_log_dir": logs,
            "RBE_proxy_log_dir": logs,
            "RBE_output_dir": logs,
            "RBE_cache_dir": os.path.join(logs, "deps_cache"),
            "RBE_log_format": "reducedtext",
        })
        if windows:
            # A Windows program's temporary directory.
            self.env.update({"TMP": tmp, "TEMP": tmp})
        else:
            # The dependency scanner's temporary files: left to itself it
            # picks the user's runtime directory (/run/user/<uid>), which a
            # sandbox mounts read-only, and every compile then falls back to
            # the machine ("Failed to execute compiler to get c++ system
            # include paths"); the directory must be the user's alone (0700).
            self.env.update({"GOMA_TMP_DIR": tmp, "TMPDIR": tmp})
        self.started = False

    def gn_args(self, root):
        """A Windows host's GN arguments for the proxy besides the rule's; None if it cannot serve.

        The proxy's address and the exec root (_rbe_exec_root), as GN
        strings; nothing on the other hosts, whose rewrapper takes the
        address from the environment and GN's own root for the exec root.
        """
        if not self.windows:
            return {}
        exec_root = _rbe_exec_root(root, True)
        if not exec_root:
            return None
        return {
            "rbe_exec_root": '"%s"' % exec_root.replace("\\", "/"),
            "rbe_server_address": '"%s"' % self.address,
        }

    def start(self):
        """Starts the proxy; True when it runs."""
        if not self.credentials:
            _log("gn_build: no credentials for reproxy (neither %s nor GOOGLE_APPLICATION_CREDENTIALS in the "
                 "action's environment); the build runs without RBE" % self.env_path)
            return False
        argv = [self.bootstrap, "--re_proxy=" + self.reproxy, "--cfg=" + self.cfg]
        result = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=self.env)
        if result.returncode != 0:
            _log("gn_build: reproxy did not start (%d); the build runs without RBE:\n%s" % (
                result.returncode, result.stdout.decode(errors="replace")[-4000:]))
            return False
        self.started = True
        return True

    def stop(self):
        """Stops the proxy and logs what it did (rbe_metrics.txt)."""
        if not self.started:
            return
        self.started = False
        argv = [self.bootstrap, "--shutdown", "--cfg=" + self.cfg]
        result = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=self.env)
        if result.returncode != 0:
            _log("gn_build: reproxy shutdown failed (%d):\n%s" % (
                result.returncode, result.stdout.decode(errors="replace")[-4000:]))
        metrics = os.path.join(self.logs, "rbe_metrics.txt")
        if os.path.exists(metrics):
            _log("gn_build: reproxy: " + _metrics_summary(metrics))


def _metrics_summary(path):
    """rbe_metrics.txt's record count and CompletionStatus counts as one line (a text proto: stats { name counts_by_value { name count } })."""
    records = None
    statuses = {}
    stat = None
    value = None
    with open(path, errors="replace") as f:
        for line in f:
            match = re.match(r'^num_records: (\d+)', line)
            if match:
                records = int(match.group(1))
                continue
            match = re.match(r'^\tname: "([^"]+)"', line)
            if match:
                stat = match.group(1)
                continue
            match = re.match(r'^\t\tname: "([^"]+)"', line)
            if match:
                value = match.group(1)
                continue
            match = re.match(r'^\t\tcount: (\d+)', line)
            if match and stat == "CompletionStatus" and value:
                statuses[value] = int(match.group(1))
    return "%s records; %s" % (
        records, ", ".join("%s %d" % item for item in sorted(statuses.items())) or "no completion statuses")


# ---------------------------------------------------------------------------
# Source root
# ---------------------------------------------------------------------------


def _scratch_directory(scratch, execroot, windows, path=os.path):
    """Where the GN root and its build directory are made: `scratch`, except on a Windows host.

    The rule names a directory beside the action's outputs
    (bazel-out/<configuration>/bin/<package>/<name>.gn). A Windows program
    opens no path of 260 characters or more unless the machine and the
    program are both set up for it (a CI machine is; not every program of
    a build need be), and on a CI machine that directory is about 150
    characters deep before the tree's own paths begin: the Dart tree's
    deepest file adds 185, an object file of the VM 126. So there the
    directory is `gn/<digest of the rule's name for it>` at the output
    base, a dozen characters under it: one for each configuration of each
    target, as the rule's are. Nothing sandboxes a Windows host's action,
    so the place is as reachable as the one beside the outputs, and like it
    it goes with the output base. `execroot` is the working directory,
    <output base>/execroot/<workspace>; anywhere else the rule's directory
    stays.
    """
    if not windows:
        return scratch
    workspaces = path.dirname(execroot)
    if path.basename(workspaces) != "execroot":
        return scratch
    digest = hashlib.sha256(scratch.encode()).hexdigest()[:8]
    return path.join(path.dirname(workspaces), "gn", digest)


def _link_path(root, where, below="", path=os.path):
    """Where a file is linked under the GN root: one spelling for one file, on every host.

    `where` (a tree entry's place under the root) and `below` (a file's path
    under the entry's base) are Bazel's, written with `/`; `root` is the
    host's. Joined, the three leave both separators in one path on a Windows
    host: a path Windows opens, but not the string a walk of the tree gives
    for the same file (_walked_path), which is what tells a link to keep
    from a stale one (_prune_tree). normpath spells both alike; on the other
    hosts it changes nothing of these paths.
    """
    return path.normpath(path.join(root, where, below))


def _walked_path(directory, name, path=os.path):
    """A file that a walk of the GN root met, spelled as _link_path spells it."""
    return path.normpath(path.join(directory, name))


def _prune_tree(root, expected, keep=()):
    """Removes links under `root` that are not in `expected`, and the directories left empty.

    `expected` is what _link_tree returned. Entries of `root` named in `keep`
    (the build directory) are not entered.
    """
    removed = 0
    directories = []
    # Top-down, so that dropping names from `dirnames` prunes the walk.
    for dirpath, dirnames, filenames in os.walk(root):
        if dirpath == root:
            dirnames[:] = [d for d in dirnames if d not in keep]
        directories.append(dirpath)
        # Symlinks to directories are listed in dirnames but not entered.
        for name in filenames + [d for d in dirnames if os.path.islink(os.path.join(dirpath, d))]:
            full = _walked_path(dirpath, name)
            if full not in expected:
                os.unlink(full)
                removed += 1
    for directory in reversed(directories):
        if directory != root and not os.listdir(directory):
            os.rmdir(directory)
    return removed


def _link_tree(root, tree):
    """Creates or refreshes the GN source root: a symlink per input file.

    Each entry of `tree` maps the files of one Bazel target (`files`, below
    the execution-root-relative directory `base`) to a path under the root.
    Linking file by file rather than directory by directory means that the GN
    build sees exactly the action's declared inputs, whether or not the
    action is sandboxed. Links that are already right are kept, so that a
    persistent root (unsandboxed runs) is refreshed rather than rebuilt.

    Returns the set of link paths, each as _link_path spells it.
    """
    links = set()
    made_dirs = set()
    for entry in tree:
        base = entry["base"]
        for path in entry["files"]:
            if path == base:
                link = _link_path(root, entry["path"])
            else:
                if not path.startswith(base + "/"):
                    raise SystemExit("gn_build: %s is not under %s" % (path, base))
                link = _link_path(root, entry["path"], path[len(base) + 1:])
            link_dir = os.path.dirname(link)
            if link_dir not in made_dirs:
                os.makedirs(link_dir, exist_ok=True)
                made_dirs.add(link_dir)
            target = os.path.relpath(path, link_dir)
            if os.path.lexists(link):
                if os.path.islink(link) and os.readlink(link) == target:
                    links.add(link)
                    continue
                if os.path.isdir(link) and not os.path.islink(link):
                    shutil.rmtree(link)
                else:
                    os.unlink(link)
            # Windows tells a link to a directory from a link to a file when
            # the link is made; every other host ignores the word.
            os.symlink(target, link, target_is_directory=os.path.isdir(path))
            links.add(link)
    return links


def _tree_path(tree, path):
    """Where an input is linked under the source root, written with `/`; None if it is not there."""
    for entry in tree:
        base = entry["base"]
        if path == base:
            return entry["path"]
        if path.startswith(base + "/") and path in entry["files"]:
            return posixpath.join(entry["path"], path[len(base) + 1:])
    return None


def _script_executable(tree, python, out_dir, path=os.path):
    """What GN is told of its scripts' interpreter (--script-executable).

    An interpreter the tree has is named as GN names a file of its root,
    `//` and the place under it, the form the checkout's own `.gn` has it
    in. GN makes of that the path from the build directory, which is where
    it runs its scripts and where ninja runs the rules that name the
    interpreter, and the same string on every host. Given that string
    itself, GN takes it as it stands on every host but a Windows one: there
    it looks for a relative name in its own working directory and along
    PATH, finds this one in neither, and then starts its first script with
    an interpreter named "" ("Could not execute interpreter"). An
    interpreter outside the tree is still named by its path from the build
    directory; no wrapped build has one there.
    """
    inside = _tree_path(tree, python)
    if inside is not None:
        return "//" + inside
    return path.relpath(python, out_dir)


def _write_args(out_dir, args):
    lines = ["%s = %s" % (name, value) for name, value in sorted(args.items())]
    content = "\n".join(lines) + "\n"
    path = os.path.join(out_dir, "args.gn")
    if os.path.exists(path):
        with open(path) as f:
            if f.read() == content:
                return
    with open(path, "w") as f:
        f.write(content)


# ---------------------------------------------------------------------------
# Archives
# ---------------------------------------------------------------------------

_OBJECT_TARGET_TYPES = ("source_set", "static_library")

# What GN's toolchains name a compile's output: .obj under the Windows one
# (build/toolchain/win), .o under the others.
_OBJECT_SUFFIXES = (".o", ".obj")
_FOLLOWED_TARGET_TYPES = _OBJECT_TARGET_TYPES + ("group", "action", "action_foreach", "copy", "generated_file")


def _strip_toolchain(label):
    return label.split("(", 1)[0]


def _closure(label, desc, stop_labels, stop_prefixes):
    """The targets whose objects belong to `label`'s archive.

    Walks `deps` from `label`, not entering other exported labels or targets
    whose label starts with one of `stop_prefixes` (those come from Bazel
    dependencies of the archive's facade) and not following executables and
    shared libraries, which are build products of their own.
    """
    result = []
    seen = set()
    pending = [label]
    while pending:
        current = _strip_toolchain(pending.pop())
        if current in seen:
            continue
        seen.add(current)
        target = desc.get(current)
        if target is None:
            raise SystemExit("gn_build: %s (reached from %s) is not in the GN build" % (current, label))
        kind = target["type"]
        if kind not in _FOLLOWED_TARGET_TYPES:
            continue
        if kind in _OBJECT_TARGET_TYPES:
            result.append(current)
        for dep in target.get("deps", []):
            stripped = _strip_toolchain(dep)
            if stripped in stop_labels or stripped.startswith(stop_prefixes):
                continue
            pending.append(dep)
    return result


def _gn_desc(gn, gn_switches, out_dir, what):
    """`gn desc` of every target, as JSON. Needs the switches `gn gen` ran with."""
    argv = [gn, "desc", out_dir, "*"] + ([what] if what else []) + gn_switches + ["--format=json"]
    result = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode != 0:
        _log(result.stderr.decode(errors="replace"))
        raise SystemExit("gn_build: gn desc failed")
    return json.loads(result.stdout)


def _archive_objects(params, gn, gn_switches, out_dir):
    """Each archive's label and object files (paths in the build directory), by output.

    From `gn desc` alone, which needs the generated build and nothing built.
    """
    archives = params["archives"]
    if not archives:
        return {}
    desc = _gn_desc(gn, gn_switches, out_dir, None)
    source_outputs = _gn_desc(gn, gn_switches, out_dir, "source_outputs")
    exported = {_strip_toolchain(spec["label"]) for spec in archives.values()}
    stop_prefixes = tuple(params["archive_boundaries"])

    result = {}
    claimed = {}
    for output, spec in sorted(archives.items()):
        label = _strip_toolchain(spec["label"])
        objects = []
        for target in _closure(label, desc, exported - {label}, stop_prefixes):
            for outputs in source_outputs.get(target, {}).get("source_outputs", {}).values():
                for path in outputs:
                    if path.endswith(_OBJECT_SUFFIXES):
                        objects.append(path)
                        owner = claimed.setdefault(path, label)
                        if owner != label:
                            raise SystemExit(
                                "gn_build: %s is reached from both %s and %s; export the GN "
                                "target that owns it as an archive of its own so that neither "
                                "contains it twice" % (path, owner, label))
        if not objects:
            raise SystemExit("gn_build: no object files for %s" % label)
        result[output] = (label, objects)
    return result


def _make_archives(params, archive_objects, out_dir):
    for output, (label, objects) in sorted(archive_objects.items()):
        # Object paths are relative to the build directory, so ar runs there.
        response = os.path.basename(output) + ".objects"
        with open(os.path.join(out_dir, response), "w") as f:
            f.write("\n".join(sorted(objects)) + "\n")
        if os.path.lexists(output):
            os.unlink(output)
        # D: deterministic (zeroed uids and timestamps); c: create; s: index.
        _run([os.path.abspath(params["ar"]), "rcsD", os.path.abspath(output), "@" + response], cwd=out_dir)
        # The archive holds every object: an archiver that quietly skipped
        # them (an 8-byte `!<arch>` with 404 objects listed, seen on a Mac)
        # would leave a link to fail far from here.
        listing = subprocess.run(
            [os.path.abspath(params["ar"]), "t", os.path.abspath(output)],
            cwd=out_dir, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        members = [m for m in listing.stdout.decode(errors="replace").splitlines() if m]
        if listing.returncode != 0 or len(members) != len(objects):
            missing = [o for o in objects if not os.path.exists(os.path.join(out_dir, o))]
            raise SystemExit(
                "gn_build: %s holds %d members for %d objects of %s (ar t exit %d; %d of the objects "
                "do not exist: %s)" % (
                    os.path.basename(output), len(members), len(objects), label, listing.returncode,
                    len(missing), " ".join(missing[:5])))
        _log("  %s: %d objects from %s" % (os.path.basename(output), len(objects), label))


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------


def _relative_compile_commands(commands, out_dir, execroot):
    """GN's compile commands with the execution root taken out of them.

    GN writes the absolute build directory, and //build/config/gcc's
    relative_paths config puts the absolute source root into every command
    (-fdebug-prefix-map). Both are rewritten relative to the execution
    root, which keeps the file reproducible and free of paths outside it;
    consumers prefix the execution root themselves. On Windows the root
    is spelled with the host's separator and, where a tool was handed a
    path with slashes, with those; the build directory itself is outside
    the root there (_scratch_directory) and stays as GN wrote it.
    """
    prefixes = sorted({execroot + os.sep, execroot.replace(os.sep, "/") + "/"})
    for command in commands:
        command["directory"] = out_dir
        for prefix in prefixes:
            command["command"] = command["command"].replace(prefix, "")
    return commands


def _copy_output(src, dest):
    if os.path.lexists(dest):
        os.unlink(dest)
    shutil.copyfile(src, dest)
    shutil.copymode(src, dest)


def main(argv):
    with open(argv[1]) as f:
        params = json.load(f)

    cpus = os.cpu_count() or 1
    jobs = cpus
    scratch = _scratch_directory(params["scratch"], os.getcwd(), os.name == "nt")
    if scratch != params["scratch"]:
        _log("gn_build: the scratch directory is %s" % scratch)
    root = os.path.join(scratch, "root")
    out_dir = os.path.join(root, "out", _OUT_DIR_NAME)
    os.makedirs(out_dir, exist_ok=True)

    started = time.monotonic()
    links = _link_tree(root, params["tree"])
    _prune_tree(root, links, keep=("out",))
    linked = time.monotonic()

    args = dict(params["gn_args"])
    env = None
    reproxy = None
    if params.get("rbe"):
        reproxy = Reproxy(params["rbe"], scratch, windows=os.name == "nt")
        # A Windows host's own arguments for it; none on the others.
        host_args = reproxy.gn_args(root)
        if host_args is None:
            _log("gn_build: no directory holds both the GN root and the Visual Studio package that "
                 "build/vs_toolchain.py's record names; the build runs without RBE")
            reproxy = None
        elif reproxy.start():
            # The compiles on the workers: the recipe's job count (80 a core;
            # build_util's _calculate_j_value) and GN's RBE arguments
            # (use_rbe, the rewrapper's configuration and strategy, from
            # gn_build.bzl).
            args.update(params["rbe"]["gn_args"])
            args.update(host_args)
            jobs = _rbe_jobs(cpus)
            env = reproxy.env
        else:
            reproxy = None
    args.setdefault("concurrent_toolchain_jobs", str(cpus))
    _write_args(out_dir, args)
    prepared = time.monotonic()
    try:
        return _build(params, scratch, root, out_dir, jobs, env, started, linked, prepared, links)
    finally:
        # Whatever happens to the build, the proxy does not outlive the action.
        if reproxy:
            reproxy.stop()


def _rbe_jobs(cpus):
    """The ninja job count of a build whose compiles go to the workers, and the descriptors it takes.

    80 a core, as the recipe runs a GN build under reclient, and on a Mac at
    most 800 as the recipe caps it there (crbug.com/936864): ninja's Darwin
    build waits on its jobs' pipes with pselect(2), which is bounded by
    FD_SETSIZE, 1024 descriptors -- `ninja -j1280` on a 16-core Mac died
    with "pipe: Too many open files". A pipe per
    job besides needs the process's descriptor limit raised: macOS's
    default soft limit is 256.
    """
    jobs = cpus * 80
    if sys.platform == "darwin":
        jobs = min(jobs, 800)
    _raise_descriptor_limit(jobs + 256)
    return jobs


def _raise_descriptor_limit(wanted):
    """Raises the soft RLIMIT_NOFILE to `wanted` where it is lower, as far as the hard limit allows."""
    try:
        import resource  # pylint: disable=import-outside-toplevel
    except ImportError:  # Not POSIX.
        return
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft == resource.RLIM_INFINITY or soft >= wanted:
        return
    new = wanted if hard == resource.RLIM_INFINITY else min(wanted, hard)
    if new <= soft:
        _log("gn_build: the descriptor limit stays at %d (hard limit %d); ninja wants %d" % (soft, hard, wanted))
        return
    try:
        resource.setrlimit(resource.RLIMIT_NOFILE, (new, hard))
    except (ValueError, OSError) as error:
        _log("gn_build: could not raise the descriptor limit from %d to %d: %s" % (soft, new, error))


def _build(params, scratch, root, out_dir, jobs, env, started, linked, prepared, links):
    """`gn gen`, ninja, the outputs, the archives and the timing line; the exit status."""

    # GN records the script interpreter's path relative to the build
    # directory when it is inside the root, so it is used through the symlink
    # tree when the tree contains it. (GN resolves its own path for the
    # regeneration rule, so there is no point in doing the same for gn.)
    gn = params["gn"]
    gn_switches = [
        "--root=" + root,
        "--root-target=" + params["root_target"],
        "--script-executable=" + _script_executable(params["tree"], params["python"], out_dir),
    ]
    _run([gn, "gen", out_dir] + gn_switches + ["--export-compile-commands", "--fail-on-unused-args"])
    archive_objects = _archive_objects(params, gn, gn_switches, out_dir)
    generated = time.monotonic()

    if params.get("archives_only"):
        # The archives' objects themselves, which ninja builds with the
        # generated sources they are ordered after and nothing else of the
        # target (gn_build.bzl's archives_only).
        targets = sorted({path for _, objects in archive_objects.values() for path in objects})
    else:
        targets = [params["ninja_target"]]
    _run(
        [params["ninja"], "-C", out_dir, "-j", str(jobs)] + targets,
        log_path=os.path.join(scratch, "ninja.log"),
        env=env,
    )
    built = time.monotonic()

    for output, path in params["outputs"].items():
        _copy_output(os.path.join(out_dir, path), output)
        install_name = params.get("install_names", {}).get(output)
        if install_name:
            # A dynamic library's install name, rewritten on the copy (see
            # gn_build.bzl's install_names).
            _run([params["install_name_tool"], "-id", install_name, output])
    _make_archives(params, archive_objects, out_dir)

    if params.get("compile_commands"):
        with open(os.path.join(out_dir, "compile_commands.json")) as f:
            commands = json.load(f)
        with open(params["compile_commands"], "w") as f:
            json.dump(_relative_compile_commands(commands, out_dir, os.getcwd()), f, indent=2)
    finished = time.monotonic()

    _log("gn_build %s: %d links %.1fs, %sgn gen %.1fs, ninja -j%d%s %.0fs, outputs %.1fs" % (
        params["root_target"], len(links), linked - started,
        "reproxy %.1fs, " % (prepared - linked) if env else "", generated - prepared,
        jobs, " with RBE" if env else "", built - generated, finished - built))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
