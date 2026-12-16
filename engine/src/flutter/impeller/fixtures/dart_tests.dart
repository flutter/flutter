// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

// ignore: avoid_relative_lib_imports
import '../../lib/gpu/lib/gpu.dart' as gpu;

void main() {}

@pragma('vm:entry-point')
void sayHi() {
  // ignore: avoid_print
  print('Hi');
}

/// Pass a texture back to the playground for rendering to the surface.
@pragma('vm:external-name', 'SetDisplayTexture')
external void setDisplayTexture(gpu.Texture texture);

@pragma('vm:entry-point')
void instantiateDefaultContext() {
  // ignore: unused_local_variable
  final gpu.GpuContext context = gpu.gpuContext;
}

@pragma('vm:entry-point')
Future<void> canCreateShaderLibrary() async {
  final gpu.ShaderLibrary? library = await gpu.ShaderLibrary.fromAsset('playground');
  assert(library != null);
  final gpu.Shader? shader = library!['UnlitVertex'];
  assert(shader != null);
}

@pragma('vm:entry-point')
Future<void> canReflectUniformStructs() async {
  final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();

  final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
  assert(vertInfo.uniformName == 'VertInfo');
  final int? totalSize = vertInfo.sizeInBytes;
  assert(totalSize != null);
  assert(totalSize! == 128);
  final int? mvpOffset = vertInfo.getMemberOffsetInBytes('mvp');
  assert(mvpOffset != null);
  assert(mvpOffset! == 0);
  final int? colorOffset = vertInfo.getMemberOffsetInBytes('color');
  assert(colorOffset != null);
  assert(colorOffset! == 64);
}

Future<gpu.RenderPipeline> createUnlitRenderPipeline() async {
  final gpu.ShaderLibrary? library = await gpu.ShaderLibrary.fromAsset('playground');
  assert(library != null);
  final gpu.Shader? vertex = library!['UnlitVertex'];
  assert(vertex != null);
  final gpu.Shader? fragment = library['UnlitFragment'];
  assert(fragment != null);
  return gpu.gpuContext.createRenderPipeline(vertex!, fragment!);
}

ByteData float32(List<double> values) {
  return Float32List.fromList(values).buffer.asByteData();
}

@pragma('vm:entry-point')
Future<void> canCreateRenderPassAndSubmit(int width, int height) async {
  final gpu.Texture renderTexture = gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    width,
    height,
  );

  final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

  final renderTarget = gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: renderTexture));
  final gpu.RenderPass encoder = commandBuffer.createRenderPass(renderTarget);

  final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
  encoder.bindPipeline(pipeline);

  // Configure blending with defaults (just to test the bindings).
  encoder.setColorBlendEnable(true);
  encoder.setColorBlendEquation(gpu.ColorBlendEquation());

  final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
  final gpu.BufferView vertices = transients.emplace(
    float32(<double>[
      -0.5, 0.5, //
      0.0, -0.5, //
      0.5, 0.5, //
    ]),
  );
  final gpu.BufferView vertInfoData = transients.emplace(
    float32(<double>[
      1, 0, 0, 0, // mvp
      0, 1, 0, 0, // mvp
      0, 0, 1, 0, // mvp
      0, 0, 0, 1, // mvp
      0, 1, 0, 1, // color
    ]),
  );
  encoder.bindVertexBuffer(vertices);

  final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
  encoder.bindUniform(vertInfo, vertInfoData);
  encoder.draw(3);

  commandBuffer.submit();

  setDisplayTexture(renderTexture);
}

/// Runs [body] and every microtask it schedules before returning its result.
///
/// The harness does not run microtasks, so an entry point that awaits stops at
/// its first `await`. Tests that must finish use this for what is async.
T runToCompletion<T>(Future<T> Function() body) {
  final microtasks = <void Function()>[];
  T? result;
  Object? error;
  StackTrace? stackTrace;
  runZoned(
    () {
      body().then<void>(
        (T value) {
          result = value;
        },
        onError: (Object e, StackTrace s) {
          error = e;
          stackTrace = s;
        },
      );
    },
    zoneSpecification: ZoneSpecification(
      scheduleMicrotask: (Zone self, ZoneDelegate parent, Zone zone, void Function() task) {
        microtasks.add(() => zone.run(task));
      },
    ),
  );
  for (var i = 0; i < microtasks.length; i++) {
    microtasks[i]();
  }
  if (error != null) {
    Error.throwWithStackTrace(error!, stackTrace!);
  }
  return result as T;
}

void check(bool condition, String message) {
  if (!condition) {
    throw StateError(message);
  }
}

/// Tells the test that every pixel of [texture] should be the given color once
/// the submitted commands have run. A failure is reported under [label].
@pragma('vm:external-name', 'ExpectTextureColor')
external void expectTextureColor(
  gpu.Texture texture,
  String label,
  int red,
  int green,
  int blue,
  int alpha,
);

enum ScalarClass { float, sint, uint }

ScalarClass scalarClassOf(gpu.VertexFormat format) {
  if (format.name.startsWith('sint')) {
    return ScalarClass.sint;
  }
  if (format.name.startsWith('uint')) {
    return ScalarClass.uint;
  }
  return ScalarClass.float;
}

final RegExp _formatNamePattern = RegExp(
  r'^(?:float|sint|uint|snorm|unorm)(8|16|32)(?:x([234]))?(?:Bgra)?$',
);

/// The size and component count a format's name implies.
(int, int) sizeFromName(gpu.VertexFormat format) {
  if (format == gpu.VertexFormat.unorm10_10_10_2) {
    return (4, 4);
  }
  final RegExpMatch? match = _formatNamePattern.firstMatch(format.name);
  check(match != null, 'Unexpected VertexFormat name ${format.name}.');
  final int components = int.parse(match!.group(2) ?? '1');
  return (int.parse(match.group(1)!) ~/ 8 * components, components);
}

String? pipelineCreationError(gpu.Shader vertex, gpu.Shader fragment, gpu.VertexLayout layout) {
  try {
    gpu.gpuContext.createRenderPipeline(vertex, fragment, vertexLayout: layout);
  } catch (e) {
    return e.toString();
  }
  return null;
}

/// The Dart enum crosses to native as its index. The stride error names the
/// native side's format and size for that index, so a reordering on either
/// side shows up here.
@pragma('vm:entry-point')
void vertexFormatsMatchNative() {
  final gpu.ShaderLibrary library = runToCompletion(
    () => gpu.ShaderLibrary.fromAsset('playground'),
  )!;
  final gpu.Shader vertex = library['UnlitVertex']!;
  final gpu.Shader fragment = library['UnlitFragment']!;

  check(gpu.VertexFormat.values.length == 50, 'Expected 50 vertex formats.');
  for (final gpu.VertexFormat format in gpu.VertexFormat.values) {
    final (int bytes, int components) = sizeFromName(format);
    check(format.bytesPerElement == bytes, '${format.name} bytesPerElement');
    check(format.componentCount == components, '${format.name} componentCount');

    final String? error = pipelineCreationError(
      vertex,
      fragment,
      gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 1,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(name: 'position', format: format, offsetInBytes: 1),
            ],
          ),
        ],
      ),
    );
    final expected = '(VertexFormat.${format.name}, offset 1 + $bytes bytes) overruns stride';
    check(error != null && error.contains(expected), 'Expected "$expected", got "$error".');
  }
}

/// The components a test vertex stores in [format] and the color the shader
/// should produce from them.
(List<int>, List<int>) testVertex(gpu.VertexFormat format) {
  const half1 = 0x3C00; // 1.0
  const half05 = 0x3800; // 0.5
  const half025 = 0x3400; // 0.25
  final int n = format.componentCount;
  if (format == gpu.VertexFormat.unorm10_10_10_2) {
    return (<int>[1023 | 512 << 10 | 256 << 20 | 3 << 30], <int>[255, 128, 64, 255]);
  }
  if (format == gpu.VertexFormat.unorm8x4Bgra) {
    return (<int>[64, 128, 255, 255], <int>[255, 128, 64, 255]);
  }
  final String name = format.name;
  final List<int> full;
  if (name.startsWith('float32')) {
    full = <int>[0x3F800000, 0x3F000000, 0x3E800000, 0x3F800000];
  } else if (name.startsWith('float16')) {
    full = <int>[half1, half05, half025, half1];
  } else if (name.startsWith('unorm8') || name.startsWith('uint')) {
    full = <int>[255, 128, 64, 255];
  } else if (name.startsWith('snorm8') || name.startsWith('sint')) {
    full = <int>[127, 64, 32, 127];
  } else if (name.startsWith('unorm16')) {
    full = <int>[65535, 32896, 16448, 65535];
  } else {
    check(name.startsWith('snorm16'), 'Unhandled format $name.');
    full = <int>[32767, 16384, 8192, 32767];
  }
  // Components the buffer does not supply read as (0, 0, 0, 1). The integer
  // shaders scale that 1 down to almost nothing.
  final missingAlpha = scalarClassOf(format) == ScalarClass.float
      ? 255
      : scalarClassOf(format) == ScalarClass.sint
      ? 2
      : 1;
  final expected = <int>[255, 128, 64, 255];
  for (var i = n; i < 4; i++) {
    expected[i] = i == 3 ? missingAlpha : 0;
  }
  return (full.sublist(0, n), expected);
}

/// Three copies of a test vertex, each padded to [stride] bytes.
ByteData packVertices(gpu.VertexFormat format, List<int> components, int stride) {
  final data = ByteData(stride * 3);
  final int componentBytes = format.bytesPerElement ~/ components.length;
  for (var vertex = 0; vertex < 3; vertex++) {
    for (var i = 0; i < components.length; i++) {
      final int offset = vertex * stride + i * componentBytes;
      switch (componentBytes) {
        case 1:
          data.setUint8(offset, components[i]);
        case 2:
          data.setUint16(offset, components[i], Endian.host);
        default:
          data.setUint32(offset, components[i], Endian.host);
      }
    }
  }
  return data;
}

/// Draws with every vertex format the device supports and checks that
/// [gpu.GpuContext.supportsVertexFormat] agrees with pipeline creation.
@pragma('vm:entry-point')
void canDrawWithVertexFormats() {
  final gpu.ShaderLibrary library = runToCompletion(
    () => gpu.ShaderLibrary.fromAsset('vertex_formats'),
  )!;
  final gpu.Shader fragment = library['Fragment']!;
  final vertexShaders = <ScalarClass, gpu.Shader>{
    ScalarClass.float: library['FloatVertex']!,
    ScalarClass.sint: library['SintVertex']!,
    ScalarClass.uint: library['UintVertex']!,
  };

  final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
  // One triangle that covers the whole target.
  final gpu.BufferView positions = transients.emplace(float32(<double>[-1, -1, 3, -1, -1, 3]));

  var supportedCount = 0;
  for (final gpu.VertexFormat format in gpu.VertexFormat.values) {
    final ScalarClass scalarClass = scalarClassOf(format);
    final bool supported = gpu.gpuContext.supportsVertexFormat(format);
    // Padded to 4 bytes, as interleaved vertex data usually is.
    final int stride = (format.bytesPerElement + 3) & ~3;
    gpu.VertexLayout layoutFor(String colorName) => gpu.VertexLayout(
      buffers: <gpu.VertexBuffer>[
        const gpu.VertexBuffer(
          strideInBytes: 8,
          attributes: <gpu.VertexAttribute>[
            gpu.VertexAttribute(name: 'position', format: gpu.VertexFormat.float32x2),
          ],
        ),
        gpu.VertexBuffer(
          strideInBytes: stride,
          attributes: <gpu.VertexAttribute>[gpu.VertexAttribute(name: colorName, format: format)],
        ),
      ],
    );

    // An input of another scalar class never accepts the format.
    for (final ScalarClass other in ScalarClass.values) {
      if (other == scalarClass) {
        continue;
      }
      final String? error = pipelineCreationError(
        vertexShaders[other]!,
        fragment,
        layoutFor('color'),
      );
      check(error != null, '${format.name} was accepted by a ${other.name} input.');
    }

    final gpu.RenderPipeline pipeline;
    try {
      pipeline = gpu.gpuContext.createRenderPipeline(
        vertexShaders[scalarClass]!,
        fragment,
        vertexLayout: layoutFor('color'),
      );
    } catch (e) {
      check(!supported, '${format.name} is reported as supported but was rejected. $e');
      check(
        e.toString().contains('VertexFormat.${format.name}') &&
            e.toString().contains('supportsVertexFormat'),
        'Unexpected error for ${format.name}. $e',
      );
      continue;
    }
    check(supported, '${format.name} is reported as unsupported but was accepted.');
    supportedCount++;

    final (List<int> components, List<int> expected) = testVertex(format);
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 8, 8);
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.RenderPass pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: texture)),
    );
    pass.bindPipeline(pipeline);
    pass.bindVertexBuffer(positions);
    pass.bindVertexBuffer(transients.emplace(packVertices(format, components, stride)), slot: 1);
    pass.draw(3);
    commandBuffer.submit();
    expectTextureColor(
      texture,
      'VertexFormat.${format.name}',
      expected[0],
      expected[1],
      expected[2],
      expected[3],
    );
  }

  // The formats every backend has to support.
  for (final format in <gpu.VertexFormat>[
    gpu.VertexFormat.float32x4,
    gpu.VertexFormat.unorm8x4,
    gpu.VertexFormat.snorm8x2,
    gpu.VertexFormat.unorm16x2,
    gpu.VertexFormat.snorm16x4,
  ]) {
    check(gpu.gpuContext.supportsVertexFormat(format), '${format.name} should be supported.');
  }
  check(supportedCount >= 16, 'Only $supportedCount formats were drawn.');
}

/// Tells the test that the pipeline [prepareMismatchedPipeline] prepared has
/// finished building, and whether the backend accepted it.
@pragma('vm:external-name', 'PreparationFinished')
external void preparationFinished(bool succeeded);

late gpu.PreparedPipeline _mismatchedPipeline;
late int _failedBeforeMismatch;

/// Prepares a pipeline whose fragment shader reads an input that its vertex
/// shader does not write.
@pragma('vm:entry-point')
void prepareMismatchedPipeline() {
  final gpu.ShaderLibrary library = runToCompletion(
    () => gpu.ShaderLibrary.fromAsset('playground'),
  )!;
  _failedBeforeMismatch = gpu.gpuContext.failedPipelineCount;
  _mismatchedPipeline = gpu.gpuContext.prepareRenderPipeline(
    gpu.gpuContext.createRenderPipeline(library['UnlitVertex']!, library['TextureFragment']!),
    target: gpu.RenderTargetLayout(
      colorFormats: <gpu.PixelFormat>[gpu.gpuContext.defaultColorFormat],
    ),
  );
}

/// Calls [preparationFinished] once the build has finished.
@pragma('vm:entry-point')
void pollMismatchedPipeline() {
  if (_mismatchedPipeline.status != gpu.PipelineStatus.pending) {
    preparationFinished(_mismatchedPipeline.isReady);
  }
}

/// Checks how the failure is reported, and that a draw with the pipeline is
/// refused when it is recorded instead of dropped when the pass is encoded.
@pragma('vm:entry-point')
void mismatchedPipelineReportsFailure() {
  final gpu.PreparedPipeline prepared = _mismatchedPipeline;
  check(prepared.status == gpu.PipelineStatus.failed, 'status is ${prepared.status}');
  check(!prepared.isReady, 'isReady');
  check(
    prepared.error?.contains('flutter_gpu_texture_fragment_main') ?? false,
    'error is ${prepared.error}',
  );
  Object? readyError;
  try {
    runToCompletion(() => prepared.ready);
  } on Exception catch (error) {
    readyError = error;
  }
  check('$readyError'.contains('Failed to build the render pipeline'), 'ready threw $readyError');
  check(
    gpu.gpuContext.failedPipelineCount == _failedBeforeMismatch + 1,
    'failedPipelineCount is ${gpu.gpuContext.failedPipelineCount}',
  );

  final gpu.Texture texture = gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    16,
    16,
    format: gpu.gpuContext.defaultColorFormat,
  );
  final gpu.RenderPass renderPass = gpu.gpuContext.createCommandBuffer().createRenderPass(
    gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: texture)),
  );
  renderPass.bindPipeline(prepared.pipeline);
  check(!renderPass.isBoundPipelineReady, 'isBoundPipelineReady');
  renderPass.bindVertexBuffer(
    gpu.gpuContext.createHostBuffer().emplace(float32(<double>[-1, -1, 3, -1, -1, 3])),
  );
  Object? drawError;
  try {
    renderPass.draw(3);
  } on Exception catch (error) {
    drawError = error;
  }
  check('$drawError'.contains('Failed to append draw'), 'draw threw $drawError');
}
