# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""`complete_static_library`: a GN `complete_static_lib`, as what links it sees it.

GN writes a `static_library` with `complete_static_lib` as one archive of
every object in its dependency closure, the objects of the source_sets it
reaches among them, and a target that depends on it links that archive like
any other: the linker takes the members something names. The same closure
through cc_library is another link. The converter marks a source_set
`alwayslink` -- every object of one is on the link line of what depends on
it, which is GN's rule for a source_set linked directly -- so a binary
would hold every object of the closure, named or not, and with them the
static initializers of objects that GN's binary does not have
(SwiftShader's driver in flutter_tester: two of LLVM's on arm64).

This rule gives its dependents what GN's archive gives them. The objects
of the closure's `alwayslink` libraries become one archive of the rule's
own, lib<name>.a, which is not `alwayslink`; the closure's other libraries
(GN's static_library targets, whose objects a complete library holds too
and a linker picks from either way) pass through as they are, and so do
the link flags and what the dependencies give a compile. A library that
lists no objects (one that came as an archive) stays as it is.
"""

load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

def _complete_static_library_impl(ctx):
    cc_toolchain = find_cc_toolchain(ctx)
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    merged = cc_common.merge_cc_infos(cc_infos = [dep[CcInfo] for dep in ctx.attr.deps])
    objects = []
    pic_objects = []
    kinds = {}
    linker_inputs = []
    for linker_input in merged.linking_context.linker_inputs.to_list():
        libraries = []
        for library in linker_input.libraries:
            if library.alwayslink and (library.objects or library.pic_objects):
                objects.extend(library.objects or [])
                pic_objects.extend(library.pic_objects or [])
                kinds[(bool(library.objects), bool(library.pic_objects))] = True
            else:
                libraries.append(library)
        linker_inputs.append(cc_common.create_linker_input(
            owner = linker_input.owner,
            libraries = depset(libraries),
            user_link_flags = linker_input.user_link_flags,
            additional_inputs = depset(linker_input.additional_inputs),
        ))
    if len(kinds) > 1:
        # One archive is the PIC objects' and one the others': a closure of
        # libraries with the one kind and libraries with the other would
        # leave each archive without some library's objects.
        fail("%s: the dependencies mix libraries with position-independent objects alone and without them" % ctx.label)
    archive, _ = cc_common.create_linking_context_from_compilation_outputs(
        actions = ctx.actions,
        feature_configuration = feature_configuration,
        cc_toolchain = cc_toolchain,
        compilation_outputs = cc_common.create_compilation_outputs(
            objects = depset(objects),
            pic_objects = depset(pic_objects),
        ),
        name = ctx.label.name,
        alwayslink = False,
        disallow_dynamic_library = True,
    )
    rest = cc_common.create_linking_context(
        linker_inputs = depset(linker_inputs, order = "topological"),
    )

    # The archive first: what it names is in the libraries that follow.
    linking_context = cc_common.merge_cc_infos(cc_infos = [
        CcInfo(linking_context = archive),
        CcInfo(linking_context = rest),
    ]).linking_context
    files = []
    for linker_input in archive.linker_inputs.to_list():
        for library in linker_input.libraries:
            files.extend([f for f in [library.static_library, library.pic_static_library] if f])
    return [
        DefaultInfo(files = depset(files)),
        CcInfo(compilation_context = merged.compilation_context, linking_context = linking_context),
    ]

complete_static_library = rule(
    implementation = _complete_static_library_impl,
    doc = "GN's complete_static_lib for a target that links it: the objects of the dependencies' alwayslink " +
          "libraries (GN's source_sets) as one archive a linker picks from, the rest of the closure as it is.",
    attrs = {
        "deps": attr.label_list(
            mandatory = True,
            providers = [CcInfo],
            doc = "The library's closure: GN's `deps` of the complete static library, or the cc_library the converter writes for it.",
        ),
    },
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
    provides = [CcInfo],
)
