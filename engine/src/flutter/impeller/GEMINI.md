# Impeller

This directory contains Flutter's graphics renderer, Impeller.

## Development operations

Commands below are run from `engine/src/flutter`. See `../GEMINI.md` for
general rules about building and testing with `et`.

### Unit testing

Running all of `impeller_unittests` can take over 10 minutes. Always run only
the tests related to your change, and run the full suite only if the user asks
for it.

#### Running specific unit tests

`et test` rebuilds `impeller_unittests`, then runs it. Arguments after `--` are
passed to the test executable.

```shell
./bin/et test //flutter/impeller:impeller_unittests \
  -- --gtest_filter='SizeTest.SizeIsEmpty' --gtest_fail_if_no_test_selected
```

Many tests are parameterized by backend, e.g.
`Play/AiksTest.CanRenderLinearGradientClamp/Metal`. Use wildcards to match
them: `--gtest_filter='*AiksTest.CanRenderLinearGradientClamp/*'`.

#### List unit-tests

`et test` hides stdout when a command exits 0, so build first with `et build`
and run the executable directly:

```shell
../out/<config>/impeller_unittests --gtest_list_tests
```

### Golden testing

The executable for golden testing is `impeller_golden_tests`. The CWD must be
the parent directory of `impeller_golden_tests` when executing it in order for
the dyld to resolve successfully (it loads `./libEGL.dylib`). This means
`et test` cannot run it, because `et test` runs tests from `engine/src`. Build
it with `et`, then run it from the output directory.

The golden tests are currently only supported on macOS. Always pass
`--gtest_filter`, like with unit tests.

#### Build/run/examine golden test

This example assumes macOS with an arm64 processor.

```shell
./bin/et build -c host_debug_unopt_arm64 \
  //flutter/impeller/golden_tests:impeller_golden_tests
mkdir -p ~/Desktop/impeller_unit_tests
pushd ../out/host_debug_unopt_arm64
./impeller_golden_tests \
  --working_dir=~/Desktop/impeller_unit_tests \
  --gtest_filter="Play/AiksTest.CanPerformSkew/Metal"
popd
open ~/Desktop/impeller_unit_tests/impeller_Play_AiksTest_CanPerformSkew_Metal.png
```

The run writes one PNG per test plus a `digest.json` to `--working_dir`.
Locally, nothing is compared against Skia Gold; that only happens on CI.

#### List golden tests

```shell
pushd ../out/host_debug_unopt_arm64
./impeller_golden_tests --working_dir=. --gtest_list_tests
popd
```
