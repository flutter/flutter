# The Dart SDK as a wrapped GN build; the GPU test backends, which were one

## Wrapped GN builds: the Dart SDK

The Dart SDK (VM, `gen_snapshot`, the frontend server, ...) is not converted
to Bazel rules; the engine's GN build of it runs as one Bazel action, the
`gn_build` rule (`build_defs/gn/gn_build.bzl`). The action builds a GN
source root out of
symlinks to its declared inputs -- one link per file, so the GN build sees
nothing else whether or not it is sandboxed -- runs `gn gen` with
`--root-target` on `dart_wrap/BUILD.gn` (which loads only the Dart targets
and their dependencies: 129 GN files instead of the engine's thousands) and
`ninja`, then copies out the executables and snapshots and archives the
libraries. For each exported library the archive holds the object files of
the GN target's dependency closure, stopping at the other exported targets
and at `archive_boundaries` (ICU, which `@icu` provides); the `cc_library`
facades in `dart_wrap/BUILD.bazel` mirror those dependencies, and the action
fails if two archives would contain the same object. Each facade links its
archive whole (a `cc_import` with `alwayslink`): the archives hold the
objects of GN source sets, every one of which GN links into the binary that
depends on them, and the VM relies on it (a `DEFINE_FLAG` registers its flag
from a static initializer, in files that in some modes hold nothing else);
no object being in two archives, none is linked twice. In a build with LTO
(`toolchains.md`) the wrapped build has it too -- `enable_lto` and
`use_thin_lto` follow the build's two settings, as `tools/gn` writes them
-- so the archives hold LLVM bitcode there, from the same clang as the
engine's objects and archived by its `llvm-ar`, and `gen_snapshot` and the
wrapped build's other executables are GN's LTO links.

The inputs are the trees GN reads, declared as filegroups: `build_tree` in
the overlays (`@dart`, `@icu`, `@zlib`, `@boringssl`, libc++ and the sysroot)
and `gn_files` in the main repository (`//engine/src/build`,
`//engine/src/flutter/build`, ...). They were measured on the build graph
(GN's inputs, clang's `-MMD` output, the Dart compilers' depfiles, `ninja -t
inputs`) and written with some slack -- except for the secondary source
tree, of which only the directories the wrapped build loads are inputs
(`gn gen --root-target` reads ten files under `flutter/build`; the rest of
`flutter/build/secondary` is BUILD.gn files for the engine's own
dependencies, and listing them made every edit to one of them rebuild the
Dart SDK from scratch). A Dart roll that reads from a new area fails the
sandboxed build with a missing file, and the fix is a glob. The whole-tree
globs exclude `__pycache__`: a GN build in the same checkout writes bytecode
caches beside the Python scripts it runs (SPIRV-Tools' table generators, for
one), and each new cache file would otherwise rebuild the wrap that reads the
tree -- thirteen minutes for the GPU backends. The tools come
from the same places as for the rest of the build: `@gn`, `@ninja`, the
host's clang (`@host_platform`'s `HOST_CLANG`: `@clang_linux_x64`,
`@clang_mac_arm64`, ...), the Linux sysroots for the Linux and Android
targets, and `@cpython3` as the `--script-executable` (what `.gn` names
too), in `.gn`'s own form -- `//` and the interpreter's place in the root.
GN makes of that the path from the build directory, the same string on
every host; a path relative to the build directory, given on the command
line, is one that a Windows GN looks for in its own working directory and
does not find. GN's `host_os` and `host_cpu` are the host's
(`HOST_OS`, `HOST_CPU`), and the host's tools land under
`clang_<host cpu>/` in a build for anything but the host's own OS and CPU
(`:host_own`); for the macOS platforms the GN args are what `tools/gn`
sets on a Mac (`target_os = "mac"`, the 12.0.0 deployment target, no
simulator) with the SDK, platform and toolchain paths of the host's Xcode
from `@macos_sdk` -- the same Xcode the Bazel toolchain's sysroot is a
view of, named in the args so that the action's key carries it, where
`darwin_sdk.gni` would otherwise ask `xcrun` -- and the prebuilt SDK is
the Mac's for the CPU (`@dart_sdk_macos_arm64`, `@dart_sdk_macos_x64`).

One thing GN's build of the SDK asks the machine rather than its inputs is
the commit of the Dart tree. `tools/make_version.py` runs git for the VM's
version string (the commit's time) and for the SDK hash (the commit's first
ten digits), which the VM compares with the hash in a kernel file before it
loads one; `tools/gn` gives the front ends the same digits as
`dart_sdk_verification_hash`. An action has no repository to ask, so the
wrapped build runs with `dart_version_git_info` off and is handed the two
values instead. The hash is the `DEPS` pin's, for the front ends (the GN
argument) and for the VM alike. The time is what git says of the tree a
build reads, asked once, at fetch time, by a repository rule: `@dart_commit`
(`build_defs/repositories/tree_commit.bzl`), which is read again when the
tree's HEAD moves. Both reach the VM through `runtime/vm/version_in.cc`, the
template of its `version.cc`: the overlay fills in the time
(`@dart//:version_in_with_commit_time`), `dart_wrap` the hash
(`:version_in`), and the result lies in the GN tree in the template's place
(`@dart//:build_tree` leaves the template itself out, so a build without the
filled-in one stops at a missing file rather than stamp ten zeros, a hash
with which a VM loads the kernel file of any SDK). Only the overlay names
`@dart_commit` when a package is loaded, and the smoke test by a file's
label, so only a build that reads the Dart tree asks: to ask is to fetch the
tree, in a checkout without `gclient sync`. Where git has no answer (a tree
without its `.git`) the time is `Unknown timestamp`, the script's own words
then. The prebuilt SDK's kernel files, and those its front ends write, carry
no hash (ten zeros), which every VM loads; the hash decides between the
wrapped build's own front ends and its VM, and against a kernel file of
another build. The smoke test below expects the time in the VM's version
string. What stays as with `tools/gn --no-dart-version-git-info`: the
`revision` file and `dartdoc_options.yaml` of an SDK built from source
(below), which the build writes without the commit.

```
bazelisk build //engine/src/flutter/build/bazel/dart_wrap:dart_sdk   # everything
bazelisk build //engine/src/flutter/build/bazel/dart_wrap:gen_snapshot
bazelisk test  //engine/src/flutter/build/bazel/dart_wrap/tests:dart_vm_smoke_test
```

Products are targets of the package (`:gen_snapshot`, `:libdart_jit.a`,
`:libdart_aotruntime.a`, `:compile_commands.json`, ...), libraries are
consumed through the facades (`:libdart_jit`, `:libdart_aotruntime` -- the
VM for AOT snapshots, which `//engine/src/flutter/runtime:libdart` picks in
the profile and release runtime modes --, `:common_embedder_dart_io`,
`:elf_loader`, ...). A full
build takes as long as the GN build of the same targets (5-6 minutes of
ninja on 24 cores, plus a few seconds for the symlink tree, `gn gen` and the
archives); the action reserves the machine, so Bazel runs nothing else
meanwhile. Under the default sandboxed execution every run is a full build
and the result is cached by Bazel; to iterate on the Dart sources with
incremental ninja builds, run with `--strategy=GnBuild=local`, which keeps
the GN root and build directory in
`bazel-bin/engine/src/flutter/build/bazel/dart_wrap/dart_sdk.gn/root/out/bazel`
(a regular GN build directory: `gn args`, `ninja -t ...` and
`compile_commands.json` all work there). A Windows host, which sandboxes no
action, keeps the two always, and elsewhere: in `gn/<digest>` at the output
base (`gn_build.py`'s `_scratch_directory`, which gives the reason -- under
`bazel-bin` the Dart tree's deepest files and the VM's object files would
have paths of more than 260 characters on a CI machine, which not every
program of a build opens). There the wrapped build also names two variables
for the scripts of GN's Windows toolchain, which an action's environment
does not have (`dart_wrap`'s `env`). `GYP_MSVS_VERSION` is the Visual Studio
release of the checkout's package as depot_tools records it
(`@win_toolchain`'s `VS_VERSION`): without it `build/vs_toolchain.py` takes
its record of the package for a stale one and looks for depot_tools to
write it anew, from a GN root that has none. And `PATHEXT`:
`build/toolchain/win/setup_toolchain.py` holds the environment it computes
against the one `cmd.exe` prints, that variable among them, and `cmd.exe`
gives itself one where it inherits none -- a Windows CI machine's did when
asked in a bare environment. With the two the wrapped build passes on such
a machine. Without them it has not run there: that it would stop is read
from the two scripts, and for the first also seen on Linux, where
`vs_toolchain.py` over a record like the machine's goes looking for
depot_tools unless the variable names the record's release.

For an Android target a Windows host builds one program and nothing else
(`dart_wrap`'s `android_from_windows`; the Android builders'
`archive_win_gen_snapshot`): ninja is asked for the root file's second
group, `host_gen_snapshot`, which is the host's `gen_snapshot` for the
target; no library is exported, and no NDK is among the trees. No Windows
checkout has an NDK, and GN compiles nothing for Android there: on a
Windows host `current_os` is Windows whatever the target
(`BUILDCONFIG.gn`), so every toolchain of the build is a Windows one. The
arguments are `tools/gn`'s. For 32-bit arm `host_cpu` and `current_cpu` are
x86: the build's one toolchain is Windows' for x86, and the program, a
32-bit one, is at the build's root. For x64 the one toolchain is the
host's own and the program is at the root too. For arm64 the default
toolchain builds nothing and the program is the host toolchain's, under
`clang_x64/`. That is GN's own record of the six builds, read on a Windows
CI machine (`ci.md`); `dart_wrap/tests`' `android_from_windows_test` holds
the build's parameters to it. Four of the six builds were built in the
mode on a Windows CI machine on trial, among them every CPU and both modes
(`ci.md`): each made GN's program, for GN's machine. CI's Windows machines
build all six so since.

Known limits. Some outputs carry the absolute path of the build directory,
as a GN build's carry the checkout's. Inside a sandbox that directory has
the sandbox's number in it, which depends on how many sandboxed actions the
server ran before the wrap, so such an output has the same bytes only when
the wrap runs in a sandbox of the same number:

* `bootstrap_compile_platform.exe`, which the prebuilt SDK's `dart compile
  exe` produces, on every host. On a Mac it is not repeatable at all: two
  runs in the same directory give two files.
* On a Mac, the six native executables: `gen_snapshot` and
  `analyze_snapshot`, the target's and the host's, and the two halves of the
  universal `gen_snapshot`. On Linux the executables carry no directory.
* On Linux, where GN's compiles go through RBE (the builders' way) and the
  VM is compiled with debug information (the unoptimized debug builds): the
  two VM archives, `libdart_jit.a` and `libdart_aotruntime.a`, by one object
  each, `ffi_trampolines_x64.o`. Its source is an assembly file, which GN
  assembles on the machine while the compiles run on the workers, and with
  RBE GN's commands carry no `-fdebug-prefix-map` (`build/config/gcc`'s
  `relative_paths`). A release build's archives carry no directory.

Nothing depends on those bytes for correctness; the cost is in caching. As
long as the wrap's first result is reused -- it runs again only when the
Dart tree, another input or `gn_build.py` changes -- nobody sees them. When
it does run again for another reason than a Dart roll, what is built from
the changed outputs is built and tested again: on Linux, in an unoptimized
debug build, everything that links the VM.

And the Dart version script looks for `git` on `PATH` at `gn gen` time (and
copes without it).

### The Dart SDK from source: `--no-prebuilt-dart-sdk`

Every builder but one runs on the prebuilt Dart SDK of DEPS
(`flutter/prebuilts/<host>/dart-sdk`, GN's `flutter_prebuilt_dart_sdk`). The
one -- linux_unopt.json's `ci/host_debug_no_prebuilt_dart_sdk`, the Dart
roll's check that the engine builds against the Dart tree it syncs --
passes `tools/gn --no-prebuilt-dart-sdk`; under Bazel that is the wrap's
setting:

```sh
bazelisk build --config=host_debug_no_prebuilt_dart_sdk //engine/src/flutter:flutter
# or, on any host build:
bazelisk build --//engine/src/flutter/build/bazel/dart_wrap:flutter_prebuilt_dart_sdk=false ...
```

With the setting off, in the host's own build (`dart_sdk_from_source`), the
wrap's GN root adds `create_sdk` and kernel-service's `frontend_server_aot`
(`dart_wrap/BUILD.gn`'s `flutter_build_dart_sdk`, with tools/gn's
`dart_include_wasm_opt = false`), its tree gains what the SDK's build reads
beyond the engine's Dart targets (`@dart//:sdk_build_tree`: binaryen, the
prebuilt DevTools app, devtools_shared, dev_compiler's web entry point, the
root's LICENSE and README, DEPS), and three more products come out:
`dartaotruntime` (the SDK's `bin/`), `frontend_server_aot_product.dart.snapshot`
(the SDK's own, from `bin/snapshots/`) and `frontend_server_aot.dart.snapshot`
(the release-mode one GN's `flutter_frontend_server` copies into the build
directory, which `flutter_frontend_server:frontend_server` exports). The
kernel compiles run the first two through `dart_wrap:engine_dartaotruntime`
and `:engine_frontend_server` (an AOT runtime loads only a snapshot of its
own build: the release snapshot on the product runtime fails with "the
snapshot requires 'release ...' but the VM has 'product ...'"). GN runs the
frontend server from source on the Dart tree's own prebuilt VM instead
(`flutter_frontend_server.gni`'s `prebuilt_dart_action`); the built pair is
the same check of the roll with the compiler compiled once. A cross build
keeps the prebuilt SDK whatever the setting says (the built SDK would be
the target's, which no build-time tool could run).

Cost: the SDK alone is a 19-minute GN build on 24 cores (5,256 steps, 685
MB); the root group under the configuration takes about 35 minutes with
the wrap on the critical path. Left as they are: the archives' dart-sdk zip
and the web SDK's compilers (no builder builds them without the prebuilt;
the generated files keep `flutter_prebuilt_dart_sdk` assumed on), the
`dart-sdk/` tree of `local_engine.json`'s facsimile and of the root group's
install (`build/dart:dart_sdk` lays the prebuilt's there, where GN's is
`create_sdk`'s; the built tree as a directory product of `gn_build` is
a possible follow-up), and
the `dart_test`/`dart_vm_kernel` rules and the package tests, which run on the
prebuilt SDK (the builder runs no tests).

## The GPU test backends

The host suites render through ANGLE (OpenGL ES on Vulkan) and SwiftShader
(Vulkan on the CPU): `//flutter/testing:opengl` links ANGLE's
`libEGL_static` and `libGLESv2_static`, `:vulkan` opens SwiftShader's
`libvk_swiftshader.so`, and ANGLE itself opens the Khronos loader
(`libvulkan.so.1`) and, through it, SwiftShader. `gl_wrap/` provides the
three, and the Khronos validation layer (`libVkLayer_khronos_validation.so`
and its manifest: `impeller_unittests`' data under `--use-glfw-swiftshader`,
the configuration of CI's `host_debug_unopt_impeller_tests` and, since
flutter/flutter#196282, of `host_profile_test` and `host_release_test`,
whose `run_tests.py --type impeller` runs need it for Vulkan validation).

All four are converted trees on Linux and on a Mac, their own GN files
turned into BUILD files at fetch time like Skia's: SwiftShader
(`@swiftshader`, eleven GN files: the driver, its pipeline and device, the
Reactor JIT on Subzero for x64 and on LLVM for arm64, marl, and
SwiftShader's own SPIRV-Tools and SPIRV-Headers), the loader
(`@vulkan-loader`), the layer (`@vulkan_validation_layers`, which the
Android embedding's debug jar packs for arm64 as well) and ANGLE (`@angle`,
eight GN files behind the templates and arguments of `gni/angle.gni`: the
two static libraries, the translator and the preprocessor, the Vulkan
backend, Linux's desktop GL backend, a Mac's Metal backend, and the shared
`libEGL` and `libGLESv2` that a Mac's Impeller golden suite opens by name).
They were one wrapped GN build first, which `gl_wrap` is named for and why
this section is in this file: about 1,100 compiles in a single action that
no cache could split (669 s of `ninja` on 24 cores with the layer). As
converted trees each compile is an action of its own, cached and
distributed, and a roll of one tree rebuilds that tree alone. No GN runs
for them now.

`gl_wrap`'s `:angle` is ANGLE's two static libraries; its targets of the
shared libraries' file names (a Mac's are `libvk_swiftshader.dylib`,
`libvulkan.dylib`, `libVkLayer_khronos_validation.dylib`, `libEGL.dylib` and
`libGLESv2.dylib`) are `build_root_binary` targets
(//build_defs/gn:build_directory.bzl) over the converted ones: the file as
GN's build root holds it, which is what a suite loads -- stripped under
`stripped_symbols` on Linux (the layer is 300 MB with its symbols), as
linked on a Mac, whose GN toolchain strips nothing.

One thing differs from GN on a Mac, on purpose: the loader's install name.
GN's mac toolchain names none, so a dylib's is the path its link wrote
(`./libvulkan.dylib`), which dyld resolves against the working directory:
GN's build directory, where `run_tests.py` starts the suites. A Mac's ANGLE
links the loader directly, and Bazel starts a test in its runfiles tree, so
the converted loader is linked with `-install_name @rpath/libvulkan.dylib`
(the converter's manifest, `installNames`; `flutter_shared_library`'s
`apple_install_name`), which the rpath of the binary's own directory finds
at the suite's copy. SwiftShader's driver sets its own in GN
(`@rpath/libvk_swiftshader.dylib`), the layer is opened by the path its
manifest names, and nothing links against ANGLE's two shared libraries:
`libEGL` opens `libGLESv2` from its own directory, and the golden suite
opens `libGLESv2.dylib` by name.

The converted trees are evaluated under `tools/gn`'s arguments for a host
build (the converter's assumptions), and one GN default among them matters
at run time: `is_minimal_linux` stays `false`.
`build_overrides/vulkan_headers.gni` derives `vulkan_use_x11` from it, and
a loader built without `VK_USE_PLATFORM_XCB_KHR` strips `VK_KHR_xcb_surface`
from the extensions SwiftShader reports, after which GLFW cannot create the
playground's Vulkan window surface.

ANGLE's files are evaluated for the two hosts that build it (the manifest's
`angleHosts`). Its targets are always the host's own, which settles two
things GN decides by the host: `tools/gn` turns ANGLE's GL backend off when
the host is a Mac (the converter's `angle_enable_gl` is `!is_mac`), and
ANGLE's own `target_os == host_os` holds. Only what the four libraries are
made of is converted: the GLES 1 library, frame capture, the second set of
libraries for ANGLE's own tests and its command-line tools are skipped in
the manifest, each with its reason. Four things in it are not plain
compiles:

- Two actions write the headers its version string is made of.
  `commit_id.py` asks git for the commit, which a sandboxed action has none
  of; it takes `ANGLE_UPSTREAM_HASH` instead, the `DEPS` pin's revision
  (`gl_wrap/angle_version.bzl`, through the converter's `scriptEnvironment`).
  `program_serialize_data_version.py` hashes the thousand sources that shape
  a program binary, named in a response file (`gn_action`'s
  `response_file_contents`); the hash covers the paths as written, so the
  version differs from a GN build's of the same sources, which only keys
  ANGLE's program cache.
- A Mac's Metal backend compiles its internal shaders at build time, as
  GN's build does where the target is the host's own OS: three actions of
  its package, `xcrun metal` to an `.air` file, `xcrun metallib` to a
  library, and a script that embeds the library in a header, which the
  program version above hashes too. GN writes all three under
  `$root_gen_dir/angle`; an action writes within its own package, so here
  that directory is `angle/` of the package's generated tree (the
  converter's `genDirHomes`), and the file a later action reads is the
  action that wrote it. The Metal toolchain is the host Xcode's -- since
  Xcode 26 a component installed separately (`xcodebuild -downloadComponent
  MetalToolchain`) -- and no file of the checkout. The two `xcrun` actions
  name the Xcode and its SDK's version in their environment (`@macos_sdk`,
  through `scriptEnvironment`), so their key changes with either; the
  toolchain component itself is in no key. They run on the Mac that builds
  (`rbe_mac` sends compiles alone to the workers).
- GN's dependency edges do not carry every header the sources include, so
  every ANGLE target takes the tree's headers from one library
  (`@angle//:all_headers`, the manifest's `implicitDeps`), as SwiftShader's
  packages do from theirs.
- Its dependencies outside the tree are the Bazel side's: abseil
  (`@abseil-cpp`, with the `ABSL_ALLOCATOR_NOTHROW` define of abseil's GN
  config), zlib and its gzip helpers (`@zlib`), SPIRV-Tools (`@spirv-tools`),
  the Vulkan headers and the engine's `flutter_vma`, which
  `build_overrides/angle.gni` names as ANGLE's VulkanMemoryAllocator.

At run time the files must sit **next to the test binary**. ANGLE opens
the loader from, and points it (`VK_ICD_FILENAMES`) at the ICD manifest in,
the directory of its own module -- the executable, with ANGLE linked
statically -- and the manifest names `./libvk_swiftshader.so`; the engine's
test utilities look next to the executable too, and `//flutter/vulkan/procs`
opens the driver by bare name, which GN's `-rpath=$ORIGIN` resolves (the
toolchain gives every executable the same rpath). In GN the files land in
the build directory through `data_deps`. Here a suite lists
`flutter_gpu_test_backends` (testing/testing.bzl) as `data`: a copy of the
files in the suite's own package, in GN's layout (the layer's manifest under
`vulkan-data/`, which its `library_path` is relative to), which is where the
binary is in the runfiles tree (`bazel test`), in `bazel-bin` and for
`bazel run`. A Windows suite's copies are the driver, `vk_swiftshader.dll`
-- which the test utilities open by name and Windows finds in the
executable's directory -- and its manifest, so far: the loader and the
validation layer are of trees not converted for Windows yet. The converter
declares the target in every package with a
suite of `gpuBackendTests` (bazel_mapping.dart) -- the suites whose GN
`runtime_deps` name `libvk_swiftshader.so`, kept as a list because the
converter sees one file at a time.

One suite takes its driver from the environment instead. `lib/ui`'s
`ui_unittests` has a test that opens the Vulkan loader by its bare name and
leaves the choice of the driver to the loader (the regression test for
flutter/flutter#198669: `Scene.toImage` on Impeller's Vulkan backend while
the view has no window surface). `run_tests.py` names SwiftShader's manifest
for the suite in `VK_DRIVER_FILES`, and the suite's `env` does the same here
(`testRuns` in bazel_mapping.dart), by the manifest's path in the runfiles
tree, where the test starts. The script's name is absolute, and that
matters: the same suite renders OpenGL ES through ANGLE, which moves the
working directory to its module's while it opens the loader, and the loader
prefers this variable to the one ANGLE sets for itself -- with the relative
name those tests found no driver. So the runner's wrapper
(`testing/gtest_parallel_run.sh`, and its Python form) makes each relative
entry of the variable absolute. The loader is found beside the binary by the
binary's run path, on Linux and on a Mac: the build directory that
`run_tests.py` has on a Mac's `DYLD_LIBRARY_PATH` for every executable it
runs is not needed for it. A test of the converter holds the `extra_env`
that the script gives a suite against `testRuns`.

```
bazelisk build //engine/src/flutter/build/bazel/gl_wrap:angle \
    //engine/src/flutter/build/bazel/gl_wrap:runtime_files
bazelisk test  //engine/src/flutter/build/bazel/gl_wrap/tests:gl_backends_smoke_test
```

The smoke test clears and reads back a pixel through EGL on ANGLE and
SwiftShader, and opens SwiftShader as a Vulkan driver.

The Impeller playground (`impeller/playground`, on `@glfw` and `@imgui` --
the secondary tree's GN over the synced trees, converted at fetch time like
re2's) opens a GLFW window on X11 even when a suite only skips, so the
suites that link it (`impeller_dart_unittests`, `impeller_unittests`;
`displayTests` in bazel_mapping.dart) are `flutter_display_test`
(testing/testing.bzl): a `cc_binary` of the suite in its package, beside
the GPU backends, run through `testing/xvfb_run.sh`, which uses the
environment's `DISPLAY` or starts an Xvfb of its own inside the sandbox --
what `run_tests.py` does once for the whole Linux batch. The wrapper
starts `Xvfb -displayfd` directly rather than `xvfb-run -a`: that option
picks a display number by scanning `/tmp` for lock files, and sandboxes
each have a `/tmp` of their own while sharing the machine's abstract
socket namespace, so concurrent tests (the shards below) picked the same
number and failed to open their display; `-displayfd` binds the first free
number and reports it. The server's other arguments are `testing/xvfb.py`'s
(`run_tests.py`'s server), MIT-SHM disabled among them: with the extension
on, Mesa's unchecked shared-memory attach races a loaded server and killed
six of sixteen shards. Xvfb is a host
prerequisite for these suites, as it is for `run_tests.py`; the arguments
are `run_tests.py`'s (`testRuns`), which on Linux keep
`impeller_dart_unittests` to its Metal variants, all skipped, and give
`impeller_unittests` none (`run_tests.py --type impeller`, the
`host_debug_unopt_impeller_tests` builder and, since flutter/flutter#196282,
`host_profile_test` and `host_release_test`). That suite is some 5,200
tests and half an hour serial in an unoptimized build; `run_tests.py` runs
it through gtest-parallel with `--repeat=2`, and so does the Bazel test
(`gtest_parallel = True`: the runner under the display; docs/engine_tests.md,
"The harness"), in sixteen shards (`testShardCounts` in bazel_mapping.dart)
that the runner splits. A display test that runs its binary whole is split
by googletest instead (a Mac's golden suite): `xvfb_run.sh` hands Bazel's
`TEST_TOTAL_SHARDS`/`TEST_SHARD_INDEX`/`TEST_SHARD_STATUS_FILE` to it under
the `GTEST_*` names the in-tree copy reads. A plain `cc_test` has no
wrapper, and the converter refuses to shard one. The test's environment is
`run_tests.py`'s
`vulkan_validation_env` as well (`vulkan_validation = True`): the loader is
pointed at the copied SwiftShader manifest (`VK_ICD_FILENAMES`) and layer
directory (`VK_LAYER_PATH`), with the Khronos layer enabled
(`VK_INSTANCE_LAYERS`), by paths relative to the runfiles tree the test runs
from -- for the suites that carry the backends (`gpuBackendTests`); a display
test without them gets `vulkan_validation = False`.

The GTK shell's suite (`shell/platform/linux:flutter_linux_unittests`, about 860
tests) is a display test too -- GTK opens the display at initialization --
and needs more of a desktop session than a display: GTK's accessibility
bridge asks the D-Bus *session bus* for the accessibility bus, and without
one a view's `AtkPlug` has no id, an Atk assertion that the suite's
environment (`G_DEBUG=fatal-criticals`, `run_tests.py`'s `extra_env`, the
test's `env`) turns into an abort in the first test. `run_tests.py`'s run
inherits the bot's session bus; a sandboxed test inherits nothing, so with
`session_bus = True` (`sessionBusTests` in bazel_mapping.dart) `xvfb_run.sh`
re-executes itself under `dbus-run-session`, which activates
`at-spi-bus-launcher` on demand (`dbus` and `at-spi2-core` are host
prerequisites, as GTK's own packages bring them), with a home directory of
the session's own under `TEST_TMPDIR`: the sandbox mounts the real one
read-only, and dconf -- GSettings' backend, which the launcher and the
shell's GNOME settings read through -- aborts under that `G_DEBUG` when it
cannot create its cache there. The empty home also makes the settings the
schemas' defaults, which is what the suite's expectations are (under
`run_tests.py` they are whatever the bot user has set). The daemon and the
services it activates run without the suite's `G_DEBUG`; the binary gets it
back. The compiled GSettings schemas the suite reads (`testing/gschemas`,
GN's `copy()` to `assets/<name>/gschemas.compiled`) are a `gn_copy` with
`outs` and the test's `data`: a `copy()` of the same file among a binary's
deps is run-time data, which GN's dependency only ordered.
