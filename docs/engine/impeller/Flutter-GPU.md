**Flutter GPU** is a low level graphics API that ships as a package in the Flutter SDK. Flutter GPU enables you to build arbitrary renderers from scratch using just Dart and GLSL. No native platform code required.

> [!Warning]
> - Flutter GPU is in an early preview state and does not guarantee API stability.
> - Flutter GPU currently requires [Impeller to be enabled](https://docs.flutter.dev/perf/impeller#availability).
> - Automated shader building relies on the experimental [Dart "Native Assets"](https://github.com/dart-lang/sdk/issues/50565) feature.
> - Because Flutter GPU is experimental and relies on experimental features, switching to the [master channel](https://docs.flutter.dev/release/upgrade#other-channels) is strongly recommended.

## How to use

Currently, our best getting started resource is [this article](https://medium.com/flutter/getting-started-with-flutter-gpu-f33d497b7c11).

There is also an experimental 3D rendering package powered by Flutter GPU called [Flutter Scene](https://pub.dev/packages/flutter_scene).

Flutter GPU is a low level API for building rendering packages from scratch. Graphics programming has a steep learning curve, and it's likely that most users will opt to use a higher level rendering package rather than build their own.

## Distribution

Flutter GPU can be used on the Flutter [master channel](https://docs.flutter.dev/release/upgrade#other-channels).

Flutter GPU is distributed using the same mechanism as `dart:ui`/`sky_engine`. While fetching artifacts, the Flutter tool downloads a zip containing the `flutter_gpu` package and places it in a package cache location searched when importing SDK packages.
And so Flutter GPU can be used by adding an SDK dependency to a package pubspec:
```yaml
dependencies:
  flutter:
    sdk: flutter
  flutter_gpu:
    sdk: flutter
```

## Preparing pipelines

A `RenderPipeline` pairs a vertex shader with a fragment shader. The pipeline that the graphics backend runs also depends on the formats and sample count of the render target, and on the state set on the `RenderPass` (blending, depth, stencil, culling, winding order, primitive type and polygon mode). Flutter GPU builds one backend pipeline for each combination that is drawn. A build can take a long time on a mobile GPU, and unless it was asked for earlier it happens while the pass of the first draw that needs it is encoded, which delays that frame.

`GpuContext.prepareRenderPipeline` starts a build ahead of time and returns without waiting for it. The shaders compile where the backend compiles pipelines (a worker thread on Vulkan, Metal's own compiler queue, the IO thread on OpenGL ES).

```dart
final gpu.PreparedPipeline prepared = gpu.gpuContext.prepareRenderPipeline(
  pipeline,
  target: gpu.RenderTargetLayout.of(renderTarget),
  state: const gpu.RenderPipelineState(
    depthWriteEnable: true,
    depthCompareOperation: gpu.CompareFunction.less,
    cullMode: gpu.CullMode.backFace,
  ),
);

// While loading, wait for it.
await prepared.ready;

// In a frame, ask without waiting, and draw something else until it is built.
if (prepared.status == gpu.PipelineStatus.ready) {
  renderPass.bindPipeline(pipeline);
}
```

Things to know:

- The target layout and the state have to match the pass that draws exactly, since they name the pipeline. `RenderTargetLayout.of` reads the layout from a `RenderTarget`, and `RenderPass.pipelineState` reads the state that is set on a pass.
- `RenderPass.isBoundPipelineReady` answers for the pipeline and state currently set on a pass, and starts the build if nothing has.
- Drawing never requires a prepared pipeline. A draw whose pipeline is not built waits for it, as before.
- A pipeline that the backend fails to build completes `ready` with an error and has the status `PipelineStatus.failed`. Draws that need it throw.
- `GpuContext.drawCompiledPipelineCount` counts the pipelines that draws had to wait for. An app that prepares everything keeps it at zero, which makes it a useful check in tests.
- Compute pipelines are still built when they are created.

## Useful links

- [Project dashboard](https://github.com/orgs/flutter/projects/134/views/1)
- [Original design doc](https://flutter.dev/go/impeller-dart) (now outdated!)
- [flutter_gpu package source](https://github.com/flutter/flutter/tree/main/engine/src/flutter/lib/gpu)

## Dart FFI

Under the hood, the API communicates with Flutter Engine via Dart FFI, calling symbols publicly exported by libflutter and/or embedders. These symbols are prefixed with `InternalFlutterGpu`, and are considered unstable. Direct usage of the exported symbols is not supported and will break without notice; the only supported way to use Flutter GPU is by importing `package:flutter_gpu`.

## Reporting bugs

If you run into issues while using Flutter GPU, please file a bug using the standard [bug report template](https://github.com/flutter/flutter/issues/new?template=02_bug.yml). Additionally, mention "Flutter GPU" in the title, label the bug with the `flutter-gpu` label.
