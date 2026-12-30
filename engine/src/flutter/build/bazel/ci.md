# The engine's CI on Bazel

How a LUCI builder builds and tests the engine with Bazel through the
unchanged `engine_v2` recipe, what that costs, and what a recipe change would
buy. Everything here lives in this repository.

## What the recipe does, and where this repository gets a word in

The `engine_v2/builder` recipe (flutter/recipes, `recipes/engine_v2/builder.py`
and `recipe_modules/build_util`) builds one build of a builder file
(`ci/builders/<name>.json`) in a fixed sequence, every step of which runs a
file of this checkout:

1. `gclient sync` of the checkout with the build's `gclient_variables`, into
   the bot's persistent `builder` cache (bot_update cleans untracked files,
   not ignored ones; `clobber` wipes the cache).
2. `python3 flutter/tools/gn <the build's gn flags>` (plus `--no-goma --no-rbe`
   for an official build, `--no-lto` under the `no_lto` property,
   `--rbe-server-address=...` with `--rbe`, `--gn-args=engine_version=...` on
   the monorepo project).
3. `<checkout>/third_party/ninja/ninja -C out/<config> [-j N] <ninja targets>`.
4. The build's `tests`: `[language] <checkout>/<script> <parameters>`, from
   `engine/src/flutter`, with `FLUTTER_LOGS_DIR` and the step's `env`;
   `testing/run_tests.py --variant <dir> --type ...` among them.
5. The build's `generators` (scripts over `out/<dir>`), then its `archives`
   (files under `out/<dir>/zip_archives/...`, uploaded to a GCS prefix the
   `realm` picks), then a CAS archive of `out/<name>` for the global steps.

Steps 2 and 4 are scripts of this repository; step 3 runs whatever
`build.ninja` step 2 left in the directory. That is enough:

- **`tools/gn --bazel`** writes no GN build. It looks the flag list up in
  `build/bazel/builds.json` -- the converter's table of every build of the
  builder files, with the Bazel configuration (`ci/builders/configs.bazelrc`)
  and install target (`ci/builders/BUILD.bazel`) each amounts to -- and writes
  into the build directory a `build.ninja` with one edge, which runs
  `bazelisk run --config=<name> //engine/src/flutter/ci/builders:<name> --
  <dir>` (the build's install: what its ninja targets build, laid into the
  directory as GN lays it), and a phony edge per ninja target of the build, so
  that the recipe's `ninja -C out/<dir> <targets>` is satisfied by that one
  run. Beside it goes `bazel.json`: the configuration, the Bazel suites of the
  build's test types, the paths.
- **`testing/run_tests.py`** reads `bazel.json` when it is there and runs each
  `--type` as `bazelisk test --config=<name> <the type's suites>` -- the
  suites `ci/builders/BUILD.bazel` already declares per builder (the C++
  suites of the `engine` type, the Dart tests on flutter_tester, the packages'
  `dart test`s, the Java tests, ...). A test executable a step runs from the
  build directory is `run_tests.py --type binaries` in a Bazel build: the
  Bazel test of the same executable. A `--type` the build runs no Bazel test
  for is an error, not a silent pass.
  With the recipe's `--logs-dir` the test command also writes its build
  events to a temporary file (`--build_event_json_file`), and the logs of
  the test runs Bazel reports there as failed are copied into the directory
  CI uploads. The step's exit status is Bazel's, whatever becomes of the
  copy.
- **The builder files** carry `--bazel` among each build's flags (and
  `--no-rbe` in place of `--rbe`, so the recipe starts no reproxy -- Bazel
  speaks to RBE itself, for a build whose flags then say `--bazel-rbe`
  (below) -- with `use_rbe: true` kept among the gclient
  variables for the reclient and cfgs the wrapped GN builds' compiles use,
  and `download_bazelisk: true`). The Linux engine builders build this way
  themselves, in
  place: cocoon admits a new `.ci.yaml` target only as `bringup: true`, which
  never runs in presubmit, so a build that is to be tested on a PR has to be
  an existing builder's. A `<file>_bazel.json` variant beside an original is
  still accepted and checked the same way. The
  converter refuses a build with `--bazel` that has no configuration or
  install, and a variant's build that is not, infrastructure flags apart, a
  build of the original -- which is what `tools/gn --bazel` would refuse on
  the bot.
- **bazelisk** comes from `DEPS` under the gclient variable
  `download_bazelisk` (off by default; the Bazel builds set it), as the
  CIPD package `infra/3pp/tools/bazelisk`; it fetches the Bazel release
  `.bazelversion` names. A developer's own bazelisk on `PATH` serves too.
- **The edge runs the install through `bazel_ci.py install <dir>`**, which
  reads `bazel.json` and starts bazelisk with every inherited file
  descriptor above stderr closed. ninja learns that a console-pool command
  is done when every holder of a pipe it hands the child has closed it; the
  Bazel server the client starts inherits what the client has and lives on
  after the command (its idle timeout is hours), and ninja waited on it --
  the first end-to-end run hung after a finished install. A shell loop over
  `exec N>&-` did the same on a host whose `/bin/sh` is bash; the bots' is
  dash, which has no descriptors above 9 (`exec: 10: not found`, the first
  presubmit run), and Python's `close_fds` has no such limit.
- **The recipe's `--no-lto`.** cocoon sets the `no_lto` property on the
  engine builds of a presubmit -- on every one, a release builder's or not
  (all 127 engine drones of one presubmit run carried it) -- and the recipe
  appends `--no-lto` to the flags; a build whose own flags lack it matches
  without it and runs with LTO off
  (`--//engine/src/flutter/build/bazel:lto=false` after its configuration,
  in the install and the tests alike: `bazel.json`'s `options`). So no
  presubmit builds with LTO, full or thin: the LTO builds, the `--thin-lto`
  builds of `linux_host_engine_test` among them, run in postsubmit alone.
- **One output root for the install and the tests.** `run_tests.py` runs
  its Bazel commands from `bazel.json`'s recorded startup and build options
  rather than recomputing them: computed again from the checkout root they
  landed two directories above it (`repo_root` of a root), and the tests
  rebuilt the build in a second output root -- outside the bot's cache,
  25 GB under a developer's home.
- **Bazel's state** -- the output root, bazelisk's download, the disk cache
  -- lives, on a bot, in the task's temporary directory (`TMPDIR`, which the
  recipe engine sets for every step; swarming removes it with the task).
  The Bazel commands themselves are given another `TMPDIR`, a directory
  beside the output root, not the task's, which holds it: Bazel hands its
  `TMPDIR` to the actions it runs on the bot and its sandbox makes that
  directory writable, so under the task's a local action could write into
  the output root -- a browser's font library did, into the fetched runtime
  sysroot that the tests on the workers take as input
  (`bazel_environment`; `docs/web_tests.md`, "On CI").
  Nothing under
  the checkout outlives a build: the recipe force-mounts the `builder`
  cache at the start of every build (`repo_util`: `mount_cache('builder',
  force=True)` clobbers it and downloads a fresh checkout from CAS), and
  an output root left under the checkout made the next build's clobber
  take an hour (the first presubmit runs). A developer's state goes under
  the checkout's `.bazel_ci/` (ignored by git and, through `.bazelignore`,
  by Bazel's own `//...`), with a disk cache capped at
  40 GB, because a developer runs a builder file's builds one after another
  in one checkout and the flags that tell them apart (asan, unoptimized,
  dart_debug) reach the exec configuration, whose output directory does
  not spell them -- without the cache each switch rebuilds the host tools
  (10 minutes between `ci/host_debug` and a second `ci/host_debug_unopt`
  on 10-31). `BAZEL_CI_HOME` overrides the location. A bot's disk cache is
  the task's too (`--disk_cache=<TMPDIR>/bazel_ci/disk_cache`), and its repo
  contents cache is off (test.dart's shards, one command each, run without
  a disk cache at all: `docs/framework_tests.md`). The root `.bazelrc` keeps both in the home
  directory, which is the place for a developer's: a Mac bot's home is
  years old (the try pool on 11-22: 188 Macs, first seen 3.8 years ago at
  the median, with 200 GB to 1.8 TB free; of 404 Linux bots 364 were VMs
  less than a day old and 16 older than a month), Bazel collects either
  cache only in a server that has idled for
  five minutes, and a bot's exits after five idle minutes or with its task;
  and a build the infrastructure takes off RBE, an official one above all,
  would still read what earlier builds on its bot left there. Through the
  presubmits of 11-21 a bot's disk cache was the home directory's (see
  below; left as a bonus of the pool). What it gave in the
  presubmit of 11-21: of 40 Linux installs one found anything in it; of 41
  Mac installs 28 did, a median of 2,218 actions beside 3,046 from the
  remote cache -- the objects an earlier build had downloaded for the Mac's
  local links, which such a build now downloads again -- and at least two
  of the 41 took their Dart wrap from it, a minute or two each. Within a
  task the cache does what it did: a
  test step looks thousands of compiles up in the caches again and finds
  them there (5,060 in the test step of
  `mac_ios_debug_unopt_sim_arm64_extension_safe` on 11-21, every one from
  the disk cache; on a Linux bot, whose links run on the workers, they come
  from the remote cache, 7,188 in `ci/host_debug_unopt`'s). By their number
  they are the install's compiles, whose records of the toolchain's headers
  do not hold from one analysis to the next. The repository cache alone stays in the
  home directory: downloads by their sha256, checked when read. `--config=ci` (the
  root `.bazelrc`) keeps the output readable in a log and stamps the build
  (`--config=stamp`: the checkout's revision and content hash in
  shell/version, the frameworks' Info.plist and the Maven artifacts' names,
  read from git as `tools/gn` reads them; a build without it, a
  developer's, says forty zeros and does not depend on HEAD). A bot's Bazel
  server exits five minutes after its last command (`--max_idle_secs`):
  the recipe's process cleanup does not know the detached JVM, which would
  otherwise idle for hours into the bot's next task. A bot's sandboxes go
  to `/dev/shm` when it has 16 GB or more there (`--sandbox_base`): a bot's
  disk is a network one with a low metadata rate. With the sandboxes on it
  `ci/wasm_release`, whose 12,374 actions all ran on the 32-core bot, took
  85 minutes; with them in `/dev/shm` the same build took 12.0 and 12.6
  (GN's takes 8 to 10 there). And the symlink forests the sandboxes lay --
  and the stash Bazel keeps of them -- made removing an output root a
  matter of 20 minutes and more: 80 for the recipe's clobber of the builder
  cache in the second presubmit run, when Bazel's files still lived there
  (the web engine's orchestrator, which cocoon gives master's 120-minute
  timeout, not the PR's 240, ran out during the build that followed), and
  22 between the recipe's last step and the task's end after the 85-minute
  build, where the next run, its sandboxes in `/dev/shm`, had 9 seconds.
- **The install runs once per build.** The edge has no inputs ninja could
  compare, so `tools/gn --bazel` removes the previous run's
  `bazel_install.stamp` when it writes the directory; a second `ninja` in the
  same build is "no work to do", as under GN.
- **`icudtl.dat` is at the root of every install that links ICU**, as GN's
  `copy_icudata` lays it from `icuuc`'s dependency edge (the install's
  `flutter_tester` loads it from there without `--icu-data-file-path`).

The shared code is `build/bazel/bazel_ci.py` (`bazel_ci_test.py` tests it;
`tools/gn_test.py` covers the flag). The module runs under the recipe's
`python3` with the standard library alone.

The module has a third way in, for tests that are no build directory's:
`python3 flutter/build/bazel/bazel_ci.py test [--rbe]
[--prebuilt-engine[=<artifacts>]] [--screenshots] <bazel test arguments>`
is `bazelisk test
--config=ci` over the labels given, with the same output root, caches and
RBE options a build directory's commands have (`--rbe`: the host's, as
`--bazel-rbe` asks them of a build) and the failed runs' logs copied to the
recipe's `FLUTTER_LOGS_DIR`. With `--prebuilt-engine` the engine is the one
in `bin/cache` (`--config=prebuilt_engine`), which `bin/flutter precache`
lays first, with the artifact sets named (`=web`: the web SDK). In a pull
request's presubmit that engine has to be the commit's own, which is in
the try bucket's realm under the commit's revision: cocoon tells the
framework's shards so, the engine's test builders are told nothing, and
the module works it out as felt's copy step does (LUCI_CONTEXT's realm is
`flutter:try`: `FLUTTER_PREBUILT_ENGINE_VERSION` is the checkout's
revision and `FLUTTER_REALM` is `flutter_archives_v2`; in any other realm,
and off a bot, the tool's own choice stands). With `--screenshots` the web
engine's tests record their screenshots in their outputs
(`--//build_defs/web:record_screenshots`) and, once tests have run, passed
or not, the module sends them to Flutter Gold: `bazelisk run
//engine/src/flutter/lib/web_ui:send_screenshots -- --testlogs=<bazelisk
info bazel-testlogs>`, both under the test command's options
(`docs/web_tests.md`, "Screenshots for Flutter Gold"). The task's status is
the tests', or the sending's when the tests passed; a run that ended before
its tests ran sends nothing. The recipe's tester starts a
task as a script of the checkout with its parameters, so a builder file's
global test can be such a task: the web engine's suites are
(`docs/web_tests.md`).

A build's test step can be one as well, and one is: `ci/host_debug_unopt`
of `linux_unopt.json` ends with "Tests of the Bazel rules and scripts",
`bazel_ci.py test //build_defs:tests` -- the unit tests of the rules
(Starlark's own, and those of the scripts the rules run) and of the
scripts these steps run, this module's and the Windows probe's among them.
They build nothing of the engine and belong to no `--type` of
run_tests.py, so nothing else on a bot would run them; they run on the bot
itself, with the output root and caches the build's commands left.

### The sequence by hand

What a bot does, from `engine/src` of a synced checkout
(`download_bazelisk: true` in the `.gclient`'s custom vars, or bazelisk on
`PATH`):

```sh
python3 flutter/tools/gn --target-dir ci/host_debug_unopt --runtime-mode debug \
    --unoptimized --prebuilt-dart-sdk --asan --dart-debug --no-rbe --no-goma --bazel
../../third_party/ninja/ninja -C out/ci/host_debug_unopt flutter/tools/font_subset \
    flutter:unittests flutter/build/dart:dart_sdk flutter/shell/testing sky_engine
python3 flutter/testing/run_tests.py --variant ci/host_debug_unopt \
    --type dart,dart-host,engine,font-subset --engine-capture-core-dump
```

The first command writes `out/ci/host_debug_unopt/build.ninja` and
`bazel.json`; the second runs the Bazel build and install (the ninja targets
named are the builder file's, any of them: the one edge satisfies them all);
the third runs the four types' suites with `--config=ci_host_debug_unopt`.
`ninja -n` shows the command without running it.

The whole of both sequences (then the `linux_unopt_bazel.json` and
`linux_host_engine_bazel.json` variants, since folded into the originals), run
this way on a 24-core
workstation from a warm output root (10-31, before the GitHub run): every
`tools/gn --bazel`, ninja and archive step passed -- `ci/host_debug_unopt`'s
install 1,367 files, its `run_tests.py` 307 of 308 in 68 minutes (the one
failure is this workstation's GDK leaking under LSAN, a host finding from
before, not CI's image), `check_build_configs.sh`, the licenses build and
its test runner, `ci/host_debug`'s 67 files and six archives (36 minutes,
the GL wrap rerunning), `ci/host_release`'s archive, `verify_exported.dart`
(0 failing checks, with the recipe's `ENGINE_CHECKOUT_PATH`), `et stamp`.
Two steps of the originals are worth knowing when reading a run: `tools/
gn_test.py` wants `prebuilts/SDKs` for its `--ios` case unless
`LUCI_CONTEXT` is set (as it is on a bot; 6 of 6 with it), and the "test:
service protocol" step runs from `engine/src/flutter` with a path relative
to `engine/src`, where `test.dart` prints "Error launching shell" and exits
0 -- a silent no-op under GN too; the Bazel suite's
`//engine/src/flutter/shell/testing/vm_service:service_protocol_test` runs
the test for real, and so does the command from `engine/src`.

### Which builders build with Bazel, and where that stops

- With Bazel, in place: `linux_host_engine` (`ci/host_debug` and
  `ci/host_release`, their archives, and the global generators -- the
  symbol-export check, the API docs, the engine stamp), `linux_host_engine_ddm`,
  `linux_host_engine_test` (the three test builds, their `run_tests.py` types
  as Bazel suites), `linux_host_desktop_engine`, `linux_arm_host_engine`,
  `linux_arm_host_desktop_engine`, `linux_android_aot_engine` (and `_ddm`,
  `_size_exp`), `linux_android_debug_engine` (and `_ddm`), `linux_web_engine`
  (`ci/wasm_release`), `linux_android_emulator_tests` (the build's APK
  through the install, and `run_tests.py --type android` as the suite of
  three `flutter_android_device_test`s, each pushed to the emulator the
  recipe's `android_virtual_device` context boots before the step and run
  there whole, as `run_android_tests` did -- `docs/toolchains.md`, "Android"),
  `linux_clang_tidy` (each of its two builds lints itself -- the
  install of everything, then `ci/clang_tidy.sh --variant <build>
  --lint-all` as the build's own test step on a 32-core drone, which makes
  the compile database from the build's action graph
  (`compile_commands.py --build-directory --build`: the generated headers
  the remote actions left on the workers fetched first) and lints the whole
  variant; GN's five tester drones over a CAS archive of the build directory
  cannot work here, the database naming the builder's own execution root,
  so the four host shards' work runs on one drone and the Android build lints
  every file of its own database rather than its share of the host's
  intersection -- more files, one drone fewer. On the
  bots: the host drone 16:39 (the install 0:55 from the remote cache,
  the lint step 12:14 -- the database in 1:34, clang-tidy the rest on 32
  cores), the Android drone 8:48 (the lint step 3:54), the builder 17:53
  against GN's 15–22; the database is GN's default target's closure in the
  build's own configuration), `mac_clang_tidy`
  (the same shape for the macOS host and iOS simulator variants; the
  Apple toolchains' remote-compile wrapper in the commands resolves to the
  Mac's clang, where clang-tidy is; it lints the drones' arm64 rather than
  tools/gn's x64 default -- on a 16-core Mac the host variant's lint is 9:07
  over 1,077 files and the simulator's 2:17 over 491 -- which turned up one
  arm64-only analyzer report in a vendored header, off for its directory.
  The database lists the Objective-C compiles beside the C++ ones
  (`flutter_objc_library`'s `ObjcCompile` actions; the build of the
  database's targets runs them through the rule's `compilation_outputs`
  group, and so makes the Swift-generated headers they include): 132 such
  files in the host variant's lint and 94 in the simulator's, without a
  finding on a Mac, and with them the host variant lints GN's files but
  one, a tool's `main` that Bazel compiles for the build machine alone.
  On the bots the host drone took 31
  min, its lint 23 of them on the Mac bot's cores, against GN's 25–28 for
  the whole builder with four tester drones; the host variant is now built on
  two drones that each lint one half of the same database --
  `--shard-id`, `--shard-variants` naming the drone's own -- the second's
  install from the remote cache: on the bots each host drone 22:11
  (the build 3:38, its half of the lint 12:33), the builder 23:27; the
  Linux builder 15:56 the same run), and
  `linux_unopt`'s builds but one. A try build's
  archives go where they always went for a try build (the recipe's archives
  module routes the try bucket to `flutter_archives_v2`, never to the release
  bucket the tool downloads from). `linux_unopt`'s first build also carries
  the step that keeps the generated files honest, "Check generated Bazel
  files" (`ci/check_generated_bazel_files.sh`: `gn_to_bazel --check` on the
  checkout's prebuilt Dart SDK, without buildifier, about a minute; a
  `BUILD.gn` or builder-file change that was not regenerated fails there).
- Still GN, and why: `linux_unopt`'s `ci/host_debug_no_prebuilt_dart_sdk`
  (the Dart SDK from source; `--config=host_debug_no_prebuilt_dart_sdk`
  exists for a developer, a cold bot has no time for it);
  `local_engine_builds` (local_engine.json's builds
  are `bazel build` targets without installs); the Fuchsia builders;
  `linux_riscv_host_engine` (the Bazel build has no riscv64 Linux
  platform); the
  standalone file `linux_benchmarks` -- deliberately: it is postsubmit
  only and uploads the engine's benchmark series (`generate_metrics.sh`
  over nine executables of the build directory, `upload_metrics.sh` to
  Datastore); another toolchain configuration under them is a baseline
  change for the perf owners to want, and a first run on Bazel would be a
  real upload with no presubmit before it (a dry run needs a bringup
  builder or `led`), so it waits for that conversation
  (`linux_clangd` and `mac_clangd`
  build with Bazel: the install lays font_subset, and a
  `compile_commands.py --build-targets=//engine/src/flutter/assets:assets_fixtures`
  step writes the database and the one generated source `clangd_check`
  reads; on the bots the Linux builder 6:21–6:40 and the Mac 7:26–7:57;
  `linux_license`
  builds with Bazel: its `--enable-minimal-linux`, which only
  spares GN's pkg-config on a bot without the desktop's packages, asks for
  what the sysroot-based build has already, and its test runner runs as
  `run_tests.py --type binaries` as the Mac licenses builder's does);
  the Windows test builder's own build (`windows_unopt.json`'s
  `ci\host_debug_unopt`), the last GN build of a Windows machine: the other
  Windows builders' builds are Bazel's ("Windows", below). The Mac engine
  builders build this way
  (`mac_host_engine`, `mac_android_aot_engine`, `mac_ios_engine` and
  `_ddm`), and so do the eight standalone Mac test builders that replaced
  `mac_unopt.json` (#195868, #196027: `ci/builders/standalone/mac_*.json`,
  one build a file, which the converter reads as builder files of one
  build -- `withStandaloneBuilds`), and the ninth of that kind, which
  upstream added since: `mac_ios_debug_unopt_sim_arm64_embedder_api`
  (#198099), the iOS simulator builder with `--enable-embedder-api` on its
  two test steps. For that flag `run_tests.py --type objc` and
  `run_ios_tests.sh` test another scheme of their Xcode project, and each
  scheme has its Bazel test (`ios_unit_tests_embedder_api`,
  `ios_scenario_tests_embedder_api`); `builds.json` lists the build's
  `objc` type under the flag (`embedder_api_types`), `run_tests.py` under
  Bazel takes the flag for a type the build has so and refuses it for any
  other, and a step with the flag that no Bazel test runs fails the
  converter's check on a `--bazel` build.
  `tools/gn --bazel` knows the host: the Mac builders switched as the Linux
  ones did, in place.
- Steps left out of a Bazel build: the malioc diff (GN's Mali offline
  compiler analysis), and `linux_host_engine_test`'s benchmark-metrics dry
  runs (`generate_metrics.sh` and `upload_metrics.sh --no-upload` run
  benchmark executables from the directory, which the install does not lay:
  the `benchmarks` type runs them as Bazel tests; the real upload is
  `linux_benchmarks`, GN). The licenses test runner, an executable the
  original ran from the directory, runs as `run_tests.py --type binaries`
  (the Linux and the Mac licenses builds alike: the recipe runs a step's
  path as it is, and the install lays no test, so the converter refuses a
  `--bazel` build with such a step).
- Global tests (`tests` at the top of a builder file, run on tester drones
  against the CAS archive of `out/<name>`) stay what they are: a tester
  drone has the installed directory, laid out as GN lays it, and not the
  Bazel outputs, so the Bazel builds keep their tests local to the
  builder's drone. Two global tests are the Bazel build's own, since they
  need no build directory: the web engine's Chrome and Firefox suites
  (`linux_web_engine_test.json`'s `Linux run chrome suites under Bazel`
  and `Linux run firefox suites under Bazel`, in place of felt's own runs
  of them but for one Chrome suite) are each one `bazel_ci.py test` task on a
  tester drone (above; `docs/web_tests.md`, "On CI").
- Remote execution on a Linux bot, and no state between builds on the bot
  itself (the recipe clobbers the checkout; a named cache for Bazel's
  output root is an infra change, below). A Linux bot's builds run their
  actions on Flutter's RBE instance -- the one the GN builds' reclient
  uses, named in the builders' `$flutter/rbe` property -- as the root
  `.bazelrc`'s `build:rbe`
  (`--remote_executor=grpcs://remotebuildexecution.googleapis.com`,
  `--remote_instance_name=projects/flutter-rbe-prod/instances/default`,
  the builders' debian11 `container-image` as the default execution
  properties, their `rbe_jobs` as `--jobs=200`,
  `--google_default_credentials`: the emulated GCE metadata server every
  LUCI bot has, which is how reclient authenticates there too), which
  bazel_ci.py adds to a build whose flags say RBE (a Mac sends its compiles
  alone, below: the workers are Linux x64). The flags say it as they say
  it for a GN build, and the last one decides: `--rbe` and `--no-rbe`,
  tools/gn's own, and `--bazel-rbe` and `--no-bazel-rbe`, which ask the
  same of the Bazel build without the recipe's reclient proxy (the recipe
  starts one around ninja unless the flags hold `--no-rbe`). A builder
  file's Bazel build that upstream runs with `--rbe` is `... --no-rbe
  --bazel --bazel-rbe`. Nothing else makes a bot's build remote, so the
  builds the infrastructure wants off RBE are off it, and off the remote
  cache with it: an official build, to whose flags the recipe appends
  `--no-goma --no-rbe`; a prod build whose `postsubmit_overrides` say
  `--no-rbe` (upstream's Mac ones: the Mac artifacts are built without
  RBE); and a build upstream runs with `--no-rbe` (`ci/wasm_release`, the
  license and the clangd builds), which carries no `--bazel-rbe`. Off a
  bot `--bazel-rbe` is `build:rbe_dev`, given `gcloud auth
  application-default login`: the same with the links on the machine,
  where an edit's link takes a few seconds instead of a minute.
  test.dart's shards, which build no artifact, have three switches of
  their own (`--bazel-rbe` / `--no-bazel-rbe`, `FLUTTER_BAZEL_RBE=0` in
  the environment, `kBazelRbeOnBots` in dev/bots/bazel.dart). The compiles,
  links, kernel compiles and snapshots run on the
  workers, 200 at a time where a try bot has 8 cores, and their results
  stay in the instance's cache for every later build, so a bot's build
  repeats nothing another bot has done since the inputs last changed. What
  stays on the bot: the wrapped GN builds (the Dart runtime, the GL stack:
  `gn_build.bzl`'s `no-remote-exec`, their inputs being a synced tree --
  `ninja -j8` 442 s for the Dart runtime on an 8-core bot, 84–155 s on 32
  cores, before their compiles went to the workers, next) and the engine's
  tests (a display, a GPU, a device: run_tests.py's `TEST_OPTIONS`,
  `--strategy=TestRunner=sandboxed,local`). The wrapped builds run on the
  bot, but their compiles do not: the action runs reclient's
  proxy around ninja as the recipe ran it around a GN build (`gn_build.py`'s
  Reproxy: `bootstrap --re_proxy=reproxy --cfg=reclient-linux.cfg`, a socket
  of its own under the sandbox's /tmp, logs and the dependency cache under
  the action's scratch, and `bootstrap --shutdown`), GN's `use_rbe` with the
  engine's `rewrapper-linux-x64.cfg` and `remote_local_fallback`, 80 ninja
  jobs a core; @reclient and @reclient_cfgs (the two DEPS packages
  gclient's `use_rbe` syncs, back on in the Linux Bazel builders' files for
  that) are laid under the GN root where rbe.gni and the Linux toolchain's
  wrapper scripts expect them. The flag is
  `--//engine/src/flutter/build/bazel:wrap_rbe`, which bazel_ci.py adds
  with `--config=rbe`. The proxy's credentials: a Bazel action sees none
  of the task's environment, so bazel_ci.py writes the task's emulated
  metadata server (`GCE_METADATA_HOST=127.0.0.1:<port>` and its two
  aliases, `RBE_use_gce_credentials=true`) to
  `~/.cache/flutter_engine_bazel/wrap_rbe_env.json` before every Bazel
  command on a bot, and gn_build.py gives it to the proxy, read at run
  time rather than as an input (the port would otherwise re-key the wrap
  every task) -- the first presubmit with it had every wrap fail with
  "insufficient authentication scopes": reclient's Application Default
  Credentials had found the VM's own metadata server. A developer's
  sandbox has `--action_env=GOOGLE_APPLICATION_CREDENTIALS=<the gcloud ADC
  file>` instead (not `--action_env=HOME`, which makes the Dart SDK's own
  `dart compile` write telemetry into a read-only home). Without the file
  or the variable, or when the proxy cannot start, the wrap compiles
  locally and says so in its log (a proxy without credentials fails every
  compile outright; `remote_local_fallback` does not cover
  Unauthenticated). Measured from a workstation in the
  sandbox: the Dart runtime's 2,252 compiles all through the proxy, 77 s of
  ninja when they are reclient cache hits (about 2.5 minutes when they
  execute), the action 2:20 with its tree, digests and the local Dart
  snapshot steps. The framework shards' tests are
  another matter: the headless ones -- the framework's under
  `flutter_tester`, the pure-Dart packages', the tool's unit tests (its
  general shard and the hermetic half of its commands shard) -- run on
  the workers too,
  and the bot downloads their logs and results rather than their
  kernels (50 MB each, 40 GB a shard); what stays on the bot there is
  tagged `no-remote-exec` by `dart_test.bzl` and `flutter_test.bzl` (a
  test that may reach the network, drives a browser or a display, runs a
  tool of the host -- the tool's other shards -- or is named in a suite's
  `network` or `host` list: of the tool's unit tests cache_test,
  ios_device_start_prebuilt_test and regress_176018_test reach the
  network and os_utils_test runs `unzip`; dev/tools' engine-version tests
  run `git` and its update_dart_sdk_test `curl` and `unzip`, devicelab's
  runner_test starts thirty VMs). A `dart_test` that stays on the bot
  compiles there too -- the tag is the target's, the compile one of its
  actions -- so those shards of the tool's compile their tests' kernels
  where they run them; a framework
  test's kernel is a target of its own (`flutter_test_kernel`), compiled
  on the workers whatever the test's tags, and a test that stays on the
  bot downloads it. Execution
  rather than a cache alone because of the instance's IAM: a client -- the
  bots' service account included -- reads the action cache but only a
  worker writes it (`remotebuildexecution.actions.update`), so a build with
  `--remote_cache` and local execution finds nothing of its own, ever.
  Measured from a workstation before the bots (11-03): `fml_unittests`'
  676 actions in 93 s on the workers (critical path 60 s), then 38 s from
  a fresh output base, every action a hit. The first runs on the bots (PR
  #195825): `ci/host_debug` 4:11–4:42 for its build step,
  `ci/host_release` 1:38–2:05, the Android builds 4:16–8:08,
  `ci/linux_debug_arm64` 6:33–7:12, `ci/wasm_release` 9:16 -- with the
  caveat that the try pool mixes 8-core and 32-core bots and every RBE run
  landed on a 32-core one. Against the same 32-core bots building locally
  (4:23–8:07, wasm 12:02) RBE is roughly a wash for these
  builds: with the compiles hits or remote, the critical path is the two
  wrapped GN builds (the Dart runtime and the GL stack, `ninja -j32` for
  84–155 s each, local) and the install. On the 8-core bots the gain is
  about half (`ci/android_release` 22:38 → 10:12, of which the Dart
  runtime's wrap is 442 s); the shards, all on
  8-core bots, are the like-for-like measurement (23–35% off the
  kernel-compile-heavy ones). The workers are 2-vCPU Debian 11 machines,
  clock in UTC. Three findings, all the worker's environment: the desktop
  builds' impellerc linked the sysroot's libfontconfig (the fontconfig
  flag reaching the exec configuration; the tool is built without it now),
  emcc's Closure compiler was npm's `.bin` symlink, which a worker gets as
  a copy (the toolchain names the script's own path now), and an archive zipped on a
  worker carries UTC in its zone-less DOS timestamps, seven hours ahead of
  the Pacific bots that unzip it -- pub took sky_engine's pubspec for newer
  than every lockfile (such archives are zipped on the bot now). A bot's home directory, it
  turned out,
  survives its tasks, so the root `.bazelrc`'s disk cache under `~/.cache`
  had already been warming repeat builds on the same bot (one presubmit's
  `host_debug_unopt_impeller_tests` found 6,113 of its actions there, 3
  minutes) -- an accident of the pool, not something to rely on; the
  remote cache is shared by every bot and every build. The wrapped GN
  builds, which only that disk cache can serve, never were hits in it
  at first: zlib's input tree carried the checkout's `.git`, which every
  sync rewrites, so their action keys changed from task to task
  (gn_build.py printed its input trees' digests with its timing line,
  which is how three drones of one presubmit showed the one directory
  that differed; the diagnostic is out again, its cause found and its
  cost 38 s a wrap). Since a bot's disk cache is its task's ("Bazel's
  state", above) neither holds any more: a wrap runs in every build that
  needs one, about a minute of ninja on an 8-core bot now that its compiles
  are on the workers, and half a minute on a 32-core one (the presubmit of
  11-21). Sent to a worker as they are
  (`--modify_execution_info=GnBuild=-no-remote-exec --remote_timeout=3600`
  on a `--config=rbe` build, plus a `git` stub on the action's PATH, the
  image having none and Dart's `tools/make_version.py` running git whatever
  its arguments say -- a dozen lines in gn_build.py, kept out of the tree
  since every change to that file costs the pool its cached wraps), the
  Dart runtime's wrap took 51 minutes on a 2-vCPU worker (11-04, from a
  workstation) against 442 s on an 8-core bot:
  not a route. What would take the wraps off a cold bot: reclient inside
  the wrap (the GN build's compiles on the workers, as the recipe ran them
  before), prebuilts of the engine's Dart runtime per roll, or the Dart
  runtime and the GL stack built by Bazel. No reclient of the recipe's: the
  Bazel builds carry `--no-rbe` (with `use_rbe: true` kept for the sync, the
  wraps' reclient and cfgs), so the recipe starts
  no reproxy; Bazel speaks to RBE itself. Two timeouts apply: the target's in
  `.ci.yaml` (the orchestrator's; 240 for the switched targets) and each
  build's own `timeout` key in the builder file, which the recipe gives the
  drone (`shard_util`; 60 minutes when the key is absent) -- the Bazel
  builds say 240. The first presubmit run (PR #195825, 8-core try bots,
  cold): `ci/host_release` 5 minutes, the desktop and Android builds 24–27,
  `ci/host_debug` 40, `ci/wasm_release` past 60 (36,000 of 39,000 actions
  on a 32-core bot when the default timeout cut it; its sandboxes were on
  the bot's disk then, and the build takes 12 minutes since they are not:
  above). Disk: an output root of a test build is tens of gigabytes.
- A Mac bot's compiles on the same workers. The
  Mac engine builders on Bazel compiled on the bots themselves
  (mac_host_engine 44–67 minutes against GN+reclient's 34; mac_ios_engine
  31–36 against 23), where GN's reclient build had long sent a Mac's
  compiles to the Linux workers with the Linux clang of the same revision
  (`build/rbe/remote_wrapper.sh` rewrites the compiler's path,
  `rewrapper-mac-*.cfg` lists the Linux clang as inputs, `--xcode-symlinks`
  puts the SDK under the checkout). The Bazel build does the same two ways.
  Bazel's own compiles: `--//engine/src/flutter/build/bazel:apple_remote_compiles`
  (`build:rbe_mac` in the root `.bazelrc`) turns the macOS and iOS
  toolchains' compiler into `toolchains/apple_clang_wrapper.sh`, which
  execs the clang the action's environment names for the machine it runs
  on -- the Mac's under Darwin, `buildtools/linux-x64/clang` (which a Mac
  checkout syncs) under Linux -- adds the Linux clang's files to the
  compiler's inputs, and marks the toolchain's links, archives, strip and
  objcopy `no-remote-exec`; the Xcode SDK view (@macos_sdk) was an input
  already, a tracked directory of symlinks that Bazel resolves into the
  worker's input tree (35,270 files / 484 MB for MacOSX.sdk, 9,000 / 80 MB
  per iOS SDK, uploaded once per bot). The config's strategies send the
  two compile mnemonics (CppCompile, ObjcCompile) to the workers first,
  with the local fallback, and keep every other action on the Mac (the
  links, lipo, dsymutil, codesign, Swift, Dart, impellerc, python: Mac
  binaries), upload no local result, and keep the SDK's Merkle tree across
  actions (`--experimental_remote_merkle_tree_cache`). The wrapped GN
  builds: `wrap_rbe` on a Mac runs the Mac's reclient (`@reclient` is the
  host's `buildtools/<host>/reclient`) with `reclient-mac.cfg` and
  `rewrapper-mac-<cpu>.cfg`, and lays under the GN root what that
  configuration needs -- the Linux clang under
  `flutter/buildtools/linux-x64/clang` and the SDK views under
  `flutter/prebuilts/SDKs/`, where GN's own symlinks go, named to GN as
  `mac_sdk_path` and the iOS SDK paths so that `-isysroot` is a path under
  the exec root. bazel_ci.py adds `--config=rbe_mac` and the wrap flag on
  a Mac bot as it adds `--config=rbe` on a Linux one (for the same
  flags), and the Mac Bazel builders' files say `use_rbe: true` again
  for the sync (reclient, the cfgs, the Linux clang; `--no-rbe` stays, the
  recipe starts no proxy). The bot's emulated metadata server is the same
  on a Mac ("in all environments for uniformity", the rbe recipe module).
  Measured on a 16-core Apple-silicon Mac before the pool (11-05): the
  `ci_mac_host_debug` install 7:38 with 5,540 compiles on the workers and
  673 actions local, against ~16 minutes for the same install locally;
  `ci_ios_debug` 8:25 against 14:52 (5,122 remote); the Dart runtime's
  wrap 423 s of ninja with every compile executed remotely (333 local on
  16 cores), 91 s once reclient's cache has them; the GL backends' 196 s
  against 283. `ninja -j1280` under reclient died on the Mac with "pipe:
  Too many open files": the soft descriptor limit is 256 there and ninja's
  Darwin build waits on its pipes with pselect(2), bounded by 1024, so
  gn_build.py caps a Mac at 800 jobs as the recipe does (crbug.com/936864)
  and raises the limit. On the pool (presubmits at 524–531, 11-05/06, warm,
  against master's GN+reclient postsubmits of the same day):
  mac_host_engine 13–15 minutes (GN 30–48; 44 with local compiles),
  mac_ios_engine 12–17 (GN 31–74), mac_android_aot_engine 13–14 (GN
  22–31); the standalone Mac test builders:
  mac_host_debug_arm64_tests 15–16 (GN 20–35), host_debug_unopt_arm64 24–25
  (GN 38–40), the iOS simulator unopt builders 18–22, the licenses builder
  7–8. The test targets whose copts name the Xcode's platform directories
  (XCTest, Testing) compile on the workers too: the converter turns those
  `-F`/`-I` flags into a dependency on `@macos_sdk`'s `platform_developer`
  targets (`:macos_developer`, `:ios_developer`,
  `:ios_simulator_developer`), views of the platform's frameworks and
  `usr/lib` the compile gets as inputs; only the Swift modules whose
  swiftflags still name the Xcode stay on the Mac (`no-remote-exec`, from
  the converter): a worker has no Xcode.
- The Linux test drones (`linux_unopt`, eight builds, each with its tests
  on the bot): 25:54 at first against GN's 16–17, the difference the Android
  embedding's Robolectric suite -- 87 JVMs, one per class, on an 8-core bot:
  one at a time at first (each declared 12 GB to the scheduler against the
  bot's 20 GB budget; 23 minutes for a suite Gradle's eight forks finish in
  four), then six abreast (3 GB declared, measured 3.0 GB peak;
  11–13.5 minutes), and with the C1 compiler alone and the serial
  collector (a class-loading-bound JVM that lives seconds; 2.5×
  faster at six abreast on eight cores in a measurement here, and on the
  bots the step went from 1,398 s to 342–454 s: `linux_unopt` 17:31–17:58,
  GN's 16–17). The other drones are at GN's times:
  `ci/host_debug_unopt` builds in 3:15 (GN 2:20) and runs its host tests
  in 4:43 (GN 5:30); the standalone `linux_license` builder's Bazel steps
  take 84 s (a build of remote cache hits, the runner's tests, the license
  run) under a twelve-minute checkout.
- Presubmit: the switched builders run on every PR as they did under GN,
  which is the point. A new `.ci.yaml` target cannot do that: cocoon admits
  it only as `bringup: true`, which runs in postsubmit on the staging pool
  until the usual promotion. **The pull request's presubmits of
  11-05 and 11-06 were 338/338 green: the Linux and
  Mac engine builders, the standalone Mac test builders and the Linux
  licenses builder, the Linux test drones and every framework and tool
  shard on Bazel through the unchanged recipes.**

### Windows: a probe, and a port's first step

The port to Windows has no Windows machine but CI's. So `Windows
windows_unopt` runs one more test step after its GN build,
`build/bazel/windows_probe.py`, which always passes, and whose report is
what the port is written from: a toolchain so far, and a test of it
(`docs/toolchains.md`, "The Windows toolchain"). It is the first of the
builder's tests: a failing host test of the GN build ends the build, and
one round's report was lost that way. It reports the machine
(its tools, what a process may do there: symbolic links, long paths; the
variables `cmd.exe` gives itself), the
Visual Studio package depot_tools keeps in the checkout
(`third_party/depot_tools/win_toolchain/vs_files`),
GN's build beside it -- its arguments, every command (`ninja -t commands`),
every target (`gn desc`), the compile commands -- and Bazel's first steps
there: whether bazelisk gets its Bazel and Bazel starts (with the package's
runtime directory on `PATH`, as GN's environment files have it: Bazel's
program loads the Visual C++ runtime's DLLs); what a workspace of a few
small targets does (a batch and a shell genrule; a C++ binary, a C++ test
and a shell test, with the toolchain Bazel detects and with rules_cc's
Windows toolchain rule written out for the checkout's clang-cl and that
package, once as GN's compile commands name the package, `/winsysroot`,
and once through the `INCLUDE` and `LIB` of GN's environment file; the
tests again under the root `.bazelrc`'s strict action environment, as it is
and with the package's runtime directory named for the actions, and with
links for runfiles; one action on the Windows workers of the RBE instance);
and how far the repository itself gets: its modules, the repositories a
Windows build reads first (the version's once more as a build of CI stamps
it, from git and the checkout's PowerShell script), its packages, an
analysis, the probe's own unit
tests as a Bazel test and the other script tests that build nothing of the
engine (the unit tests of the launcher that starts them there first,
`//build_defs/testing:all`), the Windows toolchain's own test,
built unoptimized and optimized with the checkout's clang-cl against the
package, and run,
and the first engine suite with Windows branches in its BUILD files,
`fml_unittests`, built and run through gtest-parallel as on the other
hosts. Tests that go the way a step of CI goes -- `bazel_ci.py test`,
which makes its commands by itself (below) -- were the probe's last
commands for as long as they had not passed on a Windows machine: the
build's own rules' and scripts' (`//build_defs:tests`, a Linux bot's step);
the port's first suites and builds; the wrapped GN build of the Dart VM
with its small test, with what such a build left behind read after it and,
where it failed with its `build.ninja` written, its ninja once more with
`-k 0`, so that one run on a bot brought home every edge that fails and not
the first; and `bazel_ci.py test --rbe` (below) -- one suite, then the
targets of the builder's own step, without a disk cache and without the
local fallback, so that every compile was one that ran on a worker of the
RBE instance or came from its cache, and then that step's own command as
it would be with the option; and last a wrapped build's compiles on those
workers (below) -- the Dart VM's small test through `bazel_ci.py test
--rbe` with the wrap's flag, in a home of its own beside the builder's and
named as long (`bazel_w0` beside `bazel_ci`), so that the wrapped build's
directory was as long and as deep as in the builder's step, and after it
what the build said of its proxy, what the proxy left, and where the
compiler said its own headers were. Each of them has passed there and is
the builder's own steps' since. The probe's trials now are of the port's
next targets, after the steps themselves, which it runs once more, first
(both further down). The
report is
the step's output; the files too
large for it go to `FLUTTER_LOGS_DIR`, which the recipe uploads as public
logs -- so the probe prints the environment's names and a fixed few of its
values, and of the reclient configuration, a file of an internal package,
nothing, neither in the commands it shows nor in Bazel's output. Every
command has a time limit, a watchdog ends the script, and its exit status
is 0 whatever it found; `windows_probe_test.py` holds it to that on any
host. The machine's home directory outlives the task, and what a build
leaves in the checkout the next build has to clear away; so the Bazel
commands in the repository leave both as they were: they do not rewrite
`MODULE.bazel.lock`, keep their downloads in the task's temporary directory
instead of the caches the root `.bazelrc` names, use no disk cache, and
make no convenience links (one command only reads
the lock file, and fails where a step of CI, with Bazel's default, would
rewrite it). The
build's `download_bazelisk` brings bazelisk, as
on the other hosts. The step goes when the last Windows build has gone to
Bazel: the six host builds, the Android builders' six and the unit-test
builder's have (below); the one that is left is this builder's own.

The builder's last test steps are the port's real ones. The first:
`bazel_ci.py test --rbe --experimental_convenience_symlinks=ignore -c dbg`
over
what has passed inside the probe on a bot: the six suites of GN's builder
there that take no Dart VM, built and run (`fml_unittests`, the testing
library's, the geometry's, the assets' and the display list's unit tests,
and the display list's rendering tests), the font subsetter's test with
its archive, and, built, the shader compiler with Skia, the tessellator's
DLL and the text library's suite, which GN's builder builds there and does
not run; the small test of the Dart VM over its wrapped GN build; and,
since their trials of 19 December (below): the first of GN's suites there
that links the VM, `common_cpp_core_unittests`; built, the engine's
snapshot library; and eight more of GN's suites -- `flow_unittests`, the
two client wrapper suites, `tonic_unittests`, the plugin registrant's two,
`gpu_unittests` and `embedder_proctable_unittests`; and the first of the
suites GN's test script runs on a Windows host alone,
`client_wrapper_windows_unittests`: the Windows client wrapper over stubs
of the shell's API, built against the shell's public headers (the shell's
own suite is on trial: below); and, since their trials of 20
December, `gpu_surface_unittests`, the first suite that renders with
SwiftShader -- the Vulkan driver's DLL and the Khronos loader beside its
binary -- the test of how the toolchain reads a compile's response file,
the two small tests of the GPU test backends (`gl_wrap/tests`): ANGLE
on SwiftShader through EGL, loader and driver found beside the binary, and
the driver linked whole into a test; and the four suites that link ANGLE
-- `runtime_unittests`, `ui_unittests`, `embedder_unittests` and
`embedder_a11y_unittests` -- with the program that is the test of the
order in which a link's static objects are made
(`toolchains/tests:windows_static_handle_test`); and the desktop
embeddings' common suite, which on Windows has the accessibility bridge's
tests (`common_cpp_unittests`); and, since its trial of 21 December, the
accessibility tree's own suite (`accessibility_unittests`): 23 of the 24
test programs that GN's builder runs. And since their trial the same day,
the first of what a Windows build ships: the Windows shell's DLL in its
archive (`build/archives:windows_flutter`), the embedder's in its
(`embedder-archive`), and the path operations' DLL (`tools/path_ops`). And
since their trials later that day, the rest of what the build
that uploads a debug engine ships: `artifacts.zip` with the tester, the
Impeller SDK's archive, the C++ client wrapper's, the tester's second
program, and the Dart SDK's archive. And, since their trial of 22 December,
the six tests of the toolchain's link-time optimization, which read command
lines, under their suite's label (`toolchains/tests:windows_lto_test`); and,
since theirs later that day, the six tests of a Windows snapshot library
(`docs/toolchains.md`): a suite of five that read command lines
(`toolchains/tests:windows_snapshot_test`), and
`windows_snapshot_library_test`, which builds a DLL the way the VM service's
snapshot library is built, opens it and reads it. 45 labels, 41 tests.
(12-15, as the step began with the first suite and the compiler:
2,311 actions in seven minutes, all on the bot's own cores. 12-16, with
nine labels, after the probe had
built most of what they need into the disk cache the two share: 543
actions and 4,752 results from that cache, again in seven minutes. Later
that day with eleven labels and nothing built before them: 5,076 actions
on the bot and 567 results from the cache, in sixteen and a half minutes,
which is what the step costs on the bot's own cores. With the VM's test,
the twelfth label: the same sixteen and a half minutes, 8 tests of 8, the
VM's result and its wrapped build among the 571 results from the cache the
step shared with the probe. Those runs were without `--rbe`. The step has
the option since 17 December, its own command with it having passed in the
probe: below.)
Unlike the probe, it fails the builder when it fails. It follows GN's
tests, so that it cannot keep their result from a run. And it asks for no
convenience links, as the probe's commands did: on Windows `bazel-bin` and
its siblings are junctions, here into an output root that goes with the
task, in a checkout that the bot's next task gets. A target enters this
step when it has passed in the probe on a bot.

A second step follows it, a Linux bot's by its name and its command:
`Tests of the Bazel rules and scripts`, `bazel_ci.py test` over
`//build_defs:tests` (with the same word on the convenience links) -- the
tests of the build's own rules and scripts, which first passed in the probe
on a bot on 12-16, 16 of them then. In the run before, one of them had
found a fault in the wrapped builds' script that only a Windows host shows.

Standing after GN's tests has its price: when those fail, the port's steps
do not run, and the check says nothing of the port. GN's host tests failed
on all three attempts in 10 of the builder's 57 builds before 19 December,
whatever the pull request. So a stage of the probe, `steps`, runs the two
steps first: `bazel_ci.py` with the builder file's own parameters for each --
read from the file, so that the two cannot come apart -- under the same
Python, in the probe's own environment and working directory, which are the
recipe's: `bazel_ci.py` then names the directories it names for the recipe.
What the steps do is in every run's report, with their times; a step that
fails there fails nothing and does not stop the next. The recipe's steps
afterwards find the work done, and it is still they that decide the check.
(On a Linux host, with the server shut down in between as a Windows bot's
command leaves it: 50 seconds and 7 for the recipe's two steps where the
stage had taken 281 and 18, every test of the first from the cache.) A step
that the stage had to end at its limit could not shut its server down; the
stage ends the servers under `bazel_ci.py`'s output root for it.

After the two steps the stage holds the port's next targets on trial
(`TRIAL_LABELS` in the probe): the first step's own command -- its words
but for its labels, read from the builder file -- with the trial's own
options (`TRIAL_OPTIONS`), with `--keep_going`, with
`--show_result` for as many targets as there are labels (so that Bazel says
of a label that is no test whether it was built), and with the labels on
trial; Bazel's verdict of each label is a line of the report (its line of
the test summary, whether a label that is no test was built, that its
analysis failed, or that the platform built for cannot have it). Every suite
GN's builder there still has ahead of the port links the Dart VM, whose
archives only a Windows host's wrapped build makes: a Linux host compiles
such a suite for Windows and cannot link it, so the trial is its first link
and its first run. On trial now
is the one test program that GN's builder runs and the step does not: the
Windows shell's suite (`flutter_windows_unittests`), the shell's sources
over the accessibility bridge and over ANGLE linked statically, with the
suite's Dart fixtures (its first two trials, the eighth and the ninth, are
below). The accessibility tree under the bridge is
Chromium's `ui/accessibility`, trimmed, and on Windows it is written
against ATL, whose headers and library are the Visual Studio package's
(`/winsysroot` finds both). Eight headers that these sources include are in
no GN target's lists -- GN's check passes over a file nothing owns -- and a
compile that is given its inputs and no more cannot open them: a Linux
host's sandboxed compile for Windows named each, and the converter's
manifest gives them to the targets that read them. A Linux host compiles
all of this for Windows and starts nothing it
builds for Windows. A label that was built and
passed on a bot moves into the first step and off the list (the probe's
test keeps the two apart); one that did not stays, and turns no check red.

After the labels on trial the stage runs the builder's own build as it would
be under Bazel, for as long as the builder file gives that build to GN
(`OWN_BUILD` in the probe). It is the last GN build of a Windows machine,
and what a test builder needs under Bazel is there for a Windows host in
three pieces. `run_tests.py`'s `engine` type has
a list there: the 24 programs its `run_cc_tests` runs on a Windows host
(`runTestsEngineSuitesWindows` in the converter, which its tests hold to the
script name by name and in order), so the builds' table has the suites of
both builds' types. Everything -- what `ninja` with no target builds, which
is this builder's build -- has a Windows host's contents
(`build_defs/dist/everything.bzl`: the host's common files, the Windows
shell's group, and `gen_snapshot.exe` under that name), and the builds'
table has the build's install of it while the builder file is GN's still:
the converter gives every CI build that names no ninja target its install,
whichever of the two its file gives it to, so that a machine can try the
install before the file says `--bazel`. And the command
`run_tests.py` runs for a build directory is a Windows host's there: its
tests' strategy names the machine alone, because Bazel on Windows has no
sandbox and ends a command that names one, and on a bot it makes no
convenience links, as the install of such a directory makes none. The stage
runs `bazel_ci.py test --rbe` with the options that command has: the build's
configuration (`--config=windows_host_debug_unopt`), which the builder's
step does not name; link-time optimization off in a presubmit, as the
recipe's `--no-lto` after the build's flags gives it; the tests' strategy;
no links. Its labels are the suites of the build's two types and, built and
not run, everything (`//engine/src/flutter:local_engine`); Bazel's verdict
of each is a line of the report. It has twenty minutes, and a build that is
Bazel's already is not tried. Read on Linux for a Windows host before a
machine ran it: all 26 labels are compatible under the configuration, and
their closure is 6,704 compiles and 436 links. Of those, 4,570 and 306 are
of the configuration's own output directory (`windows_x64_debug-dbg`), which
the first run does not find in the workers' cache: the builder's step names
no configuration and builds into another (`windows_x64-dbg`). The rest are
the tools', which every Windows build shares.

The stage after it, `install`, lays that build's install. Under Bazel the
builder's `ninja` would run the install of everything into
`out/ci/host_debug_unopt`, which on this machine is GN's directory, just
built; so the probe lays it into a directory of its own. It finds the build
as `tools/gn --bazel` would, by the builder file's flags
(`bazel_ci.match_build`; in a presubmit with `--no-lto` after them), has
that script's own function write the directory's `build.ninja` and
`bazel.json` (`bazel_ci.write_build_directory`), and runs `ninja` over the
directory, whose one edge is `bazel_ci.py install`: the recipe's build step
for such a build, but for `tools/gn`'s reading of its arguments. The report
has the install's verdict; how many files it laid and how large they are;
the longest path, as long as it would be in the builder's own directory,
where Windows opens none of more than 259 characters for a program that has
not been told of longer ones; and how many of the paths GN's directory has
too, with the ones it lacks by name. The contents are GN's default target
as it was read for a Windows host, and no Windows machine had laid them
before this stage. The directory is removed again; the stage has ten
minutes, and a build that is Bazel's already is not tried.

The other test build, `ci\host_debug_test` of
`windows_host_engine_test.json` -- the host's unit tests optimized, which a
builder of their own builds and runs -- is that builder's own under Bazel.
The file says `--no-rbe --bazel --bazel-rbe`, and the recipe does what it
did: `tools/gn` writes the directory, `ninja` over it builds
`flutter:unittests`, and the build's `run_tests.py` step (`--variant
ci/host_debug_test --type engine`) finds a Bazel build directory and runs
the type's 24 suites with `bazelisk test --config=windows_host_debug_test`
(`bazel_ci.run_tests`). One of the 24, `flutter_windows_unittests`, has a
test that fails in some runs of GN's own builders, whatever the change; it
ran in this step under GN and runs in it now. The build came there by a
trial of two runs, a step of the test builder after the probe
(`windows_trial.py --builder-file
flutter/ci/builders/windows_host_engine_test.json --build
"ci\host_debug_test"`): the builder's own sequence to its end, with
`--keep_going`, and with the test step after a build that failed as well. At
the first the build was built and 23 of the 24 suites passed:
`accessibility_unittests` was not started, its program's path being 259
characters long under a build directory's configuration, which the suites'
launcher took for one that Windows starts (`docs/engine_tests.md`). At the
second, with the launcher's limit at 257, all 24 passed. `flutter:unittests`
is GN's
group for a Windows host: the root GN file is in the converter's Windows
port, so the group has the Windows shell's suites, the accessibility
library's and Impeller's, and none of the Android embedding's. Impeller's
suites and the interop examples open their windows through GLFW, whose tree
is in the port too: a Windows host's library has the Win32 backend. Read on
Linux for a Windows host before a machine ran it: the install and the 24
suites are compatible under the configuration, and their closure is 6,883
compiles and 488 links. The configuration has the options of the x64 debug
builder's (`ci\host_debug`), so a compile that both builds have is one
action: a library's compiles are the same under the two, key for key, and
6,249 of the 6,883 are of targets that builder's install has in its closure
as well. In a presubmit that builder has built before this one starts. The
build was also made for Windows on a Linux host, as far as that goes there: the
wrapped Dart build cannot run on that host, so nothing that links the Dart
VM links. The 4,745 compiles for Windows that the build asks for left their
outputs, and the three programs that need no VM linked -- once GLFW's tree
was in the port: the first such build is what showed that the library
lacked its backend.

The first trial of these (19 December) took ten labels and a minute. Two
moved into the step: `common_cpp_core_unittests` passed, and the engine's
snapshot library (`//engine/src/flutter/lib/snapshot:snapshot`) was built
-- the platform's kernel, the core snapshot `gen_snapshot` writes of it,
and the object files GN's Windows build makes of them with the Dart tree's
`bin_to_coff.py`, where the other hosts assemble them: three steps a
Windows host ran for the first time there. The two client wrapper suites
were built and not started: their binaries' paths in their runfiles trees
are 277 and 283 characters, and Windows starts no program from 260 or more
(docs/engine_tests.md has what the launcher does about it since). The
other six were not analysed. They read ANGLE's headers, and the fetch of
`@angle` failed in the converter, which had only ever run on other hosts:
it made a path canonical with a function that, on Windows, lowercases it as
well, so ANGLE's GN files under `src/libANGLE/` were looked up as
`src/libangle/`, found no entry of the converter's manifest, and were read
without what the entries say. A Linux host that analyses for Windows
fetches and converts as a Linux host, and showed none of it.

The second trial, the same day, took those eight, with the converter
keeping a path's case and the launcher's short link: all eight passed, in
two minutes -- `flow_unittests` in 18 s, each of the others in under four
-- and moved into the step. Three ran from the short link; the lengths the
machine reported for them were the computed ones (277 and 283 characters
for the two client wrapper binaries, 273 for a fixture of the embedder's
suite).

The third trial, still that day, took `client_wrapper_windows_unittests`.
It was built and passed in 1.3 s, from the short link -- its binary's path
in its runfiles tree is 295 characters, the longest yet -- and moved into
the step.

The fourth, that evening, took `gpu_surface_unittests`, the first suite of
the port that renders with SwiftShader: the Vulkan driver, built for
Windows from its own GN files, linked whole into the suite and, as
`vk_swiftshader.dll` (239 exports, the names of the tree's module
definition file), laid next to the suite's binary, where the engine's test
utilities open it by name. It was built and passed in 2.6 s.

The fifth, on 20 December, was of a way of building as well as of labels:
six labels, built with a toolchain the trial's command named
(`--extra_toolchains`, the probe's `TRIAL_OPTIONS`) -- the compiler under
its GNU name, which reads a compile's response file as Bazel writes it.
ANGLE's Direct3D backend hands every target that links it a define with
spaces in it, and clang-cl's own reading of the file takes such an
argument apart (`docs/toolchains.md`). The toolchain's own test passed
(`toolchains/tests:windows_response_file_test`, a compile with such
defines); `gpu_surface_unittests` passed built with it, in 2.5 s, the
loader beside the driver now; 5,645 actions ran on the workers -- compiles,
the only kind the Windows configuration sends there -- and none failed. It
is the Windows toolchain since, and the two labels are the step's. The four
suites that link ANGLE were not linked. One action of ANGLE's build failed,
the script that writes ANGLE's commit into a header: the repository made of
ANGLE's tree had the tree's `.git` in it. Where an action runs in a sandbox
of its declared inputs the script finds none; a Windows host runs it in the
execution root itself, and there it found `.git/HEAD`, asked git -- which
an action's `PATH` has not -- and failed on what it made of the empty
answer. A repository leaves a tree's `.git` out since
(`build_defs/repositories/repositories.bzl`). A Linux host's build for
Windows had not shown it: there the action runs in the sandbox.

The sixth, later that day, took those four suites again and the two small
tests of the GPU test backends. The two passed, in half a second and less
-- ANGLE on SwiftShader through EGL works on a Windows machine in this
build -- and moved into the step. The four suites were built, linked and
run for the first time, and failed in one way: a case's test ended well,
and the program then ended with an access violation -- 446 of the 764
runs, 440 of them after the test had passed and six after it had skipped
its comparison with a golden file, none after a failed assertion. The
machine's backtraces are
bare addresses; laid out from a Linux host's compile of the same object,
the innermost of them are the release of a directory handle, which looks
the handle up in `fml`'s table of its directory handles
(`fml/unique_fd.cc`, Windows alone). The table is a static object; so are
the shader cache and its asset manager
(`common/graphics/persistent_cache.cc`), which own directory handles to a
program's end once a test has made a `Shell`. Which of them is
destroyed first is the reverse of the order of the link, and the two builds
link in two orders (`docs/toolchains.md`): GN's has the table destroyed
last, Bazel's had it destroyed first. `fml` constructs the table ahead of
every ordinary static object since, whatever the order.

The seventh, that day still, took the four suites a third time -- ANGLE
built for Windows from its own GN files (its Vulkan backend, the desktop's
GL, Direct3D 11) and, next to each binary, the Khronos loader that ANGLE's
Vulkan backend opens (`vulkan-1.dll`) beside SwiftShader's driver -- and
with them a program whose own static object owns a directory handle to its
end (`toolchains/tests:windows_static_handle_test`), the test of what the
sixth had found. All five passed, the program in a tenth of a second and
the suites in 3 to 38 s, and moved into the step.

The eighth, the same day, took the last three test programs that GN's
builder runs: the accessibility tree's suite, the desktop embeddings'
common suite and the Windows shell's. All three were built, linked and run
on the machine for the first time. `common_cpp_unittests` passed in 6 s and
moved into the step. The other two failed, each for something GN's build
directory gives every executable without a word.
`accessibility_unittests` ran all of its tests and failed one, in both of
its runs: the text range provider's test of finding text reads ICU's data
from `icudtl.dat` beside its executable "if it exists", and its seven
finds that ignore case fail without it. GN's `copy_icudata` lays that file
at the root of the build directory; the suite's binary had nothing beside
it. `flutter_windows_unittests` ended 256 of its 948 runs and then no
more, until Bazel's limit cut it off at 300 s. Four tests had failed
because their engines found no kernel: the tests give the shell the
fixtures' directory as the project's assets, the shell resolves a relative
path against the directory of the executable
(`shell/platform/windows/flutter_project_bundle.cc`), GN compiles the
absolute path in, and a Bazel build can compile in the path from the
runfiles root alone. A fifth had failed on the executable's name, which
two tests expect to be `flutter_windows_unittests.exe`, where a suite's
binary is `<name>_binary.exe`. Which tests were running when the limit
fell, a run that is cut off does not say; a test of the suite that waits
for a word from its engine waits in a loop without a limit. Since then
each of the two has ICU's data beside its binary
(`flutter_icu_data_file`); the shell's suite is told its fixtures in its
environment, by a path the suites' launcher makes absolute, runs from a
copy of its binary under GN's name (`executable_name`), and has a limit of
gtest-parallel's own inside Bazel's (`--timeout=240`), which ends a run
that stalls with the names of the tests it interrupted.

The ninth (21 December) took the two again, and both passed:
`accessibility_unittests` its 2,306 tests in 55 s,
`flutter_windows_unittests` its 948 in 38 s. The first moved into the
step. The second stays on trial: one of its tests fails in some runs of
GN's own builder, whatever the change -- the builder's host tests, which
run the suite, passed at the first attempt in 5 of 11 builds read between
17 and 21 December, at the third in 3, and at none in 3. Whether the
suite enters the step with Bazel's retry of a flaky test, as it is, or
without that test is not decided.

The tenth (21 December) was the first of labels that are no tests: the
Windows shell's DLL (`flutter_windows.dll`) in its archive
(`windows-x64-flutter.zip`: the public headers, the DLL, its import library
and its PDB under the names GN's link gives them, and the host's
`gen_snapshot`), the embedder's DLL (`flutter_engine.dll`) in its archive
(`windows-x64-embedder.zip`), and the path operations' DLL
(`path_ops.dll`) -- with the shell's suite, which passed again. All three
were built, the two engine DLLs for the first time anywhere, and moved
into the step. Each archive had the names of GN's command for it in their
order; each DLL exported GN's names and imported from GN's DLLs (the stage
below). The unoptimized DLLs were smaller than GN's, by 0.2 % to 16 %
(`flutter_windows.dll` 103 MB against 108); the stage
lists a binary's sections since, to say where. (The label of the path
operations' DLL is GN's name for it and stands for the target named after
the file; Bazel's line of a build names that one, so the trial's line for
the label said that no line of the output named it.) In the same build
GN's own host tests failed twice on the flaky test above and passed at
the third attempt; of the builder's last 60 builds on all pull requests
(18 to 21 December), 7
were red, each from those tests failing three times.

The eleventh (21 December) took the rest of what the build that uploads a
debug engine ships, none of it a test: `artifacts.zip` (with the tester,
`flutter_tester.exe`, which no step had linked), the Impeller SDK's
archive (`impeller_sdk.zip`: `impeller.dll` with its import library, and
`impeller.lib`, the static library of the same closure's objects), the C++
client wrapper's sources (`flutter-cpp-client-wrapper.zip`), the tester's
second program (`flutter_tester_opengles.exe`, over ANGLE: GN's group of
the two builds it beside the first and no archive holds it, so it is a
label of its own) and the Dart SDK's archive (the prebuilt SDK's tree).
Four were built and moved into the step. The Dart SDK's archive was not:
its 847 entries on one command line are more than the 32,767 characters
Windows starts a command with. The archive rule hands its script a long
list in a params file since (`build_defs/dist/zip_bundle.bzl`), and the
twelfth and thirteenth trials (the same day) built the archive, with GN's
847 entries; it moved into the step. In the thirteenth the shell's suite
failed on trial for the first time, on the flaky test above, in both of
its runs.

So the probe's last stage but one is the converter on the machine: the
comparison
of every checked-in generated file with what this host generates
(`gn_to_bazel --check`, the words of the Linux step "Check generated Bazel
files") and the converter's unit tests, both under the Dart a fetch
converts with. Like every command of the probe they fail nothing; what
they find on a Windows host is in the report. Their first run there found
three things. Of the checked-in generated files, 36 came out with a CR in
them: the checkout has the GN files with CR LF, and GN keeps the CR at the
end of a comment. One of the 36 had another token for a directory of the
Android embedding's dependencies, a tree DEPS does not fetch for a Windows
host: the converter had asked the checkout whether the path was a
directory. And six of the converter's own tests expected a path or a file
as the other hosts write it. Each is answered in the converter since
(`tools/gn_to_bazel/README.md`, "Fetch-time conversion"), and a check that
fails now says at which line the two texts first differ. And after the trial the
report has what the suites' launcher said in the logs of the steps' and
the trial's tests: which suites it ran from a short link, and the path
that was too long -- as the machine has it, where the lengths above are
computed. And it has how many tests each of those logs says ran (the
`ran:` lines; gtest-parallel numbers each test as it ends, and a program
whose main is Google Test's own counts at its end): Bazel shows the log of
a failed test alone, so that a suite that passed after running nothing
would look like one that ran everything. GN's own run of the same suites,
on the same machine and with the same runner, is what the numbers are held
against.

Between the install's stage and the converter's stand two that build
nothing. The first is `resources`. A Windows machine is the one place
that has a DLL as
GN built it -- its resource scripts compiled by the Windows SDK's `rc.exe`
-- and as this build did, with clang-cl's preprocessor and `llvm-rc`. The
stage lists the resources of both with the clang package's `llvm-readobj`
(of `vk_swiftshader.dll` and `vulkan-1.dll`: GN's in its build directory,
Bazel's beside the Vulkan surface's suite), and the
report has each resource's type, name, language,
size, a digest of its bytes and the texts in them, then for Bazel's copy
whether it has GN's resources byte for byte, or which differ and by which
texts. The driver's two resources were GN's, byte for byte, the first time
the stage ran (19 December) -- and GN's copy calls itself a 32-bit library
in its version resource: Microsoft's compiler leaves `_WIN64` undefined for
a script, which the rule's preprocessor does too. The loader's one
resource, its version, was GN's byte for byte as well, the first time a
machine built the loader (20 December).

The second is `artifacts`: the files a Windows build ships, as far as both
builds have made them on the machine. Of each binary -- five DLLs
(`flutter_windows.dll`, `flutter_engine.dll`, `libtessellator.dll`,
`path_ops.dll`, `impeller.dll`) and four programs (`flutter_tester.exe`,
`flutter_tester_opengles.exe`, `impellerc.exe`, `font-subset.exe`): GN's
default
target links all nine -- the report has the size, how many names it exports,
the DLLs it imports from, and the name of its PDB as the binary holds it --
GN's link writes the file's path on the machine there, this build's the
file's name alone (`docs/toolchains.md`) -- then its sections with their
sizes in the file and the size of the PDB beside it, and then, for Bazel's
copy,
whether its exports and its imported DLLs are GN's name for name, or which
names only one of the two has. Of each archive -- the seven of the build
that uploads a debug engine -- it has the entries with
their sizes, and the same comparison of their names. GN's default
target writes two of the seven (`impeller_sdk.zip`, `font-subset.zip`);
for the others the names that GN's command for the archive gives its
entries stand for GN's copy: the build directory's `toolchain.ninja` has
the command of every archive, built or not (`build/zip.py -o <archive>`
and `-i <source> <name>` for each entry), and a source that is a directory
stands for the files under it, so that the Dart SDK's archive is held
against the prebuilt SDK's tree file by file. The comparison of names is
one of sets; the stage then says whether the names both have come in GN's
order, with which modes each archive stores its entries, and, where GN's
archive is there, which entries have another mode. The lists in full are
files of the logs directory (a line of the report is cut).

The last stage, `tests`, runs unit tests on trial (`TRIAL_TESTS`): the
tests of scripts whose subject is how a host treats a file -- the modes an
archive stores, a params file's line ends -- and of the trial script
below. Their Bazel targets are incompatible with Windows until the files
have passed here, run by the machine's Python from their own directories;
then they join the rules' tests on that machine, as the tests of the
install's Windows program have, and after them (22 December) those of the
two scripts about files. A file with new cases stays for another
trial, or comes back for one: a case that no Windows machine has run is as
new to it as a file, and one such case, in a file the rules' tests already
ran there, once turned the builder red.

**The six host builds are the builders' own under Bazel**
(`ci/builders/windows_host_engine.json`: `ci\host_debug`, `ci\host_profile`
and `ci\host_release`; `windows_arm_host_engine.json`: the same three for
arm64, which an x64 machine builds). Each file says `--no-rbe --bazel
--bazel-rbe` where it said `--rbe`, and asks the sync for bazelisk
(`download_bazelisk`), as
the Linux and Mac builds' files do. The recipe then does what it did under
GN -- `tools/gn <flags>`, with `--no-lto` after them in a presubmit, `ninja
-C out/ci/host_debug <the build's targets>`, the uploads -- and `tools/gn`
finds the build among the table's `windows` builds (the install there is a
batch file that starts `build_defs/dist/install_files.py`, since Windows
starts no shell script). What a presubmit's Windows framework, tool and
plugin tests take from the bucket for the x64 builds is Bazel's from
there on. No presubmit takes what the arm64 builds upload, and none runs
it: no test builder of a presubmit is an arm64 Windows machine. What a
presubmit shows of those three is that they build, and what their archives
hold beside GN's (below); a program of theirs has not been started. The
Android builders' Windows `gen_snapshot` (`windows_android_aot_engine.json`,
six builds) is the builders' own under Bazel as well (further down), and so
is the unit-test builder's build (above). The test builder's own build,
`ci\host_debug_unopt`, is GN's.

**The trial of a build that ships** is how each of the six came there,
and the Android builders' six after them: a test step of `Windows
windows_unopt`, right after the probe, `windows_trial.py --builder-file
<file> --build <name> --budget <seconds>`. The builder file has no such
step at present: the one Windows build that is GN's still is the builder's
own, which the probe tries (above).
Neither of the two can fail the build, and the recipe stops at the first
test that does; so what they report comes before the tests that can -- GN's
own, with a test of upstream's that fails now and then, and the port's real
steps. The Windows builds that upload an engine are other builders': their
file wants no tests among them, and they are the first stage of a
presubmit, which every other build waits for. So a build that is still GN's
is tried here, where nothing waits: the script reads it from its builder
file, gives its flags the form a Bazel build's have (`--rbe` as `--no-rbe
--bazel --bazel-rbe`), and runs the builder's own sequence in the build's
own directory, which this machine has not got -- `tools/gn <flags>`, then
`ninja -C out/<the build's directory> <the build's targets>`. A build that
is Bazel's already it refuses: what the bucket holds for that one is its
own upload.
Then each archive the builder uploads is held against GN's own of the same
commit: the engine's builders have uploaded theirs by then, to the bucket
the framework's tests take a presubmit's engine from, which anyone can
read. The report says of each archive whether its entries are GN's and in
GN's order, which have other sizes, bytes or modes, and of each DLL and
program in it what it exports and imports and how large its sections are
on either side; the lists in full are files. The trial gives the build one
word of its own, `--keep_going`, so that one run names every failure where
a builder's own build stops at the first, and the report quotes the lines
of the build's output that name one. The build has a time limit -- one that
is cut off leaves the compiles the workers finished in their cache, and the
next presubmit's starts with those -- the directory is removed again, and
the exit status is 0 whatever was found. A Windows bot's install asks for
no convenience links, as the builder's other Bazel steps do.

Two more builds were tried the same way, each as a presubmit builds it.
Their own flags ask for ThinLTO (`--thin-lto`). A presubmit builds without:
the recipe puts `--no-lto` after the flags of every engine build of a
presubmit that lack it, and GN's archive of a presubmit is built so. The
trial does there what the recipe does -- `tools/gn` then finds the build by
its own flags and turns its link-time optimization off
(`bazel_ci.match_build`) -- so what it builds is what the builder would
build in that presubmit, and what it is held against is GN's archive of the
same commit.

CI's release build (`ci\host_release`) was the first build of the release
runtime mode (the precompiled runtime, its `gen_snapshot`) that a Windows
machine made under Bazel. It built there the first time it was tried (22
December), in eleven minutes with nothing of it in the workers' cache, and
in two the next time. The archive has GN's ten entries, in GN's order and
with GN's modes, seven of them the same bytes; the Windows shell's DLL has
GN's 165 exports and 26 imported DLLs name for name and is 26,624 bytes
larger than GN's, `gen_snapshot.exe` GN's nine imported DLLs and is 512
bytes smaller.

CI's profile build (`ci\host_profile`) was tried after it. Its archive has
the release build's entries and one more, `libvmservice_snapshot.dll`: the
VM service isolate's AOT snapshot, which the build's own `gen_snapshot.exe`
writes as assembly, so that no other host can make the file
(`docs/toolchains.md`, "A snapshot's DLL"). It built the first time too (22
December, eleven minutes): GN's eleven entries in GN's order with GN's
modes, seven of them the same bytes; the snapshot's DLL has GN's two
exports and no imported DLL, a code section of GN's size, and 1,536 bytes
less data -- about what the source files' names make, which GN's snapshot
has with the checkout's absolute path (`docs/artifacts.md`). The two
trials have left the builder again, for the one below.

No presubmit builds with link-time optimization, so the toolchain's ThinLTO
(`docs/toolchains.md`) had been read in command lines and never built. With
`--own-flags` the trial leaves the recipe's `--no-lto` out, and the build is
a postsubmit's: every compile with `-flto=thin`, the links lld-link's
ThinLTO, and the `gen_snapshot.exe` that writes the VM service's snapshot a
program of that build. GN's archive beside it is still the presubmit's,
built without: the entries, their modes and what a binary exports and
imports compare; the sizes do not, and the stage that holds two PDBs
against each other is left out.

The profile build was tried so first (`--build "ci\host_profile"
--own-flags`), and built the first time (22 December, nine minutes): GN's
eleven entries in GN's order with GN's modes; the Windows shell's DLL with
GN's 165 exports and 26 imported DLLs name for name, `gen_snapshot.exe`
with GN's nine imported DLLs, the snapshot's DLL with GN's two exports.
Beside the archive GN's builder made of the commit the branch stood on --
a postsubmit's, with ThinLTO, taken by hand from the bucket the engine's
releases are served from -- the shell's DLL is 24,576 bytes larger in 23.8
million, `gen_snapshot.exe` 512 bytes smaller and the snapshot's DLL 1,536,
each section in GN's place. That trial has left the builder again too.

The release build was tried so next (`--build "ci\host_release"
--own-flags`), and built the first time as well (22 December, eleven and a
half minutes, nine of them the wrapped Dart build's 2,173 compiles on the
workers): GN's ten entries in GN's order with GN's modes, the shell's DLL
with GN's 165 exports and 26 imported DLLs name for name, `gen_snapshot.exe`
with GN's nine imported DLLs. Beside GN's postsubmit archive of the commit
the branch stood on, the shell's DLL is 24,064 bytes larger in 22.7 million
and `gen_snapshot.exe` 512 bytes smaller, each section in GN's place. Of
Bazel's actions 1,993 came from the workers' cache -- 1,995 of the tools'
2,115 compiles have the command line they had in the profile build -- and
3,560 ran there. That trial has left the builder again too.

**The arm64 debug build** -- `ci\host_debug_arm64` of
`windows_arm_host_engine.json`, the build an x64 machine makes for Windows
on arm64 (`tools/gn --windows-cpu arm64`) -- was tried first, and built the
first time (23 December, eleven minutes with nothing of it in a cache,
nearly ten of them the wrapped Dart build's 3,213 compiles on the workers).
GN's builder builds it too, so the bucket holds GN's archives of the same
commit: the seven archives have GN's entries and GN's modes, and GN's order
but for the two whose order differs in the x64 build as well; each of the
16 DLLs and programs has GN's exports and imported DLLs name for name, the
Windows shell's DLL 165 and 25, and that DLL is 9,728 bytes larger than
GN's in 45 million. The report says besides which machine each DLL and
program is for: arm64 on both sides, but for the `gen_snapshot.exe` beside
the engine's DLL, x64 on both, which GN builds with its host toolchain and
which runs where an application is built. That trial has left the builder
again.

**The arm64 profile and release builds** (`ci\host_profile_arm64`,
`ci\host_release_arm64`) were tried next, each as a presubmit builds it,
and each built the first time (23 December, in twelve minutes and in five
and a quarter, most of either the wrapped Dart build's compiles on the
workers). The profile build's archive has GN's eleven entries and the
release build's GN's ten, in GN's order with GN's modes, seven of either
the same bytes. The Windows shell's DLL is for arm64 on both sides and has
GN's 165 exports and 25 imported DLLs name for name; it is 8,192 bytes
larger than GN's in 20.5 million in the profile build and 8,704 in 19.7
million in the release build. `gen_snapshot.exe` is for x64 on both sides
and 512 bytes smaller than GN's. The profile build's snapshot DLL -- the
first AOT snapshot for arm64 that the build's `gen_snapshot` wrote on a
Windows machine under Bazel -- is for arm64 on both sides, with GN's two
exports and no imported DLL, a code section of GN's size and 1,536 bytes
less data, as the x64 build's has. Those trials have left the builder
again.

**The same two builds were then tried with their own flags**
(`--own-flags`), which is with ThinLTO, and each built the first time (23
December; the profile build in thirteen minutes, ten of them the wrapped
Dart build's compiles on the workers, the release build in seven). A
compile then writes bitcode, and the code for arm64 is generated in the
links -- the part of these builds that only a Windows machine could try:
the Linux hosts the port is written on compile for arm64 Windows, with
ThinLTO as without, and have none of the Microsoft libraries a link for
arm64 needs. The tools' compiles have the command lines the x64 builds'
had with ThinLTO, which those builds' trials had left in the workers'
cache the day before: 2,114 of the profile build's actions came from
there, and its own 3,392 compiles ran. Each archive has GN's entries in
GN's order with GN's modes; the shell's DLL, for arm64, GN's 165 exports
and 25 imported DLLs name for name, `gen_snapshot.exe`, for x64, GN's nine
imported DLLs, the snapshot's DLL GN's two exports. Beside the archives
GN's builder made of the commit the branch stood on -- a postsubmit's,
with ThinLTO -- the shell's DLL is 5,120 bytes larger in 21.5 million in
the profile build and 6,656 in 20.4 million in the release build,
`gen_snapshot.exe` 512 bytes smaller in both and the snapshot's DLL 1,536,
each section in GN's place. Those trials left the builder when the builder
file gave the three builds to Bazel.

**The Android builders' `gen_snapshot.exe` is the builders' own under
Bazel too** (`windows_android_aot_engine.json`: six builds, each one ninja
target,
`archive_win_gen_snapshot` -- the program an Android application is compiled
with on a Windows machine, zipped). GN's own record of the six says what
they are. A stage of the probe asked GN for it (23 December): for each of
the six `tools/gn` wrote the build directory from the build's own flags,
nothing was built, and the report kept `args.gn`, the ninja files and the
commands of the build's one target. The stage has left the probe again, as
it had once before, when the host builds' record had been read. Each build
compiles about a thousand files of the Dart VM for the host (1,018 in a
release build, 1,060 in a profile build) and links one program, in Windows
toolchains alone: on a Windows host GN's `current_os` is Windows whatever
the target, and no Windows checkout has the NDK. For Android arm64 and x64
the host is the machine's own, x64. For 32-bit arm `tools/gn` sets
`host_cpu` and `current_cpu` to x86, and the program in
`android-arm-<mode>/windows-x64.zip` is a 32-bit one, whatever the archive's
name says. `enable_lto`, which all six have, puts no flag on any of their
compiles -- GN's Windows toolchain has ThinLTO or nothing -- so a
presubmit's `--no-lto` changes no command. Under Bazel the build is the
wrapped Dart build in a mode of its own (`docs/wrapped_gn_builds.md`: the
host's `gen_snapshot` alone, no library, no NDK) and the archive's zip; the
six have configurations (`windows_android_profile` and its five siblings:
the Android platform of the CPU and the mode) and installs. Tried first, as
a presubmit builds them (23 December): `ci\android_release_arm64`, whose
program is made the way the arm64 host build makes its own, and
`ci\android_release`, the first x86 build of this port. Both built the
first time, in 487.5 and 133.8 seconds, each with its 1,018 compiles on the
workers and none from the cache. Each archive has GN's two entries in GN's
order with GN's modes and the licence byte for byte; the program is for
GN's machine -- x64, and x86 for 32-bit arm -- with no export and GN's nine
imported DLLs, and 512 bytes smaller than GN's (4,844,032 for 4,844,544 and
4,130,816 for 4,131,328), in its read-only data alone, as `gen_snapshot.exe`
is in the host builds' archives. Tried next: `ci\android_profile_x64` and
`ci\android_profile`, the CPU and the mode those two did not have.
Both built the first time as well (29 December), in 477.0 and 127.8
seconds, each with its 1,060 compiles on the workers and none from the
cache, and with the first pair's findings: GN's two entries in GN's order
with GN's modes and the licence byte for byte; the program for GN's
machine, with no export and GN's nine imported DLLs, and 512 bytes smaller
than GN's in its read-only data alone (5,543,424 for 5,543,936 and
4,739,584 for 4,740,096).
The other two, `ci\android_profile_arm64` and
`ci\android_release_x64`, were not tried one by one: each has a CPU and a
mode that had built. Then the builder file gave the six to Bazel -- each
says `--no-rbe --bazel --bazel-rbe` where it said `--rbe` and asks the sync
for bazelisk, as the host builds' files do -- and the trials left the
builder. Unlike the arm64 host builds' archives, these are used in a
presubmit: Windows builders build Android applications with them
(`Windows build_android_host_app_with_module_aar` fetches all six). A trial
held an archive against GN's and started nothing of it: the program first
runs where those builders compile an application with it.

The x64 debug build's trial ran in six presubmits
with one result: GN's entries and modes in every archive, 30 of the 36
entries of `artifacts.zip` byte for byte, and the differences
`docs/artifacts.md` lists -- the largest the shell's DLL, 27,648 bytes more
in 47 million, by the two PDBs' account different copies of the same inline
functions that the two links keep. It left when the builder file gave the
three builds to Bazel: from then on the bucket holds Bazel's archives for
them, and a trial would hold a build against itself.

A trial's time is its step's word, and the step's own limit five minutes
more: the probe and the trials stand before the builder's own tests, which
need the rest of the builder's time. The debug build's trial had 25
minutes and a build with ThinLTO 40, most of the 75 the two limits made
together. The flag is in every
compile's key -- 5,555 of Bazel's, the build's own 3,440 and its tools'
2,115, and the wrapped Dart build's 1,789 -- so the first such build found
none of them in the workers' cache. The release build, after it, found the
profile build's tools there and compiled its own anew. The links run the
ThinLTO backends on the machine.
The profile build's first run, as a presubmit builds it, took eleven
minutes for 3,560 remote actions of Bazel's and 1,789 of the wrapped Dart
build's; its first run with ThinLTO took nine, for 5,553 and 1,789; the
release build's with ThinLTO eleven and a half, for 3,560 and 2,173.
Each trial's report says how far off the task's deadline is as the recipe
hands it to the step (`LUCI_CONTEXT`). It is the step's own: a step limited
to 1,800 s read 1,799, with more than an hour of the builder's time left.
Nothing uses the number yet.

Where both archives hold a binary's PDB -- the Windows shell's DLL ships
with its own -- the trial's last stage, `pieces`, holds the two links
against each other. A PDB says what its link was made of, and
`llvm-pdbutil` lists it: the object files, the pieces of them the image is
laid out of, each with its section, its size and a checksum of its bytes
as the object file has them, and the names of addresses. A piece is the
same on both sides when those three are, wherever either link has put it.
The report says how much of each section is the same pieces, and of the
code that is not, which object files it comes from and which names it
has; the list in full is a file, zipped. The stage is there since the
first trial, whose DLL had GN's exports and imported DLLs name for name
and 31,744 bytes more code than GN's.

GN's own description of those builds -- `args.gn`, the ninja files, the
commands of each build's targets and every target's description, for the
debug, profile and release builds of x64 and arm64 -- was taken once on
this machine by a stage that has left again (21 December 2026); it is what
the optimized configuration was first held against, by analysis.

`bazel_ci.py test --rbe` on a Windows host adds the root `.bazelrc`'s
`--config=rbe_win`: the C++ compiles run on Windows workers of the RBE
instance, the ones GN's reclient build there uses, and everything else on
the machine -- but for a wrapped GN build's compiles, which the wrap's flag
beside the config takes to the same workers (further down). The workers
are not named in the repository. Their platform's properties are an
internal package's, in the reclient configuration that gclient's `use_rbe`
syncs into a checkout;
`@rbe_windows` reads them on the machine into a platform, and the config
names that platform by its label
(`build_defs/repositories/rbe_windows.bzl`). So a printed command, Bazel's
list of its rc options and the commands a build shows have a label and no
value; `bazel aquery` and an execution log would have them, and no step
runs either there. A checkout without that configuration names no workers,
and a build that asks for the config ends saying so. The builder's first
Bazel step asks for it (above). The probe ran it first (16 December),
without a disk
cache and with nothing of this build in the instance's cache.
`fml_unittests`: 606 compiles on the workers, the suite passing, in 87 s.
Then the eleven labels of the builder's step: 4,471 compiles on the
workers in six and a quarter minutes -- the bot's own cores take sixteen
and a half for the step -- and ten more failing there. Those were the
sources that embed the shaders: each included its header by the build
directory's absolute path on the bot, which a worker does not have.
`impeller/tools/xxd.py` wrote that path on a Windows host where it writes
the header's file name on the others (it took what follows the last forward
slash of an absolute path). It takes the base name now, and
`//build_defs/impeller:xxd_test` holds it to that with a Windows host's
paths on any host. No sandbox of a Windows host would have shown it: there
is none. The next run (17 December) was on another bot. Of `fml_unittests`
all 606 compiles came from the instance's cache, and the suite passed in
31 s: a compile's key does not depend on the bot. Of the eleven labels'
compiles 4,470 came from the cache and 11 ran, the ten among them; 7 tests
of 7 passed, in 85 s. And the step's own command with `--rbe` passed, 8
tests of 8, which is what the step waited for. What the config leaves on
the machine in every build is the wrapped GN build of the Dart VM, seven
minutes of a bot's 16 cores: the instance takes no result from a client,
so the next build finds nothing that a bot built itself. Hence the wrap's
flag, which sends that build's compiles to the workers one by one (further
down).

The config fetches a cache hit's outputs when it takes the hit
(`--remote_download_outputs=all`); Bazel's default leaves them with the
instance until an action on the machine asks. A presubmit's
`ci\host_release_arm64` showed what the default can cost there (29
December): 72 seconds in, after 4,958 hits, an archive step asked for an
object that the instance had a record of and no longer had -- "lost inputs
with digests" -- and Bazel's answer, the whole build again, stopped on the
Windows machine at "Failed to delete stale downloads ... (Permission
denied)". Why that one object was gone is not known: the presubmit before
it had built the configuration five days earlier, and none of that engine
stage's other builds that ran Bazel, 70 of them, lost anything. Fetched at
the hit, a missing object makes the hit a miss and the compile runs again:
so Bazel's remote spawn runner reads (8.8.1), and no build has had to show
it yet -- the next presubmit, the first with the setting, took that
build's 5,505 hits with their outputs, the object among them. It costs
little here, as on a Mac: only compiles run on the workers and nothing the
machine builds is uploaded, so every hit is a compile, whose object an
archive or a link on the machine takes anyway. In that presubmit the build
took 177 seconds (179 on 23 December, with the default), and the five
other host builds between 3 per cent less and 5 per cent more than in the
presubmit that lost the object. One of them, `ci\host_profile_arm64`, ran
one compile on the machine that had been a hit in the two runs before,
without a word from Bazel: the local fallback, from what is not known.
The Linux builders keep Bazel's default -- there the archives and links
run on the workers too, and a build counts on leaving what they take with
them -- and with it Bazel's own remedy for a lost object, the build again,
which no builder has had to show.

`bazel_ci.py test <labels>` runs on a Windows host (`tools/gn --bazel` does
not yet: no builder file's Windows build is Bazel's). In a checkout with
the Visual Studio package -- depot_tools records it in
`win_toolchain/data.json`, which the build's `@win_toolchain` reads, and
GN's `vs_toolchain.py` a copy of it -- the module adds three things to its
commands (`windows_settings`): the package's runtime directory before
`PATH`, for Bazel's own program; `BAZEL_SH`, the first `bash.exe` on `PATH`
outside the system directory unless the variable is set already, so that
Bazel's client, its server and its sh toolchain take one shell where each
would look for itself; and `--action_env=PATH=` with
`--host_action_env=PATH=`, the runtime directory followed by what Bazel
gives an action by itself under the strict action environment: the shell's
directory, the other one of an MSYS root's `usr\bin` and `bin`, and three
directories of Windows' own. The programs Bazel brings for an action -- its
test wrapper, a script rule's launcher -- load the runtime as its client
does, and one bot has it in its system directory where the next has not. A
checkout without the package, a developer's with an installed Visual
Studio, gets none of the three. A Windows bot's commands have no `TMPDIR`
of their own: Bazel hands its actions `TMP` there, and has no sandbox to
keep them to it. A Windows bot's file for the wrapped GN builds -- the
task's metadata server, for the reclient proxy inside their action -- is
not in its home directory but at the output user root of the Bazel
command: an action's environment names no home directory there for
`gn_build.py` to look in, and the machine's home outlives the task. A
wrapped build reads it when it has the flag for its compiles on the RBE
workers, which `--rbe` adds on that host as on the others since the
probe's fourth trial of it (below); without the flag a wrapped build
compiles on the machine, six minutes of a bot's cores for the Dart VM.
With the flag the proxy listens on a named pipe of its own, and
reclient's exec root is the directory that holds both the build's GN root
and the checkout -- GN finds the Visual Studio package where depot_tools
laid it, in the checkout, and reclient takes no input from outside its
exec root. The proxy is started by its real path, not through Bazel's
execution root: a repository there is a junction, and the proxy, which
resolves its own place to find the dependency scanner beside itself, does
not get through one (the probe's first trial: the proxy stopped saying
that the scanner was not beside it, and the build compiled on the bot).
The second trial's proxy started, and of 1,814 compiles 53 ran on the
workers and came back; the others the bot compiled, because reclient's
scanner did not find headers of the Windows SDK that were there. It opens
a header by the build directory, GN's relative path to the package (up to
the task's directory and down the checkout) and the header's own, joined:
the four lookups its log shows were 260 characters long each, the files
that named them 245 to 254, and 260 is Windows' limit for a program not
built for long paths. The trial ran under the probe's own home then, four
characters longer and a directory deeper than a step's; in a home of a
step's shape (above) the same headers come to 253. The third trial ran in
such a home: the scanner found every header, all 1,814 compiles went to
the workers, and 1,748 of them failed there and were compiled on the bot,
which made the build slower than with no proxy. The one failure the
report showed whole was for want of a header, `intrin0.h`, which the
compiler itself brings; and a compile on Linux stops at the same line
with the same error when it has the package's headers that the scanner
would send and none of the compiler's own. The wrapped build's root has
the compiler by links, a file at a time, and started through a link clang
on Linux takes its executable's real path to find its own headers: on the
bot that would have the scanner list them in the checkout, and a worker,
with the compiler where the link was, find none beside it. So GN is
told of the compiler where it really is (`clang_base_path`), as it is of
the Visual Studio package. The fourth trial had it so. Started through the
root's link the compiler printed the checkout's directory as its own, and
the root's only with `-no-canonical-prefixes`: clang does resolve the link
on that host. And all 1,814 compiles were compiled on the workers, none on
the bot, and the Dart VM's test passed. With nothing of the build in the
instance's cache that took nine minutes, where the builder's step takes
five and a half on the bot's own cores: each compile waited six minutes at
the median for a worker, the instance's Windows workers taking seven or
eight to work through 1,800 compiles at once. That is a first run's price;
the compiles are in the instance's cache since, for every build that makes
the same ones.
What the script does for the proxy on that host is a file of its own,
`build_defs/gn/gn_build_windows.py`, loaded there and an input of a
Windows host's wrapped builds only: it is found out a run of a bot at a
time, and a change of it runs no other host's wrapped build again.
The builder's step has the flag since, through `--rbe`. And a Windows
bot's test command ends with its server's shutdown (`end_server`): the
bot's Bazel state is in the task's directory, which the machine removes
with the task, and Windows removes no file that a process has open, as the
server would for five more minutes. The commands are
printed, and written into `build.ninja`,
as Windows splits a command line, and a failed test's log is found from
Bazel's `file:///C:/` URI. `bazel_ci_test.py` runs these branches on every
host: the module takes the host's word from one function.

What its runs have shown (12 December 2026). The machine: Windows 10 on 16
processors with 64 GB; an account that can make symbolic links, hard links
and junctions, and long paths enabled; an MSYS bash, no Java, no `cl.exe`
on `PATH`; git with `core.symlinks=false`, and `.bazelrc`, `MODULE.bazel`
and the shell scripts with CRLF line ends (the repository's
`.gitattributes` said `text=auto` and no more of them). With such line
ends -- tried on Linux, in a checkout made with `core.eol=crlf` -- loading
and analysis work, Bazel rewrites `MODULE.bazel.lock` (it records a digest
of the Starlark files, which is another for a CRLF file), and every test
whose launcher is written from Starlark text, or runs a checked-in script,
fails at its first line; so `.gitattributes` now pins LF for the Bazel
build's files and for the engine's shell scripts. GN's
build: the Visual Studio package with MSVC 14.34 and the Windows SDK
10.0.22621, which the compiles reach through `/winsysroot` and the links
through an environment file; 1,544 GN targets in 208 packages, of which
eight of the engine's own have no generated `BUILD.bazel`: Skia's five,
which have none on any host, and `shell/platform/windows`, its
`client_wrapper` and `build/dart/test`. Bazel: the bazelisk package's
program is a file named `bazelisk` on Windows too, without `.exe`, and
Windows starts it as it is; bazelisk fetches Bazel. Bazel's own program
loads `msvcp140.dll`, `vcruntime140.dll` and `vcruntime140_1.dll`, and the
bots differ in where they have them: on one it did not start (exit status
0xC0000135); on another the three were on `PATH` before the probe put the
package's `sys64` there, and Bazel's detection of a C++ toolchain found an
installed Visual Studio 2019 besides. So a build counts on neither, and
names the package's directory. With it Bazel runs: a batch and a shell
genrule build (the bots have an MSYS bash); rules_cc's Windows toolchain
rule, written out for the checkout's clang-cl and lld-link and the package,
compiles, links and runs a program both ways (`/winsysroot`, and `INCLUDE`
with `LIB`), with the static runtime of GN's builds; a C++ test and a shell
test pass, their runfiles copies rather than links; and an action runs on
a Windows worker of the RBE instance with the bot's credentials. The
package has no `VCVARSALL.BAT`, which the detection looks for: told where
the package is, it finds no compiler there. The repository's own targets
did not load on a Windows host: two module extensions named the host's Dart
SDK and clang, which had repositories for Linux and macOS alone, and have
them for Windows now. ninja is in `third_party/ninja` at the repository's
root.

The wrapped GN build of the Dart VM (16 December). The prebuilt Dart SDK's
programs, which are inputs of that build, have their `.exe` names there.
The action lays its 19 thousand links in seconds. And GN, told of its
scripts' interpreter by a path relative to the build directory, ran its
first script with no interpreter at all (`Could not execute interpreter`):
a Windows GN looks for a relative name in its own working directory and
along `PATH`. So a wrapped build names the interpreter as a file of GN's
root, on every host (`docs/wrapped_gn_builds.md`). With that, and with two
variables that the scripts of GN's Windows toolchain read from the
environment and an action's does not have (the Visual Studio release of
the package, and `PATHEXT`), the build passed on a bot the same day: 19
thousand links in 20 s, GN's generation in 4 s, ninja's 1,825 edges in 375
s on the bot's 16 cores, and the wrap's test started the VM. `cmd.exe`,
asked there in a bare environment, gave itself three variables: `COMSPEC`,
`PROMPT` and a `PATHEXT`. The release that the wrapped build is given there
(`@win_toolchain`'s `VS_VERSION`) is `2022`.

## What a recipe change would do differently

Everything above works around one fact: the recipe only knows `tools/gn`,
`ninja` and a list of script steps. With a change to flutter/recipes
(`engine_v2/builder.py`, `build_util`, `shard_util`) the same build would be
simpler, faster and better reported:

1. **A `bazel` tool beside `ninja`.** A build's `ninja` block gains a
   `"tool": "bazel"` (the recipe already dispatches on `ninja.tool`), and the
   recipe runs `bazelisk run --config=<name> <install> -- out/<dir>` itself:
   no `tools/gn --bazel`, no synthetic `build.ninja`, no table of flags to
   match -- the builder file names the configuration directly
   (`"bazel": {"config": "ci_host_debug_unopt", "install": "..."}`). The
   flags-to-configuration mapping stays in the converter for `et`.
2. **`bazel test` as the test step, with its results.** `run_tests.py` is
   bypassed: the recipe runs `bazelisk test --config=<name> <suite>` and
   uploads the Build Event Protocol (`--build_event_binary_file`) or the
   test.xml files to ResultDB (`rdb stream` around the step, or the BEP
   uploader), so that every test case is a result in LUCI rather than a line
   in a step log, with history, flake detection and the tree-closing rules
   that come with it. Failed tests' logs stop being copied by hand.
3. **bazelisk and Bazel from the recipe's dependencies, and a named cache
   for the output root.** `flutter_deps` provides tools by CIPD package
   (`open_jdk`, `goldctl`, ...); `bazelisk` joins them, and Bazel's own
   release is fetched once into a named cache rather than per task, with
   `BAZELISK_HOME` and `--output_user_root` set by the recipe to named
   caches the infra sizes and evicts -- the one place on a bot that
   outlives a build, which the recipe's clobber of the `builder` cache
   today denies to anything under the checkout. With it a bot's second
   build of a configuration is incremental; today every build is cold.
   The caches belong in named caches too. The repository cache
   (`--repository_cache`, the downloaded external repositories) is in a
   bot's home directory today, which on nine Linux bots in ten is less than
   a day old: a linux_unopt Java drone on a VM that has not run one
   downloads the Android embedding's test
   dependencies -- 99 Maven files, 2.2 GB, the Robolectric
   android-all jars most of it -- about 40 s of the step on a bot (and the
   reason the Maven files come through Google's mirror of Maven Central: repo1.maven.org
   rate-limits the bots' shared addresses). The disk cache and the repo
   contents cache, which nothing bounds in a home directory, are the
   task's and off ("Bazel's state", above): in a named cache a Mac would
   keep the objects its links read and its wraps from build to build, and
   every bot its unpacked repositories.
4. **The rest of remote execution.** The execution itself is in, above: the
   RBE instance needed nothing outside this repository, since every bot
   already holds the credentials for reclient. What a recipe change adds:
   `--bes_backend` for invocation pages beside the step log; the wrapped GN
   builds taken out of the bot's critical path (a named cache for the
   output root, or the Dart runtime as a prebuilt the recipe fetches); and
   the Mac builders' remaining local actions (links, lipo, dsymutil,
   codesign, the Swift modules) on a
   Mac pool of the instance -- their compiles already run on the Linux
   workers. The Robolectric tests stay on the bot by measurement: the
   instance's 2-vCPU workers run a class 7–10× slower than a bot's eight
   cores and each would materialize the 2.3 GB of android-all jars and
   JDK; six abreast on the bot with C1 and the serial collector is
   the better shape.
5. **Archives from `bazel-bin`, no install.** The install exists to lay out
   GN's directory for the recipe's `archives` paths and generators. A recipe
   that asks Bazel for the artifacts (`bazel build //engine/src/flutter/
   build/archives:artifacts` and `bazel cquery --output=files` for the paths,
   or an install into a directory named by the recipe) drops the GN layout
   from the build and the `--target-dir` from the configuration. The global
   generators (`verify_exported.dart`, the frameworks' packaging) would take
   their inputs as files rather than as `out/ci/*`.
6. **Sharding by Bazel rather than by drone.** Today a builder file splits
   work into builds that each get a drone and a checkout. With the recipe
   driving Bazel, one drone can run `bazel test` over several
   configurations, or the tests of a build can be split with
   `--test_sharding_strategy` and Bazel's own `shard_count`, and the
   tester-drone shape (CAS of `out/<name>`, `tester_engine.py`) is not needed:
   the test runs where the build ran, from the cache.
7. **One configuration per builder, not per build directory.** Several
   builds of today's files differ only in `--target-dir` (CI's and the
   developer's `host_debug`): under a recipe that names configurations, the
   directory name stops mattering and `configs.bazelrc` shrinks to the
   configurations proper.
8. **The Mac and Windows hosts.** A Mac bot runs the same sequence since its
   builder files took `--bazel`; with the recipe driving Bazel, the Xcode
   selection (`osx_sdk`) and the code-signing step work on files Bazel
   names. Windows has no Bazel build yet; the recipe change is not the gate
   there.

In short: v1 proves the Bazel build on the bots with the recipe as it is, by
teaching three scripts of this repository to speak for it; the recipe change
makes Bazel a first-class tool of the builder, with its results, its cache
and its artifacts in LUCI's terms, and retires `tools/gn --bazel`, the
synthetic `build.ninja` and the `run_tests.py` dispatch.
