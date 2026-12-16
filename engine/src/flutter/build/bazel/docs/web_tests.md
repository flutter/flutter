# The web engine's unit tests

## The web engine's unit tests: felt's suites

`lib/web_ui/test` -- about 190 files in six test sets (`engine`, `ui`, `canvaskit`,
`webparagraph`, `skwasm`, `fallbacks`) -- is run by felt
(`lib/web_ui/dev`): a compile step (dart2js or dart2wasm per bundle, one
compile per file, into `out/web_tests/test_bundles/<bundle>/` with a
`results.json`), a copy step that lays the artifacts the tests load
(`out/web_tests/artifacts/`: CanvasKit's variants and skwasm from the web
build, flutter.js, test fonts, Skia's test images, the harness's host page)
and a run step: package:test's runner in process, its browser platform
replaced by felt's own (a shelf server serving the bundle, the artifacts and
a generated page per test; Chrome driven over the DevTools protocol for
uncaught exceptions and screenshots), one suite at a time,
`--concurrency=1`. `lib/web_ui/test/felt_config.yaml` names the sets, the
bundles (set × compiler × renderer), the run configurations (browser,
CanvasKit variant, cross-origin isolation, flags) and the suites; CI's web
test builders compile the bundles from the prebuilt SDK and run the Chrome,
Firefox and Safari suites; Firefox's run under Bazel there as well ("On
CI", below).

Under Bazel (`build_defs/web/web_ui_tests.bzl`; `lib/web_ui/BUILD.bazel`),
the same three steps are the build's. The tests import `package:ui`, never
`dart:ui`, so the compile needs no engine build: `web_ui_test_bundle` runs
felt's exact command from `@dart_sdk_linux_x64` over a package
configuration of package:ui, its path packages and the hosted packages of
**lib/web_ui's own `pubspec.lock`** (its versions differ from the
workspace's; `pub.lock.bzl`'s `PUB_LOCKS`, `pub_package_config(lock =
...)`), one action per file into a directory shaped as the bundle with a
one-file `results.json` -- `bundles/<bundle>/<file>`. Every file of
`test/` is an input of every compile (test files import other test files),
but the compilers say what they read (dart2js's `.deps`, dart2wasm's
`--depfile`) and the action hands Bazel the rest as its unused-inputs
list, so a test edit recompiles what imports it and no more. The compilers
name what they read by the paths of where the action ran -- the execroot,
a sandbox, a remote worker's directory -- and
`build_defs/web/unused_inputs.sh` finds the inputs among them by their
endings, wherever that was. The run is
felt itself: `dart_vm_kernel` compiles `dev/felt.dart` and puts the kernel at
`dev/felt.dill`, where felt's path derivation (engine/src is five
directories above its script) makes `engine/src/out/web_tests` beside it
its build directory. `web_ui_test_artifacts` lays felt's
`out/web_tests/artifacts` as one directory, the same for every test
(CanvasKit, skwasm and flutter.js straight from
`flutter_web_sdk_archive_release`'s entries -- the web SDK's layout is
felt's -- felt's test fonts with their `FontManifest.json`, `@google_fonts_for_unit_tests`
as the fallback fonts, `@skia//:resources_images_tree` less the invalid
files, the host page with `web_ui_host_page`'s dart2js of `host.dart`:
107 MB in 1,011 files, copied once); `web_ui_test` puts it and the
bundle there in the runfiles, felt's package configuration at the package's
`.dart_tool` for its server, and runs `felt test --run --suite=<suite>` on
the pinned `@chrome` (`CHROME_NO_SANDBOX=true` inside Bazel's sandbox) with
cwd `lib/web_ui` -- not in the runfiles themselves. felt's server serves a
file only when the file really lies in the directory served, and a runfiles
tree is links into other trees; so `build_defs/web/felt_test_run.sh` starts
felt from a tree it makes under the test's temporary directory: directories
of links to the runfiles' entries, in which the bundle and the artifacts are
links to their real directories (each is one directory of the build) and
the package's `lib/` and `test/` are copies (7.7 MB: dom_http_fetch_test
fetches a file of `lib/`, other tests their fixtures), with a `.dart_tool`
of its own, so that what felt writes there stays out of the runfiles.
One test target per file and suite, `<suite>/<file>`, a `test_suite` per
felt suite, `:chrome_tests` over Chrome's suites -- the CanvasKit
`chromium` and `full` variants, skwasm's cross-origin-isolated and
single-threaded runs, wimp, WebParagraph, dart2wasm's engine suite, the
fallbacks suites (whose bundle compiles a file twice, dart2wasm-skwasm
and dart2js-canvaskit side by side) -- `:firefox_tests` over Firefox's
(`@firefox`, the release the lock pins, through `FIREFOX_EXECUTABLE`; on
Linux felt starts an X display for it, the build's `Xvfb` below, inside
the sandbox) and `:tests` over both. A suite felt keeps off CI
(`enable-ci: false`: Firefox's wimp suite) is declared `manual`: out of
those three, run by its own name. The files run in parallel
(felt's browsers take a free debugger port now, not a constant). The tests
run with no network (`block-network`), and compare their screenshots all the
same: with baselines the build fetched from Flutter Gold beforehand
("Screenshots" below). With no network, and nothing of its machine but the
C library, a test runs wherever the build runs its actions: under
`--config=rbe` on a remote worker -- a container of 2 CPUs with a 64 MB
`/dev/shm`, no network and no X programs, which two of the launchers'
provisions below are for -- while the few files that fetch from the web by
design stay on the machine (`no-remote-exec`). Measured in December 2026
from an empty remote cache, 200 jobs: Chrome's 616 tests in 3 minutes of
wall time, their compiles included, and Firefox's 418 in 3 minutes; a
test takes about two and a half times as long on a worker as on a
workstation. A file that declares no test on a suite's browser is
left out of that suite (`exclude`: semantics_test on Firefox), since a run
of the file alone would report that no test ran.

With the prebuilt engine (`--config=prebuilt_engine`) the tests build no
web SDK. CanvasKit, skwasm and flutter.js are then the files the flutter
tool unpacked of the engine's `flutter-web-sdk.zip` into
`bin/cache/flutter_web_sdk` (`bin/flutter precache --web`; the BUILD file's
`:prebuilt_web_sdk`, an `unpacked_zip_bundle` over
`@flutter_bin_cache//:web_sdk`) -- the archive felt's copy step downloads
on a bot -- and the compilers are `bin/cache/dart-sdk`'s. Without the web
SDK there, a test's build fails with the command to run. What CI builds of
that archive does not change from commit to commit while the web engine's
sources do not (two commits of December 2026: all 316 entries
byte-identical, the zip's timestamps aside), so the web SDK gives a test
nothing new from one such commit to the next, and a run takes from the
remote cache what earlier runs left there. The Firefox step's first run on
a bot (December 2026) took 414 of its 418 results from the cache, where
runs of the commit before it had put them; a run from nothing on a
workstation, started as a bot starts the task, took all 416 that run on
the workers (the two tests that fetch from the web run on the machine every
time). An earlier measurement, 184 of 418 between two such runs, was the
runs' own fault: on a bot Bazel's local actions could write into the output
root, and the font library of a browser that ran there left files with
random ids in the runtime sysroot's font directories, which the tests on
the workers take as inputs -- no other run had those inputs, and a test
whose inputs Bazel read while such a file was being written got no result.
`bazel_ci.py` gives a bot's Bazel commands a temporary directory beside the
output root since then (`ci.md`).

The BUILD file does not repeat felt's configuration. `tools/gn_to_bazel`
reads `test/felt_config.yaml` -- the web team's source of truth, as felt's
own `dev/felt_config.dart` reads it -- and writes `lib/web_ui/felt_config.bzl`
beside the BUILD file: `FELT_CONFIG`, one dict of the five tables (compile
configurations, test sets with their directories, bundles with their set
and compile configurations, run configurations with their browser, suites
with their bundle, run configuration and artifact dependencies), the names
and the references among them; a run configuration's flags and variant
stay felt's, read from the YAML by suite name at run time, but for what
they make of a suite's keys in Flutter Gold (`gold_keys`, "Screenshots"
below). A sixth table is
not the YAML's: the test fonts, which felt's copy step names in its own
source (`dev/steps/copy_artifacts_step.dart`'s `copyTestFonts`: a family and
a file each, and the `FontManifest.json` entry it writes for them). The
converter reads that method as text, and strictly -- where the fonts come
from, where they and the manifest go, the shape of an entry -- so a font
felt adds or replaces is a rerun of the converter, and a method written
another way stops it with what it did not find, before the build's manifest
can differ from felt's. `--check` compares the generated file with both
sources as it compares the generated BUILD files. One macro
call, `web_ui_tests(name = "tests", config = FELT_CONFIG, browsers =
{...})`, declares everything above: the suites whose run configuration
names one of the browsers given (Chrome's and Firefox's: Chrome for
Testing's build for the host, Mozilla's Linux tarball or, on a Mac, its disk
image mounted with hdiutil as felt installs it -- CI runs the Firefox suites
on Linux, and on a Mac they are `manual`, run by name, until a Mac's run of
them is on record: a corporate Mac whose endpoint policy admits no browser
but Chrome cannot run them, and the build does not re-sign the bundle to get
around that; Safari's and Edge's need other hosts), the bundles those
suites run, one test per file
and suite -- the test sets' files are globbed from their directories, so a
new test file is a new target with no edit -- and the suites per browser
and whole. What the BUILD file still says is this host's: the browsers
(`@chrome`, `@firefox`, their variables and sandbox environment), the
files a suite leaves out, the files that need the network. A new suite,
bundle or set is an edit to felt_config.yaml and a run of the converter.

The browsers' system libraries come from the build, not the host. Chrome
and Firefox ship their own libraries but load the platform's from the
system -- GTK, NSS, X11, ALSA, D-Bus, some eighty shared
objects (`LD_DEBUG=libs`); Firefox fontconfig too, of which Chrome links a
copy of its own -- and a test took them from whatever the host
had. The build sysroot the engine compiles against (`@sysroot_linux_x64`,
Chromium's Debian bullseye tarball) names every one of them but cannot
supply them: Chromium strips its sysroot's shared objects to stubs for
linking (`libgtk-3.so.0` is 403 KB there, 8 MB whole), and a loader given
one asserts or faults. So the build fetches the same packages whole: the
build sysroot carries dpkg's metadata for its 640 packages
(`debian/<package>/DEBIAN/{control,md5sums}`), from which
`build_defs/repositories/debian_runtime_lock.py` maps the browsers' `NEEDED`
sonames to packages, adds Mesa (Firefox's WebGL on Xvfb is Mesa's
llvmpipe, which Firefox loads by `dlopen` rather than `NEEDED`; Chrome
brings its own ANGLE and SwiftShader) and Debian's fonts (DejaVu, and
Liberation, the metric-compatible stand-ins for Arial, Times and Courier,
with fontconfig's own rules, `fontconfig-config`), closes
over `Depends` (140 packages at the build sysroot's versions -- Mesa's
LLVM 11 the largest; architecture-independent data packages other than
those three, and the C library and compiler runtime, left out), finds each
file in snapshot.debian.org's immutable archive and pins its sha256 into
`debian_runtime.lock.bzl`; the `debian_runtime` extension
(`debian_runtime.bzl`) downloads them and unpacks each `data.tar` with
the engine's own llvm-ar into `@sysroot_linux_x64_runtime` (253 MB
unpacked; about a minute to fetch), then makes the two `conf.d` links
fontconfig-config's postinst would have made for the debconf defaults
(`10-hinting-slight.conf`, `70-no-bitmaps.conf`: unpacking runs no
postinst). `browser_launcher`
(`build_defs/web/browser_launcher.bzl`) writes a script in the browser's
name that puts that tree's `lib/x86_64-linux-gnu` and
`usr/lib/x86_64-linux-gnu` first on `LD_LIBRARY_PATH`, points Mesa at its
drivers (`LIBGL_DRIVERS_PATH`), GLVND at its EGL vendor
(`__EGL_VENDOR_LIBRARY_DIRS`) and GLib at its GIO modules
(`GIO_MODULE_DIR`) -- all found by absolute path otherwise, the host's
modules into the sysroot's GLib -- writes a `fonts.conf` confining
fontconfig to the sysroot's
`usr/share/fonts`, including its `etc/fonts/conf.d`, with a cache
directory of the test's own
(`FONTCONFIG_FILE`: a rendering depends on no font of the host, and
fontconfig scans twenty files rather than the host's hundreds), and execs the
browser: the browser process alone, so that felt's Dart VM keeps the
host's libraries (the Xvfb it starts has a launcher of its own, below).
`web_ui_test` and
`dart_test` take the launcher as their `browser` (flutter_tools' web shard
also wraps chromedriver). Where `/dev/shm` holds less than 1 GiB -- a
container's default is 64 MB -- the web engine's Chrome launcher adds
`--disable-dev-shm-usage` (`small_shm_arguments`): Chrome keeps the memory
its processes share there, the image tests' pictures outgrow 64 MB, and
the tab then dies with the rest of its file not completed; with the flag
that memory is in `/tmp`. Under the launcher Chrome loads 80 libraries from the
sysroot and 8 from the host: `ld-linux`, `libc`, `libm`, `libdl`,
`libpthread`, `librt`, `libresolv` and `libgcc_s`, by design -- the host's
dynamic loader must match its own libc, and a library built against glibc
2.31 runs on any newer one. What stays the host's: those eight, and the
configuration the sysroot's other libraries read
by absolute path (GTK's settings). Firefox's
policies file, which felt writes beside the executable it resolves, is
written beside the launcher's script by the rule. The label flag
`--//build_defs/web:browser_libraries` names a `browser_libraries` target:
`//build_defs/web:sysroot_libraries` by default,
`//build_defs/web:host_libraries` for the host's (the script then sets
nothing). Without Mesa, Firefox's WebGL suites fail as "Skwasm requires
WebGL support": the host's Mesa cannot load beside the sysroot's older
`libdrm` and `libexpat`, which is the general hazard of mixing the two --
the closure must be complete. Measured on this host when the suites held
923 tests, with `--local_test_jobs=6`: with the sysroot's libraries but
the host's fonts
(the first form of this), 923 pass in 2,071 s of wall time, the per-test
sums Chrome 4,028 s (545 tests, median 5.7 s) and Firefox 4,764 s (375,
median 12.0 s); with the host's libraries (the flag) 923 pass in 2,295 s
(a few minutes of it re-checking the action cache under the changed
flag), Chrome 3,955 s (median 5.8 s), Firefox 3,560 s (median 8.0 s) --
Firefox paid about 4 s per test under the sysroot, the sysroot's
fontconfig 2.13 rebuilding a cache over the host's hundreds of fonts in
every test's HOME (it cannot read the host's caches, a newer format),
which is why the fonts joined the sysroot. Which fonts matters: the
WebParagraph suite measures `Arial` (this host has it, Microsoft's core
fonts). With DejaVu alone, four of its files fail, a line of Arial at
20 px measuring 24 rather than 22 (DejaVu Sans is taller); with
Liberation Sans answering for Arial but no hinting style set, three
cases of `paragraph_get_position_test` are a pixel off (fontconfig's
default is hintfull, under which the TrueType hints of Liberation Sans
1.07 move its advances); with the postinst's `hintslight`, 923 pass in
1,989 s of wall time, the fastest of the three forms: Chrome 3,802 s (546
tests, median 5.1 s), Firefox 3,994 s (377, median 9.3 s -- the cache it
rebuilds per test now covers 22 files; 1.3 s above the host's libraries
and caches).

The X display comes from the build as well. felt starts `Xvfb` by name
for Firefox when there is no `DISPLAY` (headless Firefox initializes
WebGL only on a display), and took the host's. Xvfb is a program the
build sysroot has no trace of, so `debian_runtime_lock.py` reads, for
what the sysroot lacks, bullseye's own `Packages` index as
snapshot.debian.org had it at `--index`'s timestamp (`20240901T000000Z`,
the month of the sysroot's newest package): a package's version,
dependencies, file and sha256 come from the index, and a package the
sysroot has keeps the sysroot's version. `--package xvfb` closes to eight
more packages (xvfb, libxfont2, libfontenc1, libunwind8, libaudit1,
libcap-ng0, libbz2-1.0 and, as data, xkb-data: 148 in all, 262 MB
unpacked). `display_launcher` writes a script named `Xvfb` that runs the
sysroot's on the sysroot's libraries with the server's built-in fonts and
the sysroot's keyboard data (`-fp built-ins -xkbdir`), and `web_ui_test`
puts it first on the test's PATH (`tools`; the `_BROWSERS` entry for
Firefox names it). The keymap compiler is the build's as well
(`--package x11-xkb-utils`: xkbcomp, and seven libraries its package's
other programs want; 158 packages in all), by two steps. The server runs
`xkbcomp` from the directory compiled into it, `/usr/bin`, and does not
start without one ("Failed to activate virtual core keyboard": a machine
without X's utilities, an RBE worker); so the script preloads a small
object into the server (`build_defs/web/xkb_bin_directory.c`) that sets
the variable the server keeps that directory in, `XkbBinDirectory`, which
it exports, to a directory of the launcher's. And xkbcomp looks a
keymap's parts up in the directory compiled into it, `/usr/share/X11/xkb`
-- the host's data, where the host has any -- and only changes into the
one `-xkbdir` names; so the `xkbcomp` of the launcher's directory is a
script that runs the sysroot's xkbcomp with the sysroot's data as its
include directory (`-I`), after a bare `-I` that drops the compiled-in
one. Under `--//build_defs/web:browser_libraries=//build_defs/web:host_libraries`
the script hands over to the host's Xvfb, the next on PATH. Measured on
the same 923 tests: they pass in 1,488 s of wall time, Firefox's 377 at a
median of 7.9 s
(9.3 s on the host's Xvfb, which scans the host's font directories at
start; the host-libraries form's 8.0), Chrome's 546 at 5.0 s (unchanged
path; 5.1 before). The sysroot's Xvfb loads 29 libraries from the sysroot
and glibc's 6 from the host.

```sh
bazel test //engine/src/flutter/lib/web_ui:tests                              # the suites CI runs on Chrome and on Firefox
bazel test --config=prebuilt_engine //engine/src/flutter/lib/web_ui:tests     # the same on bin/cache's web SDK: nothing of the engine is built
bazel test --config=prebuilt_engine --config=rbe_dev //engine/src/flutter/lib/web_ui:tests   # and the compiles and the tests on the RBE workers
bazel test --//build_defs/web:browser_libraries=//build_defs/web:host_libraries //engine/src/flutter/lib/web_ui:tests   # the host's libraries
bazel test //engine/src/flutter/lib/web_ui:chrome_tests                       # Chrome's alone
bazel test //engine/src/flutter/lib/web_ui:chrome-dart2js-canvaskit-engine   # felt's suite of that name
bazel test //engine/src/flutter/lib/web_ui:chrome-dart2js-canvaskit-engine/alarm_clock_test
bazel build //engine/src/flutter/lib/web_ui:bundles/dart2js-canvaskit-engine   # the compiles alone
```

Measured when `chrome-dart2js-canvaskit-engine` had 86 files: 86 of 86,
1,274 cases and 13 skipped, in 4m18s from cold (the compiles included) --
what `felt test --suite=chrome-dart2js-canvaskit-engine` counted. Chrome's
sixteen suites then: 546 files, 10,448 cases and 121 skipped, 19 minutes
from cold with the 336 compiles; Firefox's eight then: 377 files, 6,504
cases and 247 skipped, 19 minutes of runs. What the suites hold today:
`bazel query 'tests(//engine/src/flutter/lib/web_ui:tests)'`. Safari and
Edge (other hosts) stay felt's.

On CI Chrome's and Firefox's suites run this way too: `Linux run chrome
suites under Bazel` and `Linux run firefox suites under Bazel` of
`ci/builders/linux_web_engine_test.json`, the file felt's
`dev/generate_builder_json.dart` writes, are each one task of the recipe's
tester, `bazel_ci.py test --rbe --prebuilt-engine=web
//engine/src/flutter/lib/web_ui:<browser>_tests` (`ci.md`). It lays the
commit's web SDK (`flutter precache --web`), compiles on the RBE workers
and runs the tests there; the one file that fetches from the web (two
tests a browser) runs on the bot itself. The step takes no test bundle from
the file's compile builds and no browser from the recipe. Chrome's task has
`--screenshots` besides: its tests record their screenshots, and after
them it sends to Flutter Gold those Gold does not accept already, or all of
them after a merge ("Screenshots for Flutter Gold", below), with the
`goldctl` the recipe installs for it as for felt's steps. Firefox's step is
the browser's only run: felt's own `Linux run firefox suites` ran beside it
for its first three presubmits and is gone from the builder file since.
felt's three steps for Chrome ran beside Chrome's for its first two and are
gone too, but for one suite: `Linux run chrome WebParagraph suite` is
felt's run of `chrome-dart2js-webparagraph-ui`, whose `paragraph_test`
takes the screenshots the build compares with nothing (`no_gold`, below),
so that Gold still sees them. Safari's suites are felt's own run alone. The
file's builds compile the bundles of the suites felt runs.

## Screenshots: compared with Flutter Gold's baselines

A test's `matchGoldenFile` has felt take a screenshot (Chrome's, over the
DevTools protocol; Firefox takes none) and compare it with a baseline: the
latest image Flutter Gold holds as positive for the screenshot's *trace*,
which is its name with the keys felt gives its Skia Gold client for the
suite -- `Browser`, `Renderer`, `CanvasKitVariant`, `Wasm`, `WebParagraph`,
and `Platform: linux` on every host, the bots'. The comparison is of
pixels, under a tolerance: a pixel may match a neighbour, and a tenth of
them may differ by more than 7 a channel under CanvasKit, by more than 1
otherwise (`web_sdk/web_test_utils/lib/image_compare.dart`). On a bot felt
sends every screenshot to Gold with `goldctl` and Gold decides. On a
developer's machine felt asks Gold for the trace's digest and its image at
each comparison and keeps them in a cache
(`lib/web_ui/.dart_tool/web_goldens_cache`), over which `felt test
--offline` compares without the network.

Under Bazel that cache is fetched beforehand, as the framework's
expectations are (`build_defs/repositories/gold.bzl`; `docs/framework_tests.md`,
"Golden files") -- images here, where the framework's digests are enough:

- The converter writes each suite's keys into `felt_config.bzl`
  (`gold_keys`: the suites felt makes a client for, which leaves out
  Safari's and the fallbacks suites'). It reads `_createSkiaClient` of
  felt's run step as text, strictly, as it reads the copy step's fonts: keys
  made another way stop the converter with what it did not find. A browser
  felt takes no screenshots of has no keys either, though felt makes a
  client for its suites: Firefox's and Edge's drivers leave
  `Browser.supportsScreenshots` false (`dev/firefox.dart`, `dev/edge.dart`,
  `dev/browser.dart`, read the same strict way), their `matchGoldenFile`
  compares nothing, and Gold holds nothing under their keys. So a build of
  Firefox's suites asks Gold nothing.
- `@web_ui_gold` is the index. For each set of keys: the screenshots Gold
  lists under them, one request a set, each with its trace
  (`build_defs/repositories/web_ui_gold.py`, the trace as
  `SkiaGoldClient.getTraceID` makes it) and the digests Gold holds as
  positive for its name. It is made again when HEAD moves and when the
  expectations change, which costs a second.
- `@web_ui_gold_<set>` is a set's baselines in the layout of felt's cache,
  `baselines/<trace>.digest` and `baselines/<digest>.png`: each trace's
  latest positive digest, one request a trace -- the request felt makes --
  and the images; and `names.txt`, the names that have one. Gold answers
  five such requests a second. In December 2026 six sets of keys have
  screenshots, all of them Chrome's: 312 names, 1,371 traces, 460 images of
  6.4 MB; a set of 270 traces takes close to a minute, all six five. A set
  is fetched when a suite of its keys is built, and again only when its
  index changes -- a screenshot comes or goes, or what Gold accepts for one
  of its names changes -- or on `--repo_env=FLUTTER_GOLD_REFRESH=<another
  value>`. A trace whose latest positive image becomes another that Gold
  had accepted for the name before leaves the index as it was; the variable
  fetches again then.
- `web_ui_test` takes its suite's set (`gold`), and `felt_test_run.sh` links
  it in as felt's cache and runs felt with `--offline`: felt's own
  comparison, unchanged. A screenshot that does not match fails its test
  with felt's report, and its `actual.png`, `expected.png` and `diff.png`
  are in the test's outputs
  (`engine/src/out/bazel-testlogs/<package>/<test>/test.outputs/goldens/`).
  A screenshot without a baseline passes with the note felt writes of it. A
  screenshot felt finds no baseline for, of a name the set has one for,
  fails the test whatever the cases said: felt then looked for another
  trace than the build fetched by.

One file takes no baselines (`no_gold` in the BUILD file):
`test/webparagraph/paragraph_test.dart`. Its screenshots are of text the
browser itself draws, Arabic and Latin mixed, in `Arial` and whatever the
system falls back to; Gold's baselines of them are felt's own run on the
bots, drawn with the bots' fonts, and the build's browser has the sysroot's
on every host (above). Five of the file's screenshots then differ from
their baselines -- the four `web_paragraph.mix_multiline_*_align_*` by 10.0
to 10.4 % of their pixels, where felt allows 10, and
`web_paragraph.locales` by its width, 683 px for 699 -- so the file's
screenshots are compared with nothing. Measured in December 2026 over the
1,020 tests of `:tests`, that file with its baselines like the rest: 1,015
ran with felt's client (the fallbacks suites' five have none), every
screenshot Chrome took had a baseline, and all matched theirs but those
five.

A change of rendering that has landed fails these comparisons, as it fails
`felt test` on a developer's machine, until its images are accepted in
Gold: the bots have sent the new images, and each trace's latest positive
one is still the old. Gold's by-blame view lists such untriaged images with
the commits that brought them, and a failing test's `actual.png` is one of
them -- an image's digest in Gold is the MD5 of its pixels as 8-bit RGBA.
The comparisons pass again at the first move of HEAD after the triage.
(Seen in December 2026 with three `drawImageNine` screenshots of
`image_golden_test`, the day their rendering changed.)

`--no//build_defs/dart:golden_comparisons` turns the comparisons off: felt
then looks for Gold, does not reach it from a test without the network, and
compares nothing, and the baselines are not fetched. A set that could not be
fetched whole holds nothing, with a note in the build's output, until the
next move of HEAD. A test sends nothing to Gold: what goes there from a
Bazel run the tests record, and a step after them sends ("Screenshots for
Flutter Gold", below).

The screenshots are compared on a Linux host only
(`//build_defs/web:screenshot_comparisons`). The baselines are what the
browsers of upstream's Linux bots drew -- upstream's CI runs the Chrome and
Firefox suites on Linux alone (`ci/builders/linux_web_engine_test.json`),
so Gold has no others -- and a browser on another host does not
draw every picture alike. On a Mac (December 2026), with the comparisons,
`chrome-dart2js-canvaskit-ui` passed 68 of its 69 files: in
`fragment_shader_test` the picture `fragment_shader_voronoi_tile10px`
differed from its baseline in 34.95 % of its pixels, where felt allows 10,
by at most 7 levels a channel; without them all 69 passed. So on a host
that is not Linux the baselines are not fetched and a screenshot is
compared with nothing, as with the comparisons off;
`--//build_defs/web:screenshot_comparisons_on_any_host` compares there too.

## Screenshots for Flutter Gold: recorded, then sent

Gold has the baselines because felt's run on a bot sends every screenshot
there: at the comparison that takes it, with `goldctl`, under the suite's
keys and with the comparison's tolerance. In a pull request's presubmit it
goes as that pull request's, and what Gold does not accept waits for
triage; after a merge it goes as the main branch's, and an image Gold does
not accept fails the run. A test never fails for a screenshot there. Under
Bazel a test may run on a worker that reaches nothing, so the two halves are
apart:

- `--//build_defs/web:record_screenshots` has the tests **record**. felt
  runs with `--record-screenshots=<the test's outputs>/screenshots`
  (`felt_test_run.sh`), under which `compareImage` writes each screenshot
  with the parameters of its comparison -- `<name>.png` and
  `<name>.png.json`: its number of pixels, the fraction of them that may
  differ, and by how much -- and compares nothing. The baselines are not
  fetched, and nothing of Gold is among the tests' inputs. The file
  `no_gold` names records nothing: its pictures are not the ones Gold has
  (above).
- `bazel run //engine/src/flutter/lib/web_ui:send_screenshots --
  --testlogs=<bazel info bazel-testlogs>` **sends** what the tests left
  there (`dev/send_screenshots.dart`), from a LUCI task that has `goldctl`:
  through felt's own Skia Gold client, a client for each set of keys
  (`FELT_CONFIG`'s `gold_keys`), each screenshot with its record's
  parameters -- what felt's run gives `goldctl`. After a merge every
  screenshot is sent. In a pull request's presubmit a screenshot is left
  out when Gold already accepts its image for its test: its digest, the MD5
  of its pixels, is among the positive ones of Gold's expectations, the
  pull request's own triage included (one request). That is what `goldctl`
  itself checks first. Every other screenshot goes to Gold, which compares
  it within the tolerance and holds what it does not accept for triage, as
  it does for felt's. `--all` sends every screenshot there too, and so does
  a run that could not fetch the expectations. `--dry-run` sends nothing
  and says what would be sent, on any machine.

Measured in December 2026 over Chrome's 616 tests on the RBE workers: 1,339
screenshots recorded, of which 1,337 carried a digest Gold accepted for
their test. A presubmit would have sent the other 2:
`ui_sample_text_chinese` under the two multi-threaded renderers, where one
glyph came from another fallback font than in any of Gold's images.
