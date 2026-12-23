# C/C++ toolchains

## C/C++ toolchains

Bazel never uses a compiler found on the host
(`BAZEL_DO_NOT_DETECT_CPP_TOOLCHAIN=1` in `.bazelrc`). Each registered
toolchain is assembled from the same pieces GN uses for that platform:

| Piece | linux-x64 (the host; the default platform) | linux-arm64 (`--platforms=//engine/src/flutter/build/bazel/toolchains:linux_arm64`) |
| --- | --- | --- |
| Compiler, linker, archiver | `@clang_linux_x64` (the `DEPS` clang package; `-fuse-ld=lld`, `llvm-ar`). | The same `@clang_linux_x64`, driven with `--target=aarch64-linux-gnu` (and `-DBORINGSSL_CLANG_SUPPORTS_DOT_ARCH`) as GN's `clang_arm64` toolchain drives it. |
| Sysroot | `@sysroot_linux_x64`, the Debian bullseye sysroot pinned in `sysroots.json` (symlinked from `build/linux/`, or downloaded from the same URL under `FLUTTER_BAZEL_FETCH_TOOLCHAINS` and patched as its hook patches it). | `@sysroot_linux_arm64`, `sysroots.json`'s `bullseye_arm64`, which gclient's `linux_sysroot_arm64` hook unpacks beside the x64 one. |
| C++ standard library | The engine's own libc++ / libc++abi / llvm-libc from `DEPS`, built from source (`@libcxx`, `@libcxxabi`, `@llvm_libc`), with the engine's `__config_site` (ABI namespace `__fl`). Headers replace clang's (`-nostdinc++`), and the archive is linked into every binary through `--@bazel_tools//tools/cpp:link_extra_libs`. | The same sources, built for aarch64 by the arm64 toolchain like the rest of the target configuration. |

The arm64 platform is GN's `--target-os=linux --linux-cpu=arm64` cross
build (CI's `linux_debug_arm64` and the three `linux_*_arm64_desktop`
builds). `--platforms` picks the `linux_arm64_clang` toolchain for the
target configuration only: the exec configuration keeps the host's, so the
tools a build runs (`gen_snapshot_host`, `impellerc`, the shader compilers,
the Dart SDK's `dart`) are x64 binaries built once, as GN builds them in its
`host_toolchain`, and what the build ships is aarch64 -- `flutter_tester`
included, which links SwiftShader's Reactor on LLVM there (`@swiftshader`
compiles its LLVM 16 for arm64, as GN's `swiftshader_static` picks that
backend over x64's Subzero). The generated files
needed nothing: the converter already rendered `current_cpu`/`target_cpu`
conditions as `select()`s over `@platforms//cpu:*`; the hand-written
overlays that lacked an aarch64 branch (zlib's) got one. `host_toolchain`,
the setting the generated `unittests_enabled` and the hand-written rules
read as "this is the host's build", is the host's OS *and* CPU, so the cross
build has no tests, as GN's has none (`enable_unittests` is false outside
`host_toolchain`); `build_directory_attrs` names its directory
`linux_<mode>_arm64`. The Dart wrap builds its tools for the host and its
`gen_snapshot` for arm64, and the prebuilt SDK a build ships is the target's
(`@dart_sdk_linux_arm64`, `prebuilts/linux-arm64/dart-sdk`, GN's
`target_prebuilt_dart_sdk`; `dart_wrap:prebuilt_dart_sdk` selects by CPU).
Against GN's `out/linux_debug_arm64`, `install_diff.py` finds the archives'
entry lists identical (`dart-sdk`'s 1,057 files among them), and
`flutter_embedder.h` and the frontend snapshot byte-identical; the binaries
differ as the host's do, by compile flags (and by GN's `--strip-all`, which
the install reproduces: see the install section). Its outputs live in
`bazel-out/linux_arm64_<mode>-opt/`, apart from the host's
`linux_x64_<mode>-opt/` (the root `.bazelrc`'s
`--experimental_platform_in_output_dir` over the per-mode platforms of
`build_defs/config/platforms.bzl`; see the local engine section below), so
switching between the two rebuilds nothing.

`cc_toolchain_config.bzl` reproduces GN's toolchain-wide flags (warnings,
visibility, `-std=c++20`, `-fno-exceptions -fno-rtti`, the linker hardening
flags, defines). `-c dbg` corresponds to GN's unoptimized builds (`-O0 -g2
-D_DEBUG`) and `-c opt` to optimized ones (`-O2 -DNDEBUG`, dead stripping,
and `-g0`: BUILDCONFIG.gn's `symbol_level` for an optimized Linux build is
0, so GN's `host_debug`, `host_profile` and `host_release` carry no debug
info; `--copt=-g2` puts it back for a profile)
without LTO, as `tools/gn --no-lto` has it. LTO is two settings, which a
builder's configuration carries: `--//engine/src/flutter/build/bazel:lto`
is GN's `enable_lto`, `-flto` on the compiles and links of an optimized
build, and `--//engine/src/flutter/build/bazel:thin_lto` is GN's
`use_thin_lto`, `-flto=thin` in its place (`tools/gn --thin-lto`, the flag
of the Linux profile and release builders; it does nothing without `lto`).
The wrapped Dart build takes the same two settings as its GN arguments
(`enable_lto`, `use_thin_lto`), so in a build with LTO the VM is part of
it, as in GN's: its archives hold bitcode, which the engine's links
optimize together with the engine's own code.
On macOS and iOS a build with LTO has a third flag, Bazel's own
`--apple_generate_dsym` (the iOS device configurations carry it): a
shared library's link then keeps the object LTO compiles, which a dSYM's
debug information comes from (`docs/artifacts.md`).
There is no component build: `.bazelrc` sets `--force_pic` (on a Linux or
macOS host; Windows has no such flag) and `--dynamic_mode=off`, as GN links
everything statically with `-fPIC`.

One ordering detail is load-bearing. GN puts a target's own `cflags`
*before* the configs', so a target's `-march` loses to the compiler config's
`-march=x86-64`: Skia's `ml3` opts ask for `-march=haswell` and are built
for x86-64, and the engine's test goldens are renders of that raster
pipeline (a build in which haswell wins differs from
`verifyb143464703_soft_noxform.png` by three pixels). Bazel puts a
toolchain's flags before `copts`, so the architecture flags alone are
emitted after them (the `flutter_arch_flags` feature, behind an explicit
`user_compile_flags`); `-m<feature>` flags are indifferent to the order.

A second one is on the link line. GN's optimized Linux and Android links say
`-Wl,--as-needed` among their first flags, ahead of every library, so a `-l`
library that nothing refers to is no `NEEDED` entry of the output. Bazel
emits the features a toolchain does not define ahead of all that it defines,
a target's `linkopts` among them (`user_link_flags`), so the flag came after
a target's own `-l` options: `libflutter_linux_gtk.so` listed three of
pkg-config's GTK libraries as needed that GN's does not (`libcairo-gobject`,
`libgdk_pixbuf`, `libharfbuzz`; GTK loads them anyway). `--as-needed` is
therefore a feature of its own (`flutter_as_needed`) ahead of an explicit
`user_link_flags`, and both are ahead of the toolchain's other link flags,
which keep their place after a target's own, as GN has a config's `ldflags`
after a target's. The objects and the libraries Bazel itself names
(`libraries_to_link`) stay ahead of it: a shared library of the build is a
`NEEDED` entry whether anything refers to it or not.

Two details keep warnings equivalent to GN's. GN's `default_warning_flags`
(`-Werror` included) apply to every target, third-party code included, which
is kept building with `-Wno-*` flags. The list lives in `copts.bzl`:
`FLUTTER_COPTS` and `FLUTTER_THIRD_PARTY_COPTS` carry it after their own
`-Wall -Wextra` / `-Wno-*` flags, as GN orders them, and the toolchain
applies it without `-Werror` to everything else -- dependencies built from
upstream BUILD files enable warnings GN never does, so they cannot be made
fatal. And the toolchain passes the `includes` of `cc_library` rules with
`-I` instead of Bazel's default `-isystem`, since clang does not report
warnings in headers found through `-isystem`: with the default, `-Werror`
would silently stop covering the engine's own headers. Two kinds of
directory are passed with `-isystem` all the same, for the reason given
below: the sysroot directories that GN's `pkg_config()` passes that way, and
libc++'s own.

The toolchain's header trees -- the sysroot's `usr/include`, libc++'s
`include`, clang's builtin headers under `lib/clang/<version>/include` --
are declared as *directory* inputs rather than file by file. Every compile
action lists the toolchain's files, and the default `linux-sandbox` stages
each input as a symlink per action: as ~11,000 files they were 70 % of a
compile's inputs and most of the sandbox's cost (a cold build of
`display_list_unittests` took 943 s sandboxed against 551 s unsandboxed); as three
directories they are three symlinks. Two things make this sound: the root
`.bazelrc` starts the server with `-DBAZEL_TRACK_SOURCE_DIRECTORIES=1`, so
Bazel tracks the directories' contents (without it, every action warns and
a change inside a directory may go unnoticed), and
`cxx_builtin_include_directories` names the same directories (exec-root
relative, through `%workspace%`), since Bazel's undeclared-inclusion check
can no longer match their headers file by file. The trees change only with
a `DEPS`/`sysroots.json` roll, which re-fetches the repository.

The directories ask one more thing of every compile. Bazel reads a compile's
dependency file for the headers the compiler used and records them among the
compile's inputs. A header *inside* a directory input does not survive that
record: after a server start the compile fails the action cache's check, and
its result is fetched from the disk cache again (a build of the engine with
nothing to do, in a new server, took 64 to 69 s that way on Linux and more
than ten minutes on a Mac; it takes half a minute on either now). So no
compile names such a header in its dependency file:

- The file is written with `-MMD`, GN's flag on each of these platforms,
  where Bazel's legacy feature has `-MD`: headers found through system
  directories are left out. The sysroot's default directories and clang's
  own are system directories by nature.
- libc++'s and libc++abi's include directories are passed with `-isystem`,
  where GN has `-I`: the one flag of a compile that differs from GN's on
  purpose. clang then reports no warnings inside libc++'s headers, and
  searches the two after every `-I` directory -- which for libc++'s own is
  GN's order too. The engine's libc++ configuration directory stays `-I`
  and so stays ahead of them. The database that clang-tidy and clangd read
  names the two with `-I` again (`compile_commands.py`): the lint reads
  the code as GN's commands had it.
- The sysroot directories that pkg-config names for GTK are passed with
  `-isystem`, as GN passes them. The sysroot repository's
  `gtk3_include_dirs` enables Bazel's feature `external_include_paths` for
  itself; a library of another repository then hands its `includes` on as
  external include paths, and the toolchain passes those with `-isystem`.

What a dependency file does not name, Bazel does not learn from it. That is
sound because every such header is among the toolchain's files, which are
inputs of every compile whatever the file says, and **a directory may be
passed with `-isystem` only if that holds for it**. It also means that
Bazel's check of undeclared inclusions no longer sees a system header, as
ninja never did: that a compile reads the pinned sysroot and not the host's
is what `--sysroot`, the smoke test and `check_hermeticity` below stand for.

```
bazelisk test //engine/src/flutter/build/bazel/toolchains/tests:compile_flags_test
```

reads these flags in the command lines of the smoke tests' compiles, without
building anything.

```
bazelisk test //engine/src/flutter/build/bazel/toolchains/tests:cc_toolchain_smoke_test
```

checks the language mode, the libc++ in use, the sysroot, and that a C file
and a threaded C++ program build and run. And

```
dart engine/src/flutter/tools/bazel_tools/bin/check_hermeticity.dart [-- <bazel options>]
```

scans the action graph of `deps(//...)` and fails if any command line,
parameter file or environment variable mentions a path outside the execution
root, or if a C/C++ action runs anything but a `clang_<platform>` binary (see
`tools/bazel_tools/README.md`).

### The Android toolchains, and the Java half

The Android builds (`tools/gn --android --android-cpu=<cpu>`) are four
more platforms over the same clang:
`//engine/src/flutter/build/bazel/toolchains:android_arm64` (API 24,
`--target=aarch64-linux-android24`), `android_x64`
(`x86_64-linux-androideabi24`, the triple as GN spells it), `android_arm`
(armv7, API 21, GN's default CPU) and `android_riscv64` (API 35), plus
`android_arm64_api26`, GN's `clang_arm64_apilevel26` toolchain, which exists
for one target (below). Each toolchain is `flutter_cc_toolchain_config(os =
"android")` over `@android_tools` -- the synced SDK/NDK package
(`third_party/android_tools`) -- for the NDK sysroot's headers, the per-ABI
API-level libraries and crt objects, and the NDK clang's
`libclang_rt.builtins-<arch>-android.a`; the compiler is the engine's own
`@clang_linux_x64`, as under GN. The link line is GN's
(`build/toolchain/android/BUILD.gn`, `//build/config/android`): `-nostdlib
-nostdlib++` with the crt objects around the inputs and `-lc -ldl -lm` and
the builtins late, `--exclude-libs,ALL --icf=all -z max-page-size=65536`,
`-z defs` on complete links; the optimized modes compile `-Oz
-fomit-frame-pointer -g2`. Two things were needed to make `libflutter.so`
export what GN's does: `@libcxxabi` builds without exception support on
Android (`cxa_noexception.cpp`, as GN), since a `-nostdlib` link with no
libunwind cannot provide `_Unwind_*`; and the toolchains enable
`supports_start_end_lib`, so a link names object files (`--start-lib ...
--end-lib`) rather than archives -- with archives, lld's `--exclude-libs,ALL`
made every archive-defined symbol local regardless of the version script, and
the library exported neither `JNI_OnLoad` nor the ICU data. LTO is a
setting for the Android toolchains (`--//engine/src/flutter/build/bazel:lto`,
which CI's AOT builds set: `ci_android_profile_arm64`,
`ci_android_release_arm64`; the developer's configurations of the same names
have none), and the Android configurations set `stripped` off
(`stripped=false`; the flag's own default is on, so a bare
`--platforms=...:android_*` build strips), as `tools/gn`'s
`stripped_symbols = target_os != "android"` has it: the build root holds the
unstripped library and the install's aspect writes GN's android toolchain's
strip step beside it as `lib.stripped/<name>` (and `shipped/<name>` where
`--stripped` holds). The Dart
wrap reads the platform: `target_os = "android"` and
`dart_use_compressed_pointers` from the CPU, `gen_snapshot` built for the
host targeting Android (`clang_x64/gen_snapshot`, the host toolchain's
directory, as GN's build directory names it) and the VM for the target; one
wrap build per Android CPU, 8 to 10 minutes each.

The Java half -- `flutter.jar`, the embedding jar, `artifacts.zip`, the
Maven tree under `zip_archives/download.flutter.io/` (`embedding_jars`,
`abi_jars`, their poms and `maven-metadata.xml`), `android-javadoc.zip`, the
profile jar's `libvmservice_snapshot.so` -- is built the way GN builds it:
with `build/android/gyp/*.py` (javac, jar, zip) over the SDK's `android.jar`
and `core-lambda-stubs.jar` (`@android_tools`), the `DEPS` JDK (`@openjdk`,
`third_party/java/openjdk`; on a Mac the bundle's `Contents/Home`, so that
the overlay's paths hold on every host) and the embedding's 43 dependency jars
(`@android_embedding_dependencies`), each GN action a `gn_action` the
converter emits -- no Gradle, no `rules_android`. The rule grew what those
actions need and host actions never did: `build_outputs` and `build_inputs`
(files at their paths under the build directory itself, `flutter.jar`,
`libflutter.so`, placed and found through `BuildDirectoryInfo`), the
`$(built PATH)` token for them, `tools` (programs in the exec configuration:
`@openjdk//:runtime`'s `javac`, `jar`, `javadoc`), `output_dirs` (the javadoc
tree, a directory output), and `platform_deps` with `platform` and
`platform_build_dir`: GN's `label($apilevel26_toolchain)` on one dependency,
a transition to `android_arm64_api26` for the Vulkan validation layer
(`@vulkan_validation_layers`, converted from the secondary tree's GN, with
`@vulkan-utility-libraries`), which GN's debug arm64 jar carries by default
(`impeller_enable_vulkan_validation_layers`) under
`clang_arm64_apilevel26/`; and `env`, which carries into the action's key
what a script would read outside its inputs (`copy_info_plist.py` asks git
for the revision it writes into the Apple frameworks' Info.plist; the
converter sets `FLUTTER_ENGINE_VERSION` from `@engine_version` on that
script's actions and the script takes it from there, so the plist names the
checkout's HEAD in a stamped build, `--config=stamp`, and a fixed word
otherwise, and the action reruns when the value changes). A program such a
script would find in the checkout by itself comes the same way, as one of
the action's `tools` whose path `env` names: the same script runs
`buildtools/mac-<cpu>/clang/bin/clang++ --version` for the plist's compiler
line, from the checkout it reaches through its own real path, which is
outside the sandbox and not there without `gclient sync`; the converter's
`scriptTools` makes the host's `clang++` (`HOST_CLANG`) a tool of those
actions and sets `FLUTTER_CLANG` to its path.
`shell/vmservice/BUILD.bazel` is hand-written
(the VM service isolate's kernel, compiled from the Dart tree's entry point,
and its AOT snapshot: per Android ABI here; for Linux, as a dylib for the
Apple platforms and as a DLL for Windows besides). Against CI's artifacts
of the base commit: the embedding jar byte-identical (456 classes), the
arm64 debug and profile `flutter.jar` the same classes and libraries,
`artifacts.zip`, the poms and javadoc the same modulo dates and hashes, every
`libflutter.so` CI's exports and `NEEDED` entries. `et build --backend bazel
-c ci/android_debug_x64 //flutter/shell/platform/android:flutter_jar_zip`
builds `artifacts.zip` through it.

The configurations (`configs.bazelrc`) cover every Android build of the
Linux builder files: `android_{debug,profile,release}` (arm) and their
`_arm64`, `_x64`, `_riscv64` twins, `_ddm`, the `_unopt` ones,
`_size_exp` (`--no-dart-secure-socket`, a flag on the Dart wrap),
`android_debug_arm64_validation_layers`
(`--enable-vulkan-validation-layers`), `_clang_tidy`, `android_debug_test`,
the emulator's `android_emulator_debug_x64` and
`android_embedder_debug_unopt` (`--embedder-for-target`: the embedder
API's `libflutter_engine.so` and `flutter_embedder.h` for Android arm,
unoptimized; its install lays them with the stripped copy and the Dart
wrap's archives, 10 files). `bazel run
--config=android_debug_arm64 //engine/src/flutter/ci/builders:android_debug_arm64
-- <directory>` lays what the builder builds: `flutter.jar` and the jars,
poms and stamps at the root, `lib.stripped/`, `clang_arm64_apilevel26/`,
the Maven tree, `zip_archives/android-arm64/{artifacts,symbols,embedder,impeller_sdk,linux-x64}.zip`
and `android-javadoc.zip` (337 files); the arm builder's (`android_debug`,
343 files) adds `sky_engine.zip` and `flutter_gpu.zip` at the root of
`zip_archives/`, the two packages the flutter tool downloads from it
(`sky/dist`, `lib/gpu/dist`; `dist/packages/sky_engine` is the copy the
first is made from), file for file CI's. With them, every archive the
Android builders upload has its counterpart. The APK variants of two of the
device suites (GN's `native_activity_apk`: the Vulkan backend's and the
Android toolkit's, android.app.NativeActivity around the suite's library)
build too -- `build_defs/android/native_activity_apk.bzl` is the template's
three targets: the manifest from its template, the library as a
`flutter_shared_library`, and the packaging script over the SDK's aapt2,
zipalign and apksigner with `@openjdk`'s java, the APK at the build root
(`impeller_vulkan_android_unittests.apk`, 144 MB unstripped under the
emulator builder's configuration, signed by the checked-in debug keystore;
the emulator builder's install lays it). The three device suites the
emulator builder's `run_tests.py --type android` pushes are
`flutter_android_device_test` (`build_defs/testing/android_device_test.bzl`;
`androidDeviceTests` in bazel_mapping.dart names them, run_tests.py's
`run_android_tests` list): a `cc_binary` of the Android configuration
(`<name>_binary`) and a host launcher that `adb push`es it to
`/data/local/tmp/<name>` and runs it there whole, with no arguments and no
environment, adb's exit status the verdict and `adb logcat -d` into the
test's undeclared outputs on a failure -- `run_android_unittest`, step for
step. The launcher takes `adb` from `PATH` and starts neither emulator nor
adb server: on the bot the recipe's `android_virtual_device` context has
booted the device before the step (the suite is
`//engine/src/flutter/ci/builders:android_emulator_debug_x64_tests` under
`--config=android_emulator_debug_x64`); on a workstation, an emulator or
device connected to the host's adb server. The tests are `local`, `exclusive`
(one device, fixed paths) and `external`, and compatible with Android target
configurations only, so a host configuration's wildcard run skips them. The
APKs are built and installed, as under GN, and run by nothing (run_tests.py
never launched them). Not here: x86, which no builder builds.

**Android from a Mac host**: the Android
toolchains take the host's clang and constraints (`HOST_CLANG`,
`HOST_OS_CONSTRAINT`, `HOST_CPU_CONSTRAINT`) and the NDK's directory of host
tools (`HOST_NDK_PREBUILT`: `linux-x86_64` or `darwin-x86_64` -- GN's
`android_host_os`/`android_host_arch`; only the sysroot and the compiler
runtime archives under it are read), the Dart wrap passes a Mac host's
Xcode arguments for every target (`MAC_HOST_GN_ARGS`: tools/gn's
`setup_apple_sdks` runs on the host's OS, and the host toolchain compiles
the Android target's gen_snapshot), and the Android shell's generated file
is evaluated with `host_os` as cases (the gen_snapshot archive is
`darwin-x64.zip` from a Mac, holding the universal gen_snapshot
`lib/snapshot:create_macos_gen_snapshots` joins and the entitlements file;
`analyze_snapshot`'s archive is a Linux host's). The six
`mac_android_aot_engine.json` builds have their installs
(`--config=mac_android_profile[_arm64|_x64]`, `mac_android_release[...]`);
on an Apple-silicon Mac `libflutter.so` for arm64 builds in 12 minutes and
`ci/android_profile_arm64`'s install matches GN's build of the same two
targets file for file (GN's tree has besides the two thin host slices lipo
joins, which the recipe does not publish).

### The Emscripten toolchain (the spike)

`toolchains/emscripten/` is GN's `build/toolchain/wasm:wasm` -- the
toolchain that builds the web engine's modules (skwasm, CanvasKit) -- over
the SDK, `@emsdk` (`engine/src/flutter/prebuilts/emsdk`, which
`gclient sync` populates under `download_emsdk`: the git dependency is the
SDK's installer and a hook of `DEPS` runs it; a checkout without `gclient
sync` gets the same from Bazel, which fetches the installer and runs it for
the first build that selects this toolchain, `docs/dependencies.md`). Its
tools are three
wrapper scripts (`emcc.sh`, `em++.sh`, `emar.sh`) that run the SDK's
Python drivers under the engine's `@cpython3` with the SDK's paths taken
from the action's environment (`EM_BIN_PATH`, `EM_CONFIG_PATH`, ...,
which the toolchain configuration sets), so that nothing in the toolchain
names a repository or a machine; `emscripten_config` is the Python
configuration emcc reads in place of the SDK's `.emscripten`, with the
same roles resolved against the execution root and the SDK's prebuilt
cache **frozen** -- the LTO variants GN's links build on the spot come
from `@emsdk_lto` (`lto_libraries.bzl`: built at fetch time by the SDK's
own embuilder into a cache of this repository's own, linked into the
view), and a system library variant neither holds (one outside
`LTO_LIBRARIES`, say `lto/libembind.a`) is an error, where GN's emcc would
build it into the shared tree on the spot. The SDK reaches every action
as directory inputs. `emscripten_cc_toolchain_config.bzl` holds the
flags of `out/wasm_release`'s and `out/wasm_debug_unopt`'s compile and
link lines, in their order, minus what GN attaches per target (`-c opt` is
GN's optimized web build, `-O3 -g0`; `-c dbg` and `-c fastbuild` are both
its one unoptimized build, `-O1 -gsource-map` -- GN keeps `-O1` because a
fully deoptimized module has functions with too many locals for Chrome --
and the link carries `-Wl,-O2`, or `-Oz` under `wasm_prioritize_size`, and
`-Wl,--gc-sections` in every mode, as GN's `no_optimize` does for wasm);
the one thing GN's lines do not have
is the explicit, relative `--sysroot` and `-resource-dir`, because emcc
resolves them to absolute paths (through the repository's symlink, into
the checkout) that Bazel's header check would reject.

`wasm.bzl`'s `wasm_module` is GN's `wasm_lib`: a configuration transition
to the `wasm32_emscripten` platform (so a module can be named from any
build; `--force_pic` is turned off there), a compile through
`cc_common.compile`, and a link that is the rule's own action over the
toolchain's command line -- `cc_common.link` declares one output per
link and the three a module has (`.js`, `.wasm`, `.js.symbols`: GN's
`link_outputs`) are Bazel's private API -- with GN's `-Wl,--start-group
@objects -Wl,--end-group` around the module's own objects, every object
of the `alwayslink` libraries it reaches (the source_sets the converter
writes; all of Skia is one, a `component`) and the archives of the other
libraries, which the linker picks from. GN's response file lists the
same, except that ICU's common library and its data, zlib and Abseil are
source_sets there and libraries without `alwayslink` here, in this link
as in every other of the build (their BUILD files are written by hand or
are upstream's): their objects reach a module through their archives. In
the unoptimized modes the module has a fourth output, `<name>.wasm.map`,
which emcc writes beside the `.wasm` under the toolchain's `source_map`
feature (`-gsource-map`) and GN's web SDK copies under `is_debug` without
declaring (ninja finds it on disk). `wasm_objects` is the
compile alone. The converter gives these rules the compiler options a
cc rule gets besides the invocation's `cflags`: the copts constant
(`FLUTTER_COPTS` for skwasm, which lists `//flutter:config`;
`CHROMIUM_CODE_COPTS` for CanvasKit's executable) and the flags their
dependencies' public configs hand them, so a module's own sources
compile with `-Werror` and `-Wunreachable-code` as GN's do. The
optimization level is the toolchain's `wasm_optimize` feature: `-O3`
under `opt`, `-Oz` where a variant's platform turns on
`wasm_prioritize_size` (GN passes one or the other).

`toolchains/emscripten/spike/` holds the toolchain's first use: an embind module
(`spike_module`) and one Skia translation unit (`skia_unit`,
`src/core/SkPath.cpp` with the wasm_release's defines), both `manual`
since the SDK is optional in the checkout, and `spike_test`, which
serves the module over a local HTTP server (an ES-module loader fetches
its `.wasm`) and reads its exports' results from headless Chrome's DOM
dump -- the host's Chrome, or `--test_env=CHROME=` (the pinned Chrome for
Testing, `@chrome`, never returns from `--dump-dom` on this host; the tool's
tests drive it over DevTools instead).

```
# A wasm module builds for a variant of the web build (wasm.bzl: the
# module_platform flag names the wasm_platform; CanvasKit's here, an embind
# module without LTO like this one).
bazelisk build -c opt --//engine/src/flutter/build/bazel/web:module_platform=//engine/src/flutter/third_party/canvaskit:canvaskit //engine/src/flutter/build/bazel/toolchains/emscripten/spike:all
bazelisk test -c opt --//engine/src/flutter/build/bazel/web:module_platform=//engine/src/flutter/third_party/canvaskit:canvaskit //engine/src/flutter/build/bazel/toolchains/emscripten/spike:spike_test
```

Against `out/wasm_release`: the Skia unit's compile line carries every
flag and define GN's does, in GN's order but for the per-target `-Werror`
(copts.bzl's class) and the include directories' spelling; the module's
link line is GN's skwasm link in GN's order (the module's flags, the
compiler config's, the optimized build's, the libs), plus the relative
sysroot and Bazel's `-o` first. The module loads and runs in Chrome,
5 of 5.

### The macOS toolchains

GN's `//build/toolchain/mac:clang_arm64` and `clang_x64` (a Mac host,
`tools/gn --mac --mac-cpu <cpu>`), assembled from the same pieces
(`toolchains/macos_toolchain.bzl`; `cc_toolchain_config.bzl` under `os =
"mac"`): the checkout's clang for the Mac (`@clang_mac_arm64`,
`@clang_mac_x64`: `buildtools/mac-<cpu>/clang`, the Linux package's version,
whose driver links with its own `ld64.lld` by default, as GN's does), the
macOS SDK of the host's Xcode as sysroot (`@macos_sdk`), the engine's
libc++ as everywhere, and `--target=<cpu>-apple-macos -arch <cpu>
-mmacosx-version-min=12.0.0`. Four toolchains, since a Mac of either CPU
builds for either (`macos_arm64_clang`, `macos_x64_clang`, and the two
cross ones); the platforms `toolchains:macos_arm64` and `:macos_x64` name
the CPU built for, and a Mac's own build needs no `--platforms`. Every
target of theirs is `target_compatible_with` macOS, so a wildcard build on
Linux skips them without fetching a clang the checkout there has not -- and
the Linux and Android toolchains' targets are compatible with Linux and
Android alone for the same reason the other way round: a Mac's checkout has
neither the Linux clang nor the Debian sysroots (DEPS syncs them under
`download_linux_deps`), and its wildcard build skips them. The rule is
general: a toolchain's files are configured for its target platform when
it is used, so each toolchain's targets name that platform's OS.

The iOS toolchains are GN's `ios_clang_arm` (a device), `ios_clang_arm_sim`
and `ios_clang_x64_sim` (the simulator; `tools/gn --ios [--simulator
[--simulator-cpu <cpu>]]`) the same way (`toolchains/macos_toolchain.bzl`'s
`ios_clang_toolchain`; `cc_toolchain_config.bzl` under `os = "ios"`: the
Mac's flags less the desktop's stack protector, search paths, rpaths and
`-pie`, `-Os` when optimized): the same clang over the iPhoneOS or
iPhoneSimulator SDK of the host's Xcode, `--target=<cpu>-apple-darwin -arch
<cpu>` and `-miphoneos-version-min=15.0` or `-mios-simulator-version-min=15.0`
(`build_defs/cc/apple.bzl`'s `IOS_DEPLOYMENT_TARGET`). The platforms
`toolchains:ios_arm64` (a device), `:ios_sim_arm64` and `:ios_sim_x64` carry
the environment as a constraint of their own (`build/bazel:ios_environment`,
`ios_device` or `ios_simulator`: GN's `use_ios_simulator`, which the
toolchains resolve by and the generated files select on through
`ios_simulator_enabled`), each with its runtime modes; six toolchains, from
either Mac; their files are compatible with iOS, and a Mac runs a
simulator build's binary under `xcrun simctl spawn`
(`toolchains/tests:ios_cc_toolchain_smoke`). The Swift rule picks the SDK,
the triple (`<arch>-apple-ios15.0[-simulator]`) and the Swift libraries'
directories from the same constraints.

`@macos_sdk` (`build_defs/repositories/macos_sdk.bzl`) runs `xcrun --sdk
macosx` and lays a *view* of the SDK it names -- `MacOSX.sdk/` with the
SDK's entries symlinked, `System/Library/Frameworks` as a directory of the
frameworks' symlinks without `Ruby.framework`, which holds the SDK's one
symlink cycle -- and the same for the iPhoneOS and iPhoneSimulator SDKs
(`iPhoneOS.sdk/`, `iPhoneSimulator.sdk/`; `:ios_sdk`, `:ios_simulator_sdk`
and their `_view` markers; `IPHONEOS_*`, `IPHONESIMULATOR_*` and
`IOS_SDK_VERSION` in `sdk.bzl`), optional on a Mac without them. The toolchain passes the view as `-isysroot` (GN's and
Apple's spelling; a `sysroot` feature of the toolchain's own replaces
Bazel's `--sysroot=`), and its `usr/include`, `usr/lib`, `Frameworks`,
`SubFrameworks` and `SDKSettings.*` are directory inputs of every compile
and link, tracked by content like the Linux sysroot's: an Xcode update
changes the actions' keys, and a remote cache would see the SDK as an
input rather than as an assumption about the executor. `DEVELOPER_DIR`
selects the Xcode as it does for `xcrun`; without it the repository
watches `xcode-select`'s link and the chosen Xcode's `version.plist`.
`@macos_sdk//:sdk.bzl` records the paths and versions found. Off macOS the
repository is empty.

The flags are those of a `tools/gn --mac --unoptimized` build's command
lines: `-fstack-protector-all` where Linux has
`-fstack-protector --param=ssp-buffer-size=8 -pipe -pthread`;
`-Wunguarded-availability` and -- `tools/gn` sets
`allow_deprecated_api_calls` on a Mac -- `-Wno-deprecated-declarations`
among the warnings (`copts.bzl`'s macOS lists); `-stdlib=libc++` after the
C++ flags; `-fobjc-call-cxx-cdtors` for Objective-C++, the one
toolchain-wide Objective-C flag (ARC and the selector checks are a
target's, `MACOS_CFLAGS_OBJC`); `_DEBUG` without `_GLIBCXX_DEBUG`; `-g2` in
every mode and `-Wl,-dead_strip` in opt (symbol_level is 2 on a Mac);
links with `-nostdlib++ -Wl,-search_paths_first` and the three rpaths of
`mac_dynamic_flags`, executables with `-Wl,-pie` and the
`@executable_path/Frameworks` rpath of GN's `link` tool. Where GN has
`-fdebug-prefix-map=<checkout>/engine/src/=`, these have
`-ffile-compilation-dir=.`: the directory a compile records in debug
information is `.`, the execution root, which the sources' names are
relative to. On Linux Bazel gives a compile `PWD=/proc/self/cwd` and
clang records that, the same from every sandbox and worker; a Mac has no
`/proc`, and without the flag each compile there records its own sandbox
-- in the object, in the debug map of whatever links it, in the dSYM --,
a path that is gone when the compile ends, and no two builds of an
object are the same file. Left out: `-L.`, the GN output directory.
Three things differ in kind from the Linux toolchains: Bazel's
own link features take their Mach-O forms (`target_libc = "macosx"`: an
alwayslink library is `-force_load`ed, rpaths say `@loader_path`, and the
archive action speaks libtool -- `-static -o` -- so the package's
`llvm-libtool-darwin` stands where GN runs `llvm-ar rcs`, writing the same
BSD archives with a symbol table); there is no `--start-lib` -- ld64 has
none -- so a library is its archive and an alwayslink one (a GN
source_set) is linked whole, which is GN's list of its objects again; and
Objective-C sources go through `flutter_objc_library`
(`build_defs/cc/objc_library.bzl`: `cc_library` takes none, and Bazel's
`objc_library` adds mode flags of its own, `-Os` in opt among them), for
which the toolchain has the `objc-compile`/`objc++-compile` actions on a
Mac alone. Like a `cc_library` the rule has the `compilation_outputs`
output group, its objects, which is what the lint's compile database asks
a build for (`compile_commands.py --build`: the compiles, and with them
the Swift-generated headers those sources include, and no link); the
rule's test, `objc_library_test` beside the smoke test, holds it to that.
libc++abi leaves out `cxa_thread_atexit.cpp` on Apple platforms as GN
does.

```sh
bazelisk test //engine/src/flutter/build/bazel/toolchains/tests:macos_cc_toolchain_smoke_test   # on a Mac
```

The smoke test checks C++20, the engine's libc++ (`__fl`), the SDK with
GN's deployment target (`__MAC_OS_X_VERSION_MIN_REQUIRED == 120000`), no
exceptions or RTTI, C, and Objective-C++ through `flutter_objc_library`
with ARC against Foundation (a C++ member's constructor and destructor run
inside an Objective-C object). On a Mac, its first run: 16.8 s
wall -- the SDK view fetched (`xcrun`, ~300 symlinks), 4,772 targets
analyzed, libc++, libc++abi, googletest and the test compiled, 84 actions
in the darwin sandbox -- 7/7; a no-op rerun 0.3 s; `-c opt` 17.6 s, the
`.mm` compiled with `-O2 -g2` and nothing of Bazel's. The command lines
are GN's flags in GN's order but for a target's own, which Bazel puts
after the toolchain's.

The converter speaks macOS: `is_mac` (and `is_apple`,
which derives from it) is a platform condition, rendered as `select()`s on
`@platforms//os:macos` as `is_android`'s and `is_wasm`'s are, so the
darwin branches of every converted file are in the generated BUILD files
(fml's `platform/darwin/`, the shell's `//flutter/shell/platform/darwin`
dependency, Skia's Metal backend when its repository converts on a Mac);
`is_ios` the same since the iOS port (`@platforms//os:ios`; `is_apple` is
`is_ios || is_mac`), with what the iOS branches read given a Bazel-side
meaning: `use_ios_simulator` is the platforms' environment setting,
`ios_platform_path` and `ios_sdk_path` a `@macos_sdk` constant per
environment (a reference per case of the predicate, `GnPredicateCases`),
`darwin_target_arch` and `darwin_target_sim` the Swift triple's parts (a
string that expands several conditional variables is a value per
combination), the deployment targets `15.0`. The arguments tools/gn passes
for a Mac or for iOS alone (`allow_deprecated_api_calls`, `skia_use_metal`;
iOS's `skia_use_gl` off, no Vulkan) are formulas over the OS beside the
web's (`perTargetOsArguments`). The files both Apple shells reach
(darwin/common, darwin/graphics, the darwin group) are converted under
`is_ios || is_mac` (a manifest condition may be a disjunction), the Metal
backends under `impeller_enable_metal`, and the iOS shell itself
(`shell/platform/darwin/ios`: Flutter.framework for a device or the
simulator, its xcframework) under `is_ios`; Impeller's shaders macro builds
each backend under its setting (iOS has Metal alone, with `--metal-ios`). A GN target's `.m` and `.mm`
sources go to a `flutter_objc_library` beside its `cc_library` or test,
`<name>_objc` -- the same headers, flags, defines and dependencies, the
target's `cflags_objc`/`cflags_objcc` (one list, `MACOS_CFLAGS_OBJC`
under `is_mac`) besides, alwayslink as the target is, compatible where the
sources are listed -- which the target depends on under the same
conditions; a target with Objective-C flags and no Objective-C sources
gets neither, as GN applies them to no compile. And the host itself is a
repository,
`@host_platform//:host.bzl` (`HOST_OS`, `HOST_CPU`, their constraints,
`HOST_PREBUILTS`, `HOST_DART_SDK`, `HOST_CLANG`), from which
`build/bazel`'s `host_toolchain` group takes the host's CPU -- an
Apple-silicon Mac is its own host, where x86_64 was assumed.

### The Windows toolchain

GN's `//build/toolchain/win:clang_x64` (a Windows x64 host) is a toolchain
of another kind, with a configuration of its own
(`toolchains/windows_toolchain.bzl`): its command lines are MSVC's
(`clang-cl /c ... /Fo`, `lld-link /OUT:`, `llvm-lib`), none of the legacy
features Bazel adds to a GCC-like toolchain applies, and the configuration
states every flag itself, the mechanical ones included
(`no_legacy_features`). The pieces are GN's:

- the checkout's clang for Windows (`@clang_windows_x64`:
  `buildtools/windows-x64/clang`, the other packages' LLVM, every tool a
  program of its own with `.exe` in its name);
- the Visual Studio package depot_tools unpacks into a Windows checkout
  (`@win_toolchain`, `build_defs/repositories/win_toolchain.bzl`):
  Microsoft's compiler headers and libraries and the Windows SDK, found
  through depot_tools' `win_toolchain/data.json`, a copy of which GN's
  `vs_toolchain.py` reads. The repository's root is the package's, and
  the tools take it as `/winsysroot`, as GN's compiles do. GN's links get
  the libraries from `LIB`, in an environment file its link wrapper
  reads; a Bazel action has no such file, and lld-link's `/winsysroot:`
  finds the same directories;
- Microsoft's C++ library and C runtime, linked statically (`/MT`,
  `/MTd`), as in GN's build: the engine's libc++ is not built for Windows
  (BUILDCONFIG.gn's `use_flutter_cxx`).

The flags are the ones GN passes to every target of its Windows build: the
defines of `//build/config/win` (Windows 10, `UNICODE`, `NOMINMAX`,
`WIN32_LEAN_AND_MEAN`) and of the runtime library (`_HAS_EXCEPTIONS=0`);
`/GS /FS /guard:cf -m64`; the Windows `default_warning_flags`;
`/std:c++20` and `/GR-`; the modes' (`-c dbg`: `/Od /Ob0 /RTC1 /Z7 /MTd
-D_DEBUG`; `-c opt`: `/O1 /Ob2 /Oy- /Gw /Oi /Z7 /MT -DNDEBUG`); the links'
(`/DEBUG` in every mode, since Windows keeps its symbols in a PDB;
`/INCREMENTAL /DYNAMICBASE:NO` unoptimized, `/OPT:REF /INCREMENTAL:NO
/DYNAMICBASE` optimized; the delay loads; `/SUBSYSTEM:CONSOLE,10.0`) and
the twenty system libraries of `//build/config:default_libs`. `copts.bzl`
has the Windows branch of the per-target lists; there `/WX` is
`//flutter:config`'s, first-party code's alone. The headers a compile read
come from GN's `/showIncludes:user`, which Bazel parses; a compile's, a
link's and an archive's arguments go through response files. The
librarian is `llvm-lib` where GN runs `lld-link /lib`: lld-link becomes
the librarian only when `/lib` is its first argument, and an action's
arguments are all in the response file.

Link-time optimization on Windows is ThinLTO or nothing, as in GN:
`//build/config/compiler:win_thin_lto` is a default config of an optimized
Windows build (BUILDCONFIG.gn: `is_win && !is_debug`) whose one flag,
`-flto=thin` on the compiles, is there when `tools/gn` set both
`enable_lto` and `use_thin_lto` -- CI's profile and release builds, whose
flags have `--thin-lto`; the recipe turns LTO off in a presubmit -- and the
link has no flag for it: lld-link meets bitcode objects and does the rest.
The toolchain has the config as the feature `win_thin_lto`: on in `-c opt`
with the build's two settings (`build/bazel:lto` and `:thin_lto`), off in
every other build. It is a feature, and not flags of the mode, so that a
target can be built without, as GN's config is one a target can remove:
`features = ["-win_thin_lto"]`. GN has one such target, the Khronos Vulkan
loader's DLL: BUILDCONFIG.gn's `shared_library` template takes the config
off it by label, because lld-link can hang while it writes the PDB of the
loader's ThinLTO build. The converter reads the label there and writes the
feature off into the loader's build file (`tools/gn_to_bazel`'s
`buildconfig.dart`), and does the same for a target whose own block removes
the config. The feature has a name of its own because `thin_lto` is a name
the C++ rules read: with a feature of that name on they plan the LTO
backend as separate actions, for which this toolchain has no tools.
`toolchains/tests:windows_lto_test` reads the command lines: a small
program's in each kind of build, a library's with the feature off, and
those of the loader's own library.

A compile's response file is the one place where the compiler's name
matters. Bazel writes it by GCC's rules whatever the compiler is -- a
space, a quote or a backslash inside an argument stands behind a backslash
-- and clang-cl reads a response file by Windows' rules, where a backslash
before a space says nothing: an argument with a space in it arrives in
pieces. No compile of the port had one until ANGLE's Direct3D backend, whose
public config defines a braced list of DLL names
(`ANGLE_PRELOADED_D3DCOMPILER_MODULE_NAMES={ "d3dcompiler_47.dll", ... }`)
for everything that links ANGLE, 236 compiles of GN's Windows build, 74 of
them the engine's own. GN's compiles have no response file; without one a
Bazel compile's command line, 14,600 characters at its longest so far, has
Windows' limit of 32,767 ahead of it. The driver settles how it reads the
file before it reads it, by its own name or a `--driver-mode=cl` on its
command line, and reads by GNU's rules otherwise; so the same program
under its GNU name (the package's `clang.exe` and `clang-cl.exe` are the
same bytes), with `--driver-mode=cl` first among the file's arguments,
reads what Bazel wrote and is clang-cl from there on. Both Windows
toolchains run the compiler that way (`toolchains:windows_x64_clang` and,
from Linux, `toolchains:windows_x64_clang_cross`): first on trial beside
ones that ran clang-cl by its own name, named with `--extra_toolchains` by
CI's probe for the suites it tried (`ci.md`), and the registered ones since
a Windows machine and its workers compiled with one.
`toolchains/tests:windows_response_file_test` is a compile with such
defines, a space, a quote and a backslash in them. GN's own compiles run
clang-cl by its name. With the Linux package's compiler, whose two names
are links to one program, an object came out the same byte for byte under
either name; an object's debug information records the path of the program
that compiled it, and the Windows package's two names are two files.

A shared library is a DLL with its import library (`<name>.dll.if.lib`)
and its PDB (`<name>.pdb`). Those are the names of Bazel's link; GN's link
names the two after the DLL, whole (`<name>.dll.lib`, `<name>.dll.pdb`),
and under those names an archive and a build directory carry them:
`flutter_shared_library` declares a target under each of GN's names whose
one file is the link's (`build_defs/cc/shared_library.bzl`). A link writes
the path of its PDB into the binary, for a debugger to find the file by.
Here that is the file's name without a directory -- for a DLL the name GN
gives the file (`/PDBALTPATH:<name>.dll.pdb`, from the DLL's target), for
an executable the PDB's own (`/PDBALTPATH:%_PDB%`, the configuration's
`pdb_name`) -- where lld-link's default, and so GN's, is the absolute path
on the machine that linked, which under Bazel is a sandbox's or a remote
worker's. The one difference from GN's link that is made on purpose; a
debugger that does not find the path looks for the name beside the binary,
in either build. (The time of the link, which lld-link also writes into a
binary, is each link's own in both builds.) A module definition file names
its exports where the GN
target has one among its sources: GN's link takes it as `/DEF:`, and so
does the DLL's here (the configuration's `def_file`, from `cc_binary`'s
`win_def_file`, which `flutter_shared_library` sets). A resource script
among its sources is compiled and linked into the DLL: GN's toolchain
compiles it with the Windows SDK's `rc.exe`, a program of a Windows host;
here `windows_resource` (`build_defs/cc/windows_resource.bzl`) does, in
two actions with programs the clang package has on either host -- the
toolchain's compiler as the preprocessor (its flags of a C compile, the
include directories and defines of the library's dependencies,
`RC_INVOKED`, and `_WIN64` undefined, as Microsoft's compiler leaves it:
the DLL GN builds on a CI machine describes itself as 32-bit), then
`llvm-rc` (`toolchains:llvm_rc`, the builder's own) on
what it wrote -- and the DLL's link takes the `.res` among its inputs.
Two DLLs have a script: SwiftShader's driver (its version information and
a dialog), and the Khronos Vulkan loader, whose script an action of its
build writes from a template of the tree -- the action is the rule's
script there. What GN's build and this one leave in each is set
side by side on a CI machine, the one place that has both, by the probe's
`resources` stage (`ci.md`): the driver's two resources came out the same,
byte for byte.

**A snapshot's DLL.** The delay loads are a feature of their own,
`delay_loads`, as GN has them in a config of their own
(`//build/config/win:delay_loads`: four DLLs a binary loads at their first
use). lld-link pulls its delay-load helper in for any `/DELAYLOAD`, the
helper needs the C runtime and kernel32, and a DLL that links neither has
to be linked without the flags: GN's target removes the config, a target
here turns the feature off (`features = ["-delay_loads"]`). There is one, a
profile build's `libvmservice_snapshot.dll`: the VM service isolate's AOT
snapshot, which the engine opens beside the executable. GN's
`flutter_snapshot` template makes it in three steps
(`build/dart/internal/flutter_snapshot.gni`): gen_snapshot writes the
snapshot as assembly; clang-cl compiles the assembly by itself, through
`build/raw_command.py` -- the target's triple, `/c`, the object's name, and
none of the flags a compile of the build has (the toolchain's own tool for
an assembly source of an x64 target is Microsoft's assembler); and the
object alone is linked into the DLL, `/NOENTRY` and with the config
removed. Here the second step is `aot_assembly_object`
(`build_defs/dart/flutter_snapshot.bzl`), the same command with the cc
toolchain's compiler, and the third a `cc_binary` of the object
(`shell/vmservice`). `toolchains/tests:windows_snapshot_test` reads the
command lines: the object's and the link's, of the VM service's own targets
and of a small assembly's, and an ordinary link's, which has the four
flags. `toolchains/tests:windows_snapshot_library_test` opens the small
assembly's DLL as the engine opens the VM service's (`fml::NativeLibrary`)
and reads a word through the name the assembly exports. Linked with the
delay-load flags after all, that DLL does not link: lld-link is left
without `RaiseException`, `LoadLibraryExA` and the rest of what the helper
calls.

**The order of a link.** A library with `alwayslink` (a GN source_set) is
linked whole (`/WHOLEARCHIVE:`), at the place Bazel gives it: after every
file and library that depends on it. GN lists a source_set's objects where
its walk of the dependencies first meets the target, which for a library
that many targets use is early. The two links hold the same objects; what
differs is the order in which the static objects of different files are
constructed, and with it the reverse order in which they are destroyed when
a program ends. One place of the engine's Windows code depended on it.
`fml` keeps a table of its directory handles, a static object of
`fml/unique_fd.cc`, and every handle's release looks into it; the shader
cache's static objects (`common/graphics/persistent_cache.cc`) own
directory handles to a program's end. In GN's order the table is
constructed before them and destroyed after them. In Bazel's it was
destroyed first: on a CI machine the tests of four suites that make a
`Shell` ended well, and their programs then ended with an access violation
(`ci.md`). `fml`
constructs the table in the library's initialization segment since
(`#pragma init_seg(lib)`), ahead of every ordinary static object in any
order of a link. `toolchains/tests:windows_static_handle_test` is that
order's test: a program whose own static object -- of the first file of the
link -- owns a directory handle to its end.

The platform is `toolchains:windows_x64`, with its runtime modes; the
toolchain `windows_x64_clang`, whose every target is incompatible off
Windows; its test `toolchains/tests:windows_cc_toolchain_smoke_test`, a
`cc_test`, which Windows starts without a launcher. The tool
repositories of a Windows host hold `.exe` programs under the labels the
rules name on every host (`@cpython3//:bin/python3`,
`@dart_sdk_windows_x64//:bin/dart`): their overlays alias each label to
the program.

**Windows on arm64.** GN's `--windows-cpu arm64` builds are made on an x64
machine, by `//build/toolchain/win:clang_arm64` with `clang_x64` for the
build's own tools. Here: the platform `toolchains:windows_arm64` and the
toolchain `windows_arm64_clang` -- the same compiler, package and flags,
with what GN's two toolchains differ in (`windows_toolchain.bzl`'s
`_GN_CPUS`):

- `--target=arm64-windows` where x64 has `-m64`;
- `/MACHINE:ARM64` and the package's arm64 libraries for a link;
- a link that is not optimized is as an optimized one's in two flags,
  `/INCREMENTAL:NO` and `/DYNAMICBASE`, where x64's is incremental and
  without address space layout randomization (`//build/config/win`: the
  x64 flags are not for arm64);
- an assembler, clang-cl itself, for a source the preprocessor reads first
  (`.S`: libpng's NEON file), with the target's defines and include
  directories and, of the flags, the `compiler` config's own, as GN's
  `asm` tool has them. Two words more than GN's: `/showIncludes:user`,
  since Bazel tracks the headers an assembly reads, and `/winsysroot`,
  where GN's tool finds the package through its environment. An x64 target
  assembles nothing: GN's tool there is Microsoft's `ml64.exe`.

The build's own tools (flatc, impellerc, the shader archiver, the wrapped
Dart build's host `gen_snapshot`, which the engine's archive ships) are the
exec configuration's, the x64 toolchain's; GN builds them in the build's
own mode, Bazel optimized, as in every cross build here. The target's
prebuilt Dart SDK is `@dart_sdk_windows_arm64` (what
`dart-sdk-windows-arm64.zip` holds); nothing of it runs on the machine that
builds. `toolchains/tests:windows_cpu_test` reads the four differences in
the command lines of a small program, for both CPUs.

Two things are not as GN has them. GN's arm64 build also links
`vulkan-1.dll`, `vk_swiftshader.dll` and `VkICD_mock_icd.dll`, which
ANGLE's Vulkan groups name; no archive of these builds holds them. This
build links none of the three for arm64: the first two it makes as the
data of a program that opens them, `flutter_tester_opengles`, which GN
has for its host toolchain alone and an arm64 build has not; the mock ICD
it links for no CPU. And ANGLE has no OpenGL backend on arm64 Windows
(`angle.gni`), which brings one of its configs to a target along two ways
under different conditions: on x64 the compiles of ANGLE's own libraries
and of what is built against them, the Windows embedder first, name
`/wd4530` twice, where GN, which applies a config once, names it once.

**From a Linux host.** `toolchains:windows_x64_clang_cross` is the same
configuration with the Linux package's programs (`@clang_linux_x64`:
`clang-cl`, `lld-link` and `llvm-lib` are names of the one LLVM on every
host), for a Linux x64 machine that has Microsoft's headers and libraries
in a directory laid out as `/winsysroot` wants it
(`VC/Tools/MSVC/<version>`, `Windows Kits/10/Include` and `Lib`). The
build fetches nothing of Microsoft's, whose files are Microsoft's to
license; whoever has such a directory names it:

```sh
bazel build --config=windows_cross \
    --repo_env=FLUTTER_BAZEL_WINSYSROOT=/path/to/winsysroot \
    //engine/src/flutter/build/bazel/toolchains/tests:windows_cc_toolchain_smoke_test
```

`--config=windows_cross` is the Windows platform, that toolchain (which
nothing registers) and no `--force_pic` (`--config=windows_arm64_cross` the
same for arm64, with `windows_arm64_clang_cross`; a link then wants the
package's arm64 libraries in the directory); the variable makes
`@win_toolchain` that directory on any host. The actions are the Windows
build's -- the flags, the response files, `/winsysroot` for compiles and
links -- so a change to the Windows build can be compiled and linked
before a Windows bot sees it. Nothing built this way runs on the host:
the tests are the bots'. A Linux file system tells `Fileapi.h` from
`fileapi.h`, which Windows does not: the directory needs a link for
every spelling the sources and the library lists use that its files do
not have (in the engine's sources `<Fileapi.h>` and `<Windowsx.h>`,
among GN's default libraries `Rpcrt4.lib`, among Skia's `Ole32.lib`,
`OleAut32.lib`, `FontSub.lib`, `User32.lib`, `Usp10.lib` and
`OpenGL32.lib`, the Vulkan loader's `Cfgmgr32.lib`), beside the ones
Microsoft's own headers use of each
other.

This is a port under way, written without a Windows machine but CI's
(`ci.md`, "Windows: a probe, and a port's first step") and compiled and
linked from Linux as above. The generated BUILD files have Windows
branches where the converter's port has reached
(`tools/gn_to_bazel/README.md` has the list: from fml and testing, for
`fml_unittests`, to the first suites over the Dart runtime and
SwiftShader's Vulkan driver); ICU's, zlib's and boringssl's overlays have
their Windows flags; the wrapped GN build of the Dart VM has its Windows
branches, and CI's Windows machines build it (`docs/wrapped_gn_builds.md`);
and a build that asks for it compiles on the RBE instance's Windows
workers (`ci.md`). What is not there: nothing assembles (GN runs the
package's `ml64.exe`); of the
test rules' launchers the gtest-parallel one and the script tests' have a
Windows form (`docs/engine_tests.md`, `build_defs/testing`); and a
checkout that builds with an installed Visual Studio in place of the
depot_tools package is not supported. On
another host the package's repository is empty; an analysis for the
Windows platform works there, with the Windows clang package fetched like
any tool repository the checkout lacks.
