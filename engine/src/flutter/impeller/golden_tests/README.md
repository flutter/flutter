# Impeller Golden Tests

This is the executable that will generate the golden image results that can then
be sent to Skia Gold via the
[golden_tests_harvester](../../tools/golden_tests_harvester).

Running these tests should happen from
[//flutter/testing/run_tests.py](../../testing/run_tests.py). That will do all
the steps to generate the golden images and transmit them to Skia Gold. If you
run the tests locally it will not actually upload anything. That only happens if
the script is executed from LUCI.

Example invocation:

```sh
./run_tests.py --variant="host_debug_unopt_arm64" --type="impeller-golden"
```

Currently these tests are supported on macOS, where they test the Metal, OpenGL
ES, and Vulkan backends to Impeller, and on Windows, where they test the
experimental Direct3D 11 backend. For example, on Windows:

```sh
cd out/host_debug_unopt
impeller_golden_tests.exe --working_dir=C:\goldens ^
    --gtest_filter="Play/AiksTest.CanRenderColoredRect/D3D11"
```

The Direct3D 11 playground tests in `impeller_unittests` are skipped unless
`--enable_d3d11_playground` is passed.

## Adding tests

To add a golden image test, the `impeller_golden_tests` target must be modified
to generate the correct image and modification to its generated `digest.json`.
If a test case is added to [golden_tests.cc](./golden_tests.cc), for example
"GoldenTests.FooBar", that will turn into the golden test
"impeller_GoldenTests_Foobar" automatically if the `SaveScreenshot()` function
is used.

The examples in `golden_tests.cc` use GLFW for rendering the tests, but
technically anything could be used.  Using the `SaveScreenshot()` function will
automatically update the `GoldenDigest::Instance()` which will make sure that it
is included in the generated `digest.json`. If that function isn't used the
`GoldenDigest` should be updated manually.

## Shader coverage

Debug builds of `impeller_golden_tests` can check which shaders the tests draw
with. Both flags make the executable exit with an error in any other build.

- `--shader-report` prints the pipeline variants that a `ContentContext` warmed
  at startup but that no test drew with, along with the options the same
  pipeline was drawn with instead.
- `--fail-on-unused-shaders` fails the run if a shader that a `ContentContext`
  created a pipeline for was never drawn with, with any options, on any backend.
  A shader is a pipeline label plus its specialization constants. Like a failed
  test, this stops the digest from being written.

Neither flag is passed by `run_tests.py`, so run the executable directly:

```sh
out/host_debug_unopt_arm64/impeller_golden_tests --working_dir=/tmp/goldens \
    --shader-report --fail-on-unused-shaders
```

To fix an unused shader, add a golden test that draws with it, or stop creating
it.
