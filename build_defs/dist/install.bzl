# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""`bazel run` targets that lay a build's files into GN's build directory.

CI's recipes read a directory laid out as GN's `engine/src/out/<build>/`
is: the archives from its `zip_archives/`, a build's executables and
libraries from its root. Under Bazel each of those is an output under its
own package in bazel-bin; install copies a chosen set of them to where the
consumers look -- `engine/src/out/<variant>/<path>`, `<variant>` being GN's
name for the configuration's build directory (host_debug_unopt,
host_release, ...; checkout_view.bzl) -- or to a directory named on the
command line. The copies land in the checkout (BUILD_WORKSPACE_DIRECTORY),
outside Bazel's output tree, as GN's would; the rule's own output is the
script that copies. The installs are the builders' (ci/builders/BUILD.bazel,
one per CI build over its ninja targets); the flutter tool reads a
developer's build where Bazel built it instead, through the manifest
`local_engine` (local_engine.bzl) writes, which shares this rule's
attributes and aspect.

    bazel run --config=ci_host_release //engine/src/flutter/ci/builders:ci_host_release
    bazel run --config=ci_host_debug //engine/src/flutter/ci/builders:ci_host_debug -- engine/src/out/ci/host_debug_bazel

`contents` are targets whose dependency closure says where GN's build
directory holds its files (BuildDirectoryInfo, build_directory.bzl: copies,
actions, generated files, archives; a cc_binary's executable or shared
library at the build root, as GN puts them -- stripped, as GN's link tools
leave them, with the binary as linked under exe.unstripped/ or
lib.unstripped/); `files` maps a target to the directory
under the build directory that holds its files by base name (`` for the
build directory itself, `gen`, `flutter_patched_sdk`), for rules that do not
say; `trees` are zip_tree targets, whose files go at their paths under the
tree's destination (`dart-sdk/bin/dart`); `archives` are zip_bundle targets,
whose archives go under `zip_archives/` at the path the bundle names.

What an install lays has the modes GN's build directory has: 0755 for a
program, 0644 for the rest (modes.py, run over the copies at the end of the
script). The copies themselves would be 0555 one and all, as every output of
a Bazel action is, and the recipe's generators zip the Apple frameworks from
this directory, modes included: a framework's headers went out executable.

On a Windows host the install is a batch file instead (Windows starts no
shell script): one command, which starts the checkout's Python with
install_files.py and a manifest of the same entries. The program does what
the script does, step for step, and the batch file names its three files by
its own place (`%~dp0`), so it runs from any directory.
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("//build_defs/config:checkout_view.bzl", "ENGINE_SRC", "build_directory_attrs", "build_directory_variant")
load("//build_defs/gn:build_directory.bzl", "binary_entries", "build_directory_aspect", "collected_build_directory_entries")
load("//build_defs/testing:batch_launcher.bzl", "batch_path")
load(":zip_bundle.bzl", "ZipTreeInfo")

def install_entries(ctx, contents, files, trees, archives):
    """The (file, path under the build directory) pairs an install's attributes name, each path once.

    Args:
      ctx: the rule context (for messages).
      contents: targets whose dependency closure places its files itself
        (BuildDirectoryInfo, collected by build_directory_aspect).
      files: targets mapped to the directory under the build directory that
        holds their files by base name.
      trees: zip_tree targets.
      archives: zip_bundle targets, under zip_archives/.

    Returns:
      A list of (File, path) pairs, in order, with no path twice; two files
      at one path fail.
    """
    entries = []
    for target in contents:
        entries.extend(collected_build_directory_entries(target))
    for target, directory in files.items():
        directory = directory.strip("/")

        # An executable or shared library lands as GN's link tool leaves it:
        # stripped, with the binary as linked under exe.unstripped/ or
        # lib.unstripped/ (build_directory.bzl).
        binary = binary_entries(target)
        if binary != None:
            for file, path in binary:
                entries.append((file, paths.join(directory, path) if directory else path))
            continue
        for file in target[DefaultInfo].files.to_list():
            entries.append((file, paths.join(directory, file.basename) if directory else file.basename))
    for target in trees:
        entries.extend(target[ZipTreeInfo].entries)
    for target in archives:
        for file in target[DefaultInfo].files.to_list():
            marker = "/zip_archives/"
            if marker not in file.short_path:
                fail("%s: %s is not an archive under zip_archives/" % (ctx.label, file.short_path))
            entries.append((file, "zip_archives/" + file.short_path.split(marker, 1)[1]))
    seen = {}
    unique = []
    for file, path in entries:
        if path in seen:
            if seen[path] != file:
                fail("%s: %s and %s both install as %s" % (ctx.label, seen[path].short_path, file.short_path, path))
            continue
        seen[path] = file
        unique.append((file, path))
    return unique

def install_manifest(name, manifest, default, staging, kinds, symlink_targets = None):
    """The manifest of a Windows host's install, which install_files.py reads.

    Args:
      name: the install's name, for the program's messages.
      manifest: the manifest's own runfiles path; the program finds the
        runfiles tree by it.
      default: the directory the install lays its files into unless it is
        given another, relative to the checkout.
      staging: the directory of the runfiles tree that holds each entry
        under its index.
      kinds: the entries in order, each a (kind, path) pair: `file`,
        `directory` or `symlink`, and the path under the build directory.
      symlink_targets: the runfiles path of the file with the symlink
        entries' targets, when there is one.

    Returns:
      the file's content: JSON.
    """
    content = {
        "name": name,
        "manifest": manifest,
        "default": default,
        "staging": staging,
        "entries": [[kind, path] for kind, path in kinds],
    }
    if symlink_targets:
        content["symlink_targets"] = symlink_targets
    return json.encode_indent(content, indent = "  ") + "\n"

def install_batch_file(executable, workspace, python, program, manifest):
    """The batch file that is a Windows host's install.

    One command and its exit code: the interpreter, the program and the
    manifest, each by its path in the batch file's own runfiles tree
    (`%~dp0` is the directory of the batch file, with its last backslash),
    then the arguments `bazel run` hands on.

    Args:
      executable: the batch file's name.
      workspace: the workspace's name, the directory of the runfiles tree
        that the paths are relative to.
      python: the interpreter's runfiles path.
      program: install_files.py's runfiles path.
      manifest: the manifest's runfiles path.

    Returns:
      the file's content, with the line ends cmd.exe expects.
    """
    words = []
    for path in [python, program, manifest]:
        word = executable + ".runfiles\\" + workspace + "\\" + batch_path(path)
        if "\"" in word or "%" in word:
            fail("a word of a Windows install's batch file can hold neither a quote nor a percent sign: %r" % word)
        words.append("\"%~dp0" + word + "\"")
    return "@echo off\r\n%s -B %s %s %%*\r\nexit /b %%ERRORLEVEL%%\r\n" % (words[0], words[1], words[2])

def _install_impl(ctx):
    unique = install_entries(ctx, ctx.attr.contents, ctx.attr.files, ctx.attr.trees, ctx.attr.archives)
    staging = ctx.label.name + ".files"
    targets_file = "%s/symlink_targets" % staging
    if ctx.attr.windows_host:
        return _windows_install(ctx, unique, staging, targets_file)

    lines = [
        "#!/bin/sh",
        "set -e",
        'root="${BUILD_WORKSPACE_DIRECTORY:?%s runs under bazel run}"' % ctx.label.name,
        'dest="${1:-%s/out/%s}"' % (ENGINE_SRC, ctx.attr.directory or build_directory_variant(ctx)),
        'case "$dest" in /*) ;; *) dest="$root/$dest" ;; esac',
    ]

    # What was there goes first, before any directory is made: an earlier
    # install's files, or GN's -- GN's copies are hard links of their
    # sources, and a copy onto a hard link of its own source is refused as
    # "the same file". A directory artifact replaces its whole destination
    # directory, which may also hold other entries' files (sky_engine's
    # `gen/dart-pkg`), so the removals precede every mkdir and copy.
    for file, path in unique:
        if file.is_directory or file.is_symlink:
            lines.append('rm -rf "$dest/%s"' % path)
        else:
            lines.append('rm -f "$dest/%s"' % path)
    directories = {paths.dirname(path) if not file.is_directory else path: None for file, path in unique}
    for directory in sorted(directories.keys()):
        lines.append('mkdir -p "$dest/%s"' % directory if directory else 'mkdir -p "$dest"')

    # The script copies each file from the runfiles tree, where it is
    # symlinked under a staging directory by its index in the list rather
    # than at its own short path: files of one short path from several
    # configurations -- CanvasKit's canvaskit.wasm under its three
    # platforms -- would collide at the one short path (the runfiles tree
    # has no configuration in its paths), and the install would copy the
    # last of them to all three destinations. An index rather than the
    # destination path, because a directory artifact's destination may
    # hold other entries' files (sky_engine's gen/dart-pkg), and runfiles
    # entries under a symlinked directory are dropped as obscured.
    for index, (file, path) in enumerate(unique):
        source = "%s/%d" % (staging, index)
        if file.is_directory:
            # A directory artifact: its contents under the path. Bazel's
            # output directories are read-only, and a copy keeps the mode;
            # the next install must be able to replace what is inside, as
            # it can in GN's build directory. The directories are made
            # writable at once, so that an install cut short here can still
            # be removed by the next; the files get their modes below.
            lines.append('cp -r "%s/." "$dest/%s"' % (source, path))
            lines.append('find "$dest/%s" -type d -exec chmod u+w {} +' % path)
        elif file.is_symlink:
            # A symlink output (a framework bundle's `Versions/Current ->
            # A`, framework.bzl): the link itself, with its relative target,
            # as GN's build directory has it. The target comes from the
            # targets file (below), by the entry's index.
            lines.append(
                'link="$(awk -F "\t" -v i=%d \'$1 == i { print $2 }\' "%s")"; ln -s "$link" "$dest/%s"' %
                (index, targets_file, path),
            )
        else:
            # -f besides the removal above, for a destination the shell
            # cannot remove but can replace.
            lines.append('cp -f "%s" "$dest/%s"' % (source, path))

    # The modes GN's build directory has (modes.py): 0755 for a program,
    # 0644 for the rest -- writable, then, either way. A copy of one of
    # Bazel's outputs is 0555 whatever it holds, and a copy of a file that
    # Bazel fetched from CIPD is the owner's alone.
    lines.append('"%s" -B "%s" "$dest" <<\'INSTALLED\'' % (ctx.executable._python.short_path, ctx.file._modes.short_path))
    lines.extend([path for file, path in unique if not file.is_symlink])
    lines.append("INSTALLED")
    lines.append('echo "%d files into $dest"' % len(unique))
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(script, "\n".join(lines) + "\n", is_executable = True)
    return [DefaultInfo(
        executable = script,
        runfiles = ctx.runfiles(
            files = [ctx.file._modes, ctx.executable._python],
            transitive_files = ctx.attr._python_runtime[DefaultInfo].files,
            symlinks = _staged(ctx, unique, staging, targets_file),
        ),
    )]

def _windows_install(ctx, unique, staging, targets_file):
    """A Windows host's install: the batch file, the manifest and the runfiles they name.

    Args:
      ctx: the rule context.
      unique: the install's (file, path) pairs.
      staging: the staging directory's runfiles path.
      targets_file: the runfiles path of the symlink entries' targets file.

    Returns:
      the rule's providers.
    """
    executable = ctx.actions.declare_file(ctx.label.name + ".bat")
    manifest = ctx.actions.declare_file(ctx.label.name + ".install.json")
    kinds = [
        ("directory" if file.is_directory else "symlink" if file.is_symlink else "file", path)
        for file, path in unique
    ]
    ctx.actions.write(manifest, install_manifest(
        name = ctx.label.name,
        manifest = manifest.short_path,
        default = "%s/out/%s" % (ENGINE_SRC, ctx.attr.directory or build_directory_variant(ctx)),
        staging = staging,
        kinds = kinds,
        symlink_targets = targets_file if [kind for kind, _ in kinds if kind == "symlink"] else None,
    ))
    ctx.actions.write(
        executable,
        install_batch_file(
            executable = executable.basename,
            workspace = ctx.workspace_name,
            python = ctx.executable._python.short_path,
            program = ctx.file._installer.short_path,
            manifest = manifest.short_path,
        ),
        is_executable = True,
    )
    return [DefaultInfo(
        executable = executable,
        runfiles = ctx.runfiles(
            files = [ctx.file._installer, ctx.file._modes, ctx.executable._python, manifest],
            transitive_files = ctx.attr._python_runtime[DefaultInfo].files,
            symlinks = _staged(ctx, unique, staging, targets_file),
        ),
    )]

def _staged(ctx, unique, staging, targets_file):
    """The runfiles symlinks of an install: each entry under its index in the staging directory.

    The symlink outputs stay out of the runfiles. The runfiles manifest's
    writer reads such an output's target from the file system when it
    writes the manifest, before any action has run, so a symlink output
    that is not on disk yet -- a disk-cache hit in a fresh output base,
    which a build without the bytes (--remote_download_toplevel, the
    default) leaves unmaterialized -- fails the install with
    FileNotFoundException (the Mac's host_debug_unopt_arm64 install,
    11-04: FlutterMacOS.framework/Versions/Current). Instead a spawn that
    takes the symlinks as inputs -- a spawn's inputs are fetched -- reads
    their targets into a file, by the entries' indices, which the
    runfiles carry as a plain file and the install reads back.

    Args:
      ctx: the rule context.
      unique: the install's (file, path) pairs.
      staging: the staging directory's runfiles path.
      targets_file: the runfiles path of the symlink entries' targets file.

    Returns:
      the runfiles symlinks: runfiles path to file.
    """
    symlinks = [(index, file) for index, (file, _) in enumerate(unique) if file.is_symlink]
    runfiles_symlinks = {"%s/%d" % (staging, index): file for index, (file, _) in enumerate(unique) if not file.is_symlink}
    if symlinks:
        targets = ctx.actions.declare_file(ctx.label.name + ".symlink_targets")
        arguments = ctx.actions.args()
        arguments.add(targets)
        for index, file in symlinks:
            arguments.add(str(index))
            arguments.add(file)
        ctx.actions.run_shell(
            inputs = [file for _, file in symlinks],
            outputs = [targets],
            command = 'out="$1"; shift; : > "$out"; while [ $# -gt 0 ]; do printf "%s\\t%s\\n" "$1" "$(readlink "$2")" >> "$out"; shift 2; done',
            arguments = [arguments],
            mnemonic = "InstallSymlinkTargets",
            progress_message = "Reading the symlink outputs of %{label}",
        )
        runfiles_symlinks[targets_file] = targets
    return runfiles_symlinks

# The attributes naming an install's files, shared with local_engine.bzl.
INSTALL_CONTENT_ATTRS = {
    "contents": attr.label_list(
        aspects = [build_directory_aspect],
        doc = "Targets whose dependency closure places its files itself (BuildDirectoryInfo).",
    ),
    "files": attr.label_keyed_string_dict(
        allow_files = True,
        aspects = [build_directory_aspect],
        doc = "Targets mapped to the directory under the build directory that holds their " +
              "files by base name (``, `gen`, `flutter_patched_sdk`); an executable or shared library " +
              "stripped, with the binary as linked under exe.unstripped/ or lib.unstripped/ there.",
    ),
    "trees": attr.label_list(
        providers = [ZipTreeInfo],
        doc = "zip_tree targets whose files go at their paths under the tree's destination.",
    ),
    "archives": attr.label_list(
        allow_files = [".zip"],
        doc = "zip_bundle targets whose archives go under zip_archives/.",
    ),
}

_install = rule(
    implementation = _install_impl,
    executable = True,
    attrs = INSTALL_CONTENT_ATTRS | {
        "directory": attr.string(
            doc = "The build directory under engine/src/out to install into (GN's --target-dir, " +
                  "`ci/host_debug`), instead of the configuration's variant name.",
        ),
        "build_directory_name": attr.string(
            mandatory = True,
            doc = "GN's name for the build directory of this configuration, up to the mode and the iOS simulator's `_sim` " +
                  "(host_debug, host_release, wasm_release, ios_debug_sim, ...).",
        ),
        "build_directory_cpu": attr.string(
            doc = "The CPU suffix of GN's name for the build directory, after _unopt (`_arm64`, or nothing).",
        ),
        "optimized": attr.bool(
            doc = "Whether this is an optimized build; GN's name carries _unopt otherwise.",
        ),
        "windows_host": attr.bool(
            doc = "Whether the install runs on a Windows host: it is then a batch file that starts " +
                  "install_files.py, not a shell script (the macro sets it from the host).",
        ),
        "_installer": attr.label(
            default = "//build_defs/dist:install_files.py",
            allow_single_file = True,
            doc = "What a Windows host's install runs in the script's place.",
        ),
        "_modes": attr.label(
            default = "//build_defs/dist:modes.py",
            allow_single_file = True,
            doc = "The pass over the installed files' modes, which the script runs.",
        ),
        "_python": attr.label(
            default = "@cpython3//:bin/python3",
            allow_single_file = True,
            executable = True,
            cfg = "exec",
            doc = "The checkout's Python, the host's, for that pass.",
        ),
        "_python_runtime": attr.label(default = "@cpython3//:runtime"),
    },
)

def install(name, contents = [], files = {}, trees = [], archives = [], directory = None, **kwargs):
    """A `bazel run` target copying a build's files into engine/src/out/<variant>/ (or a named directory).

    Args:
      name: the target's name.
      contents: targets whose dependency closure places its files itself.
      files: targets mapped to the directory under the build directory that holds their files.
      trees: zip_tree targets.
      archives: zip_bundle targets.
      directory: the build directory under engine/src/out (GN's --target-dir), when not the
        configuration's variant name.
      **kwargs: the rule's other arguments (visibility, tags).
    """

    # The form of the install is the host's, whatever the build's target: a
    # Windows machine's Android build is installed by a batch file too.
    windows_host = kwargs.pop("windows_host", select({
        "//engine/src/flutter/build/bazel:host_os_is_win": True,
        "//conditions:default": False,
    }))
    _install(
        name = name,
        contents = contents,
        files = files,
        trees = trees,
        archives = archives,
        directory = directory,
        windows_host = windows_host,
        **(build_directory_attrs() | kwargs)
    )
