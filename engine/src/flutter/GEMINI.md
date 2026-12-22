# Flutter Engine

This project contains the engine for Flutter. GN is used as the build system
and there are many targets. The engine is built for the local ("host") platform
but also built for the the target platform (ex. iOS or Android).

The tool at `./bin/et` is used as a wrapper around GN and ninja to easily build
targets. The results are placed in "../out/\<config name\>". Build config names
describe the target platform, but also codify the optimization level and the
target architecture. For example, when developing on an arm64 mac,
`host_debug_unopt_arm64` is the most likely configuration for testing.

For testing there are numerous test runners. Prefer `./bin/et test` (see below);
`./testing/run_tests.py` documents the test types `et` does not cover.

This project lives as a subdirectory of the flutter github project at
https://github.com/flutter/flutter.

## Building and testing

Prefer `./bin/et` over calling `gn`, `ninja`, or `./testing/run_tests.py`
directly. `./bin/et help <command>` describes a command, and
`./bin/et --verbose help <command>` also shows hidden flags.

### Rules

- Always pass a target to `et build`. A bare `et build` builds the entire
  engine for the config, which can take hours.
- Never run a full test suite unless the user asks. A full suite is any test
  executable run without `--gtest_filter`, or any `et test` pattern that uses
  `/...` or `:all`. Filter to the tests the change affects. When finished, you
  may suggest the full run and give the exact command, but don't run it.
- A `--gtest_filter` that matches nothing still exits 0, and `et test` hides
  stdout on passing runs. Pass `--gtest_fail_if_no_test_selected` alongside
  `--gtest_filter` so an empty match fails instead of silently succeeding.
- Never run `et cleanup` unless asked. It deletes whole `../out/<config>`
  directories.
- Builds and tests can take minutes. Run them in the background.

### Target patterns

Targets are GN labels relative to `engine/src`, not file paths, so they almost
always start with `//flutter/`:

- `//flutter/fml:fml_unittests` - a single target
- `//flutter/fml:all` - every target in `//flutter/fml`
- `//flutter/fml/...` - every target in `//flutter/fml` and its subdirectories

Look a label up before using it instead of guessing:

```sh
# Test executables under a directory (the targets `et test` can run):
./bin/et query targets --testonly //flutter/impeller/...
```

Tests for code in a subdirectory are often compiled into a test executable in a
parent directory (e.g. `impeller/display_list/` tests run in
`//flutter/impeller:impeller_unittests`). If `--testonly` finds nothing, query
the parent directory.

### Building and running tests

```sh
./bin/et build //flutter/impeller:impeller_unittests

# `et test` rebuilds, then runs the executable. Arguments after `--` are
# passed to the test executable.
./bin/et test //flutter/impeller:impeller_unittests \
  -- --gtest_filter='EntityTest.*' --gtest_fail_if_no_test_selected

# List test names to build a filter (`et test` hides stdout on exit 0, so run
# the built binary directly):
../out/<config>/impeller_unittests --gtest_list_tests
```

Quote filters in single quotes. Parameterized test names have a prefix and a
suffix, e.g. `Play/AiksTest.CanRenderLinearGradientClamp/Metal`, so match them
with wildcards: `--gtest_filter='*AiksTest.CanRenderLinearGradientClamp/*'`.

## Directories

- `./ci` - necessary data for continuous integration
- `./fml` - low-level cross-platform helper classes
- `./impeller` - a 2d renderer
- `./lib` - Contains the engine's Dart code (dart:ui).
- `./shell` - contains the embedders for each target platform
- `./third-party` - 3rd party dependencies which are copied here with depot
  tools.
- `./tools` - tools used for assisting engine development

## Style

- Follow the language-specific style guidelines in `./CONTRIBUTING.md#style`.
- The Google C++ Style Guide is used for C++.
- C++ docstrings are in the Doxygen format.
- Prefer functions that are less than 30 lines long.
- For iOS and macOS code, prefer Swift over Objective-C when feasible,
  especially when adding self-contained features.
