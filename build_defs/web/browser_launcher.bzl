# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A browser the tests drive, with its system libraries from the build rather than the host.

The pinned browsers (@chrome, @firefox: build_defs/repositories/browsers.bzl)
ship their own libraries but load the platform's from the system: GTK, NSS,
X11, ALSA, D-Bus and the rest (`objdump -p chrome | grep NEEDED`; Firefox
fontconfig and FreeType too, of which Chrome links copies of its own), which
a test took from whatever the host had. The engine's build
sysroot (@sysroot_linux_x64, Chromium's Debian bullseye tarball) names
every one of them but cannot supply them: its shared objects are stubs,
the code stripped out, for linking only. So the build fetches the same
Debian packages whole, at the build sysroot's versions, pinned by sha256
(@sysroot_linux_x64_runtime: build_defs/repositories/debian_runtime.bzl and
its lock file), and browser_launcher writes a script in the browser's name
that puts that tree's library directories first on `LD_LIBRARY_PATH` and
execs the browser, so that the libraries come from the build. The C
library itself stays the host's: libc6 is not among the packages, as the
host's dynamic loader must match its own libc, and a library built against
glibc 2.31 runs on any newer one; nor is the compiler runtime (libgcc-s1).
Which libraries, is the label flag `//build_defs/web:browser_libraries`, a
`browser_libraries` target: the runtime sysroot's by default -- its two
library directories, and the variables that point Mesa at its drivers
(`LIBGL_DRIVERS_PATH`: Firefox's WebGL is Mesa's llvmpipe on Xvfb, loaded
by absolute path otherwise) and GLVND at its EGL vendor
(`__EGL_VENDOR_LIBRARY_DIRS`) --
`--//build_defs/web:browser_libraries=//build_defs/web:host_libraries` for
the host's (the script then sets nothing).

The fonts come from the build too: the runtime sysroot carries Debian's
DejaVu and Liberation (`fonts-dejavu-core`, `fonts-liberation`: the
metric-compatible stand-ins for Arial, Times and Courier) and fontconfig's
own rules (`fontconfig-config`'s `conf.d`: the metric aliases that answer
a request for Arial with Liberation Sans, the generic families), and the
script writes a `fonts.conf` naming that font directory alone and
including those rules, with a cache directory of the test's own, as
`FONTCONFIG_FILE` -- so a rendering depends on no font of the host (the
web engine's WebParagraph tests measure Arial, and get the same metrics
everywhere), and fontconfig -- the sysroot's in Firefox, Chrome's own copy
in Chrome, which reads the same file -- scans a dozen files rather than
the host's hundreds (the sysroot's cannot read the host's caches, a newer
format, and rebuilt one per test). The tests' own fonts (the web engine's
FontManifest, its fallback fonts) are the engine's, loaded by the page,
and unaffected.

The X display comes from the build as well: felt starts `Xvfb` by name
for Firefox when there is no DISPLAY (headless Firefox initializes WebGL
only on a display), so the runtime sysroot carries bullseye's Xvfb,
xkb-data and x11-xkb-utils, and `display_launcher` writes a script named
`Xvfb` for the test's PATH that runs it on the sysroot's libraries, with
the server's built-in fonts and the sysroot's keyboard data (`-fp
built-ins -xkbdir`). The keymap compiler is the sysroot's too, by two
steps. The server runs `xkbcomp` from the directory compiled into it,
/usr/bin, and does not start without one ("Failed to activate virtual core
keyboard": a machine without X's utilities, a remote worker); so the
script preloads a small object into the server (xkb_bin_directory.c) that
sets the variable it keeps that directory in, XkbBinDirectory, which the
server exports, to a directory of this target's. And xkbcomp looks a
keymap's parts up in the directory compiled into *it*, /usr/share/X11/xkb
-- the host's data, where the host has any -- and only changes into the
one `-xkbdir` names; so the `xkbcomp` of that directory is a script that
runs the sysroot's xkbcomp with the sysroot's data as its include
directory (`-I`), after a bare `-I` that drops the compiled-in one. Under
the host's libraries the script hands over to the host's Xvfb, the next on
PATH.

Two things stay the host's regardless: the dynamic loader and libc, as
said, and the configuration the sysroot's libraries read where they look
for it by absolute path (GTK's settings), as the host's own would.

    browser_launcher(
        name = "chrome",
        browser = "@chrome//:executable",
        browser_files = ["@chrome"],
    )
    display_launcher(name = "Xvfb")
    web_ui_test(..., browser = ":chrome", tools = [":Xvfb"])

The target's one file is the script, at `<name>/<browser's basename>`; its
runfiles carry the browser's directory and the libraries. Firefox reads an
enterprise policies file beside its executable (felt writes one, disabling
updates, after resolving the executable's symbolic links -- which the
script's resolve to the script's own directory), so `policies` writes that
file beside the script.
"""

BrowserLibrariesInfo = provider(
    doc = "Where a browser's system libraries and fonts come from: the directories for LD_LIBRARY_PATH, the variables that point its loaders at the rest, the font directories, the X server.",
    fields = {
        "directories": "The library directories (Files), in LD_LIBRARY_PATH order; empty for the host's.",
        "environment": "Variable name to the File (a directory) it names: Mesa's LIBGL_DRIVERS_PATH, GLVND's __EGL_VENDOR_LIBRARY_DIRS.",
        "fonts": "The font directories (Files) fontconfig is confined to; empty for the host's fonts.",
        "font_configuration": "fontconfig's conf.d (a File, a directory) the launcher's fonts.conf includes, or None.",
        "xvfb": "The X server (a File, Xvfb) a display_launcher runs on these libraries, or None for the host's.",
        "xkb": "That server's keyboard data (a File, xkb-data's directory), or None.",
        "xkbcomp": "The keymap compiler that server runs (a File, x11-xkb-utils' xkbcomp), or None.",
        "xkb_bin_directory_preload": "The object preloaded into that server to name xkbcomp's directory to it (a File), or None.",
    },
)

def _one_directory(ctx, attribute, target):
    files = target[DefaultInfo].files.to_list()
    if len(files) != 1:
        fail("%s: %s: %s should be one directory" % (ctx.label, attribute, target.label))
    return files[0]

def _browser_libraries_impl(ctx):
    environment = {}
    for target, variable in ctx.attr.environment.items():
        environment[variable] = _one_directory(ctx, "environment", target)
    font_configuration = None
    if ctx.attr.font_configuration:
        font_configuration = _one_directory(ctx, "font_configuration", ctx.attr.font_configuration)
    xkb = None
    if ctx.attr.xkb:
        xkb = _one_directory(ctx, "xkb", ctx.attr.xkb)
    if bool(ctx.file.xvfb) != bool(xkb):
        fail("%s: xvfb and xkb go together" % ctx.label)
    if bool(ctx.file.xkbcomp) != bool(ctx.file.xkb_bin_directory_preload) or (ctx.file.xkbcomp and not ctx.file.xvfb):
        fail("%s: xkbcomp and xkb_bin_directory_preload go together, with xvfb" % ctx.label)
    return [
        BrowserLibrariesInfo(
            directories = ctx.files.directories,
            environment = environment,
            fonts = ctx.files.fonts,
            font_configuration = font_configuration,
            xvfb = ctx.file.xvfb,
            xkb = xkb,
            xkbcomp = ctx.file.xkbcomp,
            xkb_bin_directory_preload = ctx.file.xkb_bin_directory_preload,
        ),
        DefaultInfo(files = depset(
            ctx.files.directories + environment.values() + ctx.files.fonts +
            ([font_configuration] if font_configuration else []) +
            ([ctx.file.xvfb, xkb] if xkb else []) +
            ([ctx.file.xkbcomp, ctx.file.xkb_bin_directory_preload] if ctx.file.xkbcomp else []),
        )),
    ]

browser_libraries = rule(
    implementation = _browser_libraries_impl,
    doc = "A browser's system libraries and fonts: the runtime sysroot's directories, or nothing for the host's.",
    attrs = {
        "directories": attr.label_list(allow_files = True, doc = "The directories for LD_LIBRARY_PATH, in order."),
        "environment": attr.label_keyed_string_dict(
            allow_files = True,
            doc = "A directory to the variable that names it to a loader (Mesa's drivers: LIBGL_DRIVERS_PATH; GLVND's EGL vendors: __EGL_VENDOR_LIBRARY_DIRS).",
        ),
        "fonts": attr.label_list(
            allow_files = True,
            doc = "The font directories: the launcher writes a fonts.conf confining fontconfig to them, with a cache " +
                  "directory of the test's own (FONTCONFIG_FILE); nothing leaves the host's fonts and configuration.",
        ),
        "font_configuration": attr.label(
            allow_files = True,
            doc = "fontconfig's conf.d to include in that fonts.conf (the metric aliases that answer Arial with " +
                  "Liberation Sans, the generic families, ...): the sysroot's fontconfig-config.",
        ),
        "xvfb": attr.label(
            allow_single_file = True,
            doc = "The X server a display_launcher runs on these libraries (the sysroot's Xvfb); nothing leaves the host's.",
        ),
        "xkb": attr.label(
            allow_files = True,
            doc = "Its keyboard data, one directory (the sysroot's usr/share/X11/xkb): Xvfb's -xkbdir.",
        ),
        "xkbcomp": attr.label(
            allow_single_file = True,
            doc = "The keymap compiler it runs (the sysroot's xkbcomp); nothing leaves the host's, at the path built " +
                  "into the server (/usr/bin).",
        ),
        "xkb_bin_directory_preload": attr.label(
            allow_single_file = True,
            doc = "The object that names xkbcomp's directory to the server (//build_defs/web:libxkb_bin_directory.so), " +
                  "preloaded into it by display_launcher's script.",
        ),
    },
)

def _library_exports(libraries, fonts = True):
    """The script lines that put the libraries first: LD_LIBRARY_PATH, the loaders' variables, fontconfig's file."""
    exports = []
    if libraries.directories:
        exports.append("export LD_LIBRARY_PATH=\"%s${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}\"" % ":".join([
            "$root/" + f.short_path
            for f in libraries.directories
        ]))
    for variable in sorted(libraries.environment.keys()):
        exports.append("export %s=\"$root/%s\"" % (variable, libraries.environment[variable].short_path))
    if fonts and libraries.fonts:
        # fontconfig confined to the sysroot's fonts: a fonts.conf written where
        # the test may write (fontconfig wants absolute paths), with its cache
        # beside it -- a small cache over a few fonts rather than the host's
        # font set re-scanned by every test (the sysroot's fontconfig cannot
        # read the host's caches, a newer format).
        exports.append("\n".join([
            "fontconfig=\"${TEST_TMPDIR:-$(mktemp -d)}/fontconfig\"",
            "mkdir -p \"$fontconfig/cache\"",
            "cat > \"$fontconfig/fonts.conf\" <<FONTS_CONF",
            "<?xml version=\"1.0\"?>",
            "<!DOCTYPE fontconfig SYSTEM \"fonts.dtd\">",
            "<fontconfig>",
        ] + [
            "  <dir>$root/%s</dir>" % f.short_path
            for f in libraries.fonts
        ] + ([
            "  <include ignore_missing=\"yes\">$root/%s</include>" % libraries.font_configuration.short_path,
        ] if libraries.font_configuration else []) + [
            "  <cachedir>$fontconfig/cache</cachedir>",
            "</fontconfig>",
            "FONTS_CONF",
            "export FONTCONFIG_FILE=\"$fontconfig/fonts.conf\"",
        ]))
    return exports

def _package_path(ctx):
    """The script's directory under the runfiles root: <package>/<name>."""
    return "%s/%s" % (ctx.label.package, ctx.label.name) if ctx.label.package else ctx.label.name

# The script lines that find the runfiles root (`root`): the tree beside the
# script under `bazel run`, else the one the script's own package path
# leads up from (a test's runfiles, where felt and the tool run it by the
# path the test exports). `here` is the script's directory.
_RUNFILES_ROOT = """if [ -d "$0.runfiles/_main" ]; then root="$(cd "$0.runfiles/_main" && pwd)"; else root="${{here%/{package_path}}}"; fi
"""

# The script lines that add a browser's arguments for a small /dev/shm
# (small_shm_arguments): under 1 GiB, in df's kilobytes. A machine without
# the directory (a Mac) adds nothing.
_SMALL_SHM = """shm="$(df -Pk /dev/shm 2>/dev/null | awk 'NR == 2 {{print $2}}')"
if [ -n "$shm" ] && [ "$shm" -lt 1048576 ]; then set -- {arguments} "$@"; fi
"""

def _browser_launcher_impl(ctx):
    browser = ctx.file.browser
    libraries = ctx.attr.libraries[BrowserLibrariesInfo]
    script = ctx.actions.declare_file("%s/%s" % (ctx.label.name, browser.basename))
    outputs = [script]
    runfiles_files = [browser] + ctx.files.browser_files + libraries.directories + libraries.environment.values() + libraries.fonts + \
                     ([libraries.font_configuration] if libraries.font_configuration else [])
    if ctx.attr.policies:
        policies = ctx.actions.declare_file("%s/distribution/policies.json" % ctx.label.name)
        ctx.actions.write(policies, ctx.attr.policies)
        runfiles_files.append(policies)

    # The script finds the runfiles root from its own place in it: felt and
    # the tool run it by the path the test exports,
    # <root>/<package>/<name>/<basename>; under `bazel run` the tree sits
    # beside the script instead (<script>.runfiles/_main). The browser is
    # exec'd by its real path: a Mac's Chrome reaches its helpers and
    # frameworks through the app bundle, and the seatbelt sandbox refuses
    # them when the bundle is entered through runfiles' symbolic links;
    # on Linux the real directory holds the same files the
    # symlinks do.
    ctx.actions.write(script, """#!/bin/bash
# {label}: {browser}, its system libraries from {libraries}.
here="$(cd "$(dirname "$0")" && pwd)"
{root}browser="$root/{browser}"
browser="$(readlink -f "$browser" 2>/dev/null || echo "$browser")"
{shm}{exports}exec "$browser" "$@"
""".format(
        root = _RUNFILES_ROOT.format(package_path = _package_path(ctx)),
        label = ctx.label,
        browser = browser.short_path,
        shm = _SMALL_SHM.format(arguments = " ".join(["'%s'" % a for a in ctx.attr.small_shm_arguments])) if ctx.attr.small_shm_arguments else "",
        libraries = "the host" if not libraries.directories else ", ".join([f.short_path for f in libraries.directories]),
        exports = "".join([line + "\n" for line in _library_exports(libraries)]),
    ), is_executable = True)
    return [DefaultInfo(
        files = depset(outputs),
        executable = script,
        runfiles = ctx.runfiles(files = runfiles_files),
    )]

browser_launcher = rule(
    implementation = _browser_launcher_impl,
    doc = "A script in a browser's name that execs it with the build's libraries on LD_LIBRARY_PATH.",
    attrs = {
        "browser": attr.label(allow_single_file = True, mandatory = True, doc = "The browser's executable."),
        "browser_files": attr.label_list(allow_files = True, doc = "The browser's directory, whole."),
        "libraries": attr.label(
            default = "//build_defs/web:browser_libraries_for_os",
            providers = [BrowserLibrariesInfo],
            doc = "The libraries (a browser_libraries: on Linux the label flag's -- the runtime sysroot's by default, or the host's, nothing -- and the host's on a Mac).",
        ),
        "policies": attr.string(
            doc = "Firefox's enterprise policies (distribution/policies.json beside the script), as felt writes them.",
        ),
        "small_shm_arguments": attr.string_list(
            doc = "Arguments the script puts before the browser's own when /dev/shm holds less than 1 GiB: a container's " +
                  "default is 64 MB (an RBE worker's is), which Chrome's shared memory outgrows in the image tests -- the " +
                  "tab dies and the rest of the file does not complete. Chrome's --disable-dev-shm-usage moves it to /tmp.",
        ),
    },
    executable = True,
)

# The keymap compiler as the build's X server finds it (display_launcher).
# The server gives xkbcomp its keyboard data directory as -R, which xkbcomp
# only changes into: the keymap's parts are looked up in the directory
# compiled into xkbcomp, /usr/share/X11/xkb -- the host's, where it has one.
# -I names the sysroot's instead, and -I without a directory before it drops
# the compiled-in one.
_XKBCOMP = """#!/bin/sh
# {label}: xkbcomp for the build's X server, the sysroot's over the sysroot's keyboard data.
exec "$XVFB_XKBCOMP" -I "-I$XVFB_XKB_DIRECTORY" "$@"
"""

def _display_launcher_impl(ctx):
    libraries = ctx.attr.libraries[BrowserLibrariesInfo]
    script = ctx.actions.declare_file("%s/Xvfb" % ctx.label.name)
    if libraries.xvfb:
        # The sysroot's Xvfb: its fonts the server's built-in ones (no
        # xfonts-base, which the server would want indexed), its keyboard
        # data the sysroot's.
        exports = _library_exports(libraries, fonts = False)
        runfiles_files = [libraries.xvfb, libraries.xkb] + libraries.directories + libraries.environment.values()
        if libraries.xkbcomp:
            # The keymap compiler the sysroot's too. The server runs
            # `xkbcomp` from the directory in its XkbBinDirectory, which the
            # preloaded object sets from XVFB_XKB_BIN_DIRECTORY
            # (xkb_bin_directory.c): a directory of this target's, whose
            # xkbcomp is a script that runs the sysroot's over the sysroot's
            # keyboard data alone.
            xkbcomp = ctx.actions.declare_file("%s/xkb_bin/xkbcomp" % ctx.label.name)
            ctx.actions.write(xkbcomp, _XKBCOMP.format(label = ctx.label), is_executable = True)
            exports.append("export XVFB_XKBCOMP=\"$root/%s\"" % libraries.xkbcomp.short_path)
            exports.append("export XVFB_XKB_DIRECTORY=\"$root/%s\"" % libraries.xkb.short_path)
            exports.append("export XVFB_XKB_BIN_DIRECTORY=\"$here/xkb_bin\"")
            exports.append("export LD_PRELOAD=\"$root/%s${LD_PRELOAD:+:$LD_PRELOAD}\"" % libraries.xkb_bin_directory_preload.short_path)
            runfiles_files += [libraries.xkbcomp, libraries.xkb_bin_directory_preload, xkbcomp]
        body = "{exports}exec \"$root/{xvfb}\" -fp built-ins -xkbdir \"$root/{xkb}\" \"$@\"\n".format(
            exports = "".join([line + "\n" for line in exports]),
            xvfb = libraries.xvfb.short_path,
            xkb = libraries.xkb.short_path,
        )
    else:
        # The host's: the next Xvfb on PATH after this script's directory.
        body = "\n".join([
            "path=\"\"",
            "IFS=: read -ra directories <<< \"$PATH\"",
            "for directory in \"${directories[@]}\"; do",
            "  [ \"$directory\" = \"$here\" ] || path=\"${path:+$path:}$directory\"",
            "done",
            "PATH=\"$path\" exec Xvfb \"$@\"",
            "",
        ])
        runfiles_files = []
    ctx.actions.write(script, """#!/bin/bash
# {label}: Xvfb, {source}.
here="$(cd "$(dirname "$0")" && pwd)"
{root}{body}""".format(
        root = _RUNFILES_ROOT.format(package_path = _package_path(ctx)),
        label = ctx.label,
        source = "the sysroot's" if libraries.xvfb else "the host's",
        body = body,
    ), is_executable = True)
    return [DefaultInfo(
        files = depset([script]),
        executable = script,
        runfiles = ctx.runfiles(files = runfiles_files),
    )]

display_launcher = rule(
    implementation = _display_launcher_impl,
    doc = "A script named Xvfb, for the PATH of a test whose browser wants a display (felt starts Xvfb for Firefox): " +
          "the build's X server on the build's libraries, or the host's under the host's libraries.",
    attrs = {
        "libraries": attr.label(
            default = "//build_defs/web:browser_libraries_for_os",
            providers = [BrowserLibrariesInfo],
            doc = "The libraries, and the X server among them (a browser_libraries, through the label flag).",
        ),
    },
    executable = True,
)
