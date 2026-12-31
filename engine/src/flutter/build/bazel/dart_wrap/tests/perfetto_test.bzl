# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of perfetto's protozero in the wrapped Dart build, by runtime mode.

Dart's VM is built on perfetto's protozero where it supports perfetto --
runtime_args.gni's dart_support_perfetto: every dart_runtime_mode but
"release", which tools/gn gives the release and the JIT release runtime
modes -- and names none of it otherwise. GN's own builds say the same of
what is linked: a host release build's flutter_tester has no object of
perfetto among its link's inputs, a host debug build's has them.

So the wrapped build makes the archive, and the VM's two libraries hand it
to a link, in the debug and the profile runtime modes and in no other. (That
the wrapped build's own GN file builds the target under the same condition
is not seen from here: GN reads that file when the build runs.)

The subjects are analysed for the host, not built: under the host's platform
of each mode. A platform carries its runtime mode as a flag of its own
(//build_defs/config:platforms.bzl), which Bazel sets again after a change of
settings; a test that changed the mode's flag alone would be analysed in the
mode of whatever platform the command line names, and a builder's
configuration names one.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//build_defs/config:configuration.bzl", "runtime_mode_platform")

# The setting by its full name: the test library reads a name of a setting
# as written in its own repository.
_RUNTIME_MODE = str(Label("//engine/src/flutter/common:runtime_mode"))

# GN's runtime modes, each with whether its VM supports perfetto.
_MODES = {
    "debug": True,
    "jit_release": False,
    "profile": True,
    "release": False,
}

_PROTOZERO = "libprotozero.a"

# The VM's own archives, which every mode's build makes.
_VM_ARCHIVES = ["libdart_aotruntime.a", "libdart_jit.a"]

def _parameters(env):
    """The wrapped build's parameters, or None with a failed assertion."""
    written = [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == "FileWrite" and [f for f in action.outputs.to_list() if f.basename.endswith(".params.json")]
    ]
    asserts.equals(env, 1, len(written), "the files of parameters the subject writes")
    if len(written) != 1 or not written[0].content:
        return None
    return json.decode(written[0].content)

def _archives_test_impl(ctx):
    env = analysistest.begin(ctx)
    params = _parameters(env)
    if params == None:
        return analysistest.end(env)
    archives = [path.rsplit("/", 1)[-1] for path in params["archives"]]
    asserts.equals(env, ctx.attr.perfetto, _PROTOZERO in archives, "protozero among the archives the wrapped build makes")
    asserts.equals(env, _VM_ARCHIVES, sorted([archive for archive in archives if archive in _VM_ARCHIVES]))
    return analysistest.end(env)

def _vm_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    # The libraries of the VM's own package that the subject hands a link:
    # the one over protozero's archive among them, or not.
    handed = [
        linker_input.owner.name
        for linker_input in target[CcInfo].linking_context.linker_inputs.to_list()
        if linker_input.owner.package == target.label.package
    ]
    asserts.equals(env, ctx.attr.perfetto, "libprotozero_archive" in handed, "protozero's archive among what the VM hands a link")
    asserts.true(env, target.label.name + "_archive" in handed, "the VM's own archive among what it hands a link")
    return analysistest.end(env)

_ATTRS = {
    "perfetto": attr.bool(doc = "Whether the runtime mode's VM supports perfetto."),
}

def _settings(mode):
    return {
        "//command_line_option:compilation_mode": "opt",
        # The host's platform of the mode, whatever platform the command
        # line names (a modeless one makes runtime_mode_platform answer with
        # the host's); and the flag as well, as a builder's configuration
        # has both: the flag is what reaches the execution configuration.
        "//command_line_option:platforms": [str(Label(runtime_mode_platform("@platforms//host:host", mode)))],
        _RUNTIME_MODE: mode,
    }

# A rule a mode, each under a name of its own: Bazel exports a rule by the
# global it is assigned to.
_debug_archives_test = analysistest.make(_archives_test_impl, attrs = _ATTRS, config_settings = _settings("debug"))
_jit_release_archives_test = analysistest.make(_archives_test_impl, attrs = _ATTRS, config_settings = _settings("jit_release"))
_profile_archives_test = analysistest.make(_archives_test_impl, attrs = _ATTRS, config_settings = _settings("profile"))
_release_archives_test = analysistest.make(_archives_test_impl, attrs = _ATTRS, config_settings = _settings("release"))
_debug_vm_test = analysistest.make(_vm_test_impl, attrs = _ATTRS, config_settings = _settings("debug"))
_jit_release_vm_test = analysistest.make(_vm_test_impl, attrs = _ATTRS, config_settings = _settings("jit_release"))
_profile_vm_test = analysistest.make(_vm_test_impl, attrs = _ATTRS, config_settings = _settings("profile"))
_release_vm_test = analysistest.make(_vm_test_impl, attrs = _ATTRS, config_settings = _settings("release"))

_ARCHIVES_TESTS = {
    "debug": _debug_archives_test,
    "jit_release": _jit_release_archives_test,
    "profile": _profile_archives_test,
    "release": _release_archives_test,
}

_VM_TESTS = {
    "debug": _debug_vm_test,
    "jit_release": _jit_release_vm_test,
    "profile": _profile_vm_test,
    "release": _release_vm_test,
}

def perfetto_test_suite(name, wrapped_build, libraries, **kwargs):
    """The suite of this file's tests.

    Args:
      name: The suite's name.
      wrapped_build: The wrapped Dart build.
      libraries: The package of the libraries over the wrapped build's archives.
      **kwargs: For every test (the hosts the tests are for).
    """
    tests = []
    for mode, perfetto in _MODES.items():
        _ARCHIVES_TESTS[mode](
            name = "%s_%s_archives" % (name, mode),
            perfetto = perfetto,
            target_under_test = wrapped_build,
            **kwargs
        )
        tests.append("%s_%s_archives" % (name, mode))
        for vm in ("libdart_aotruntime", "libdart_jit"):
            _VM_TESTS[mode](
                name = "%s_%s_%s" % (name, mode, vm),
                perfetto = perfetto,
                target_under_test = "%s:%s" % (libraries, vm),
                **kwargs
            )
            tests.append("%s_%s_%s" % (name, mode, vm))
    native.test_suite(name = name, tests = tests)
