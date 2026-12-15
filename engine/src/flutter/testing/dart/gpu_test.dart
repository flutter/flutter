// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Flutter GPU API tests.
// The flutter_gpu package is located at //flutter/impeller/lib/gpu.

// ignore_for_file: avoid_relative_lib_imports

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

import '../../lib/gpu/lib/gpu.dart' as gpu;

import 'goldens.dart';
import 'impeller_enabled.dart';

ByteData float32(List<double> values) {
  return Float32List.fromList(values).buffer.asByteData();
}

ByteData unlitUBO(Matrix4 mvp, Vector4 color) {
  return float32(<double>[
    mvp[0], mvp[1], mvp[2], mvp[3], //
    mvp[4], mvp[5], mvp[6], mvp[7], //
    mvp[8], mvp[9], mvp[10], mvp[11], //
    mvp[12], mvp[13], mvp[14], mvp[15], //
    color.r, color.g, color.b, color.a,
  ]);
}

ByteData mvpUBO(Matrix4 mvp) {
  return float32(<double>[
    mvp[0], mvp[1], mvp[2], mvp[3], //
    mvp[4], mvp[5], mvp[6], mvp[7], //
    mvp[8], mvp[9], mvp[10], mvp[11], //
    mvp[12], mvp[13], mvp[14], mvp[15], //
  ]);
}

Future<void> submitAndWait(gpu.CommandBuffer commandBuffer) {
  final completer = Completer<void>();
  commandBuffer.submit(
    completionCallback: (bool success) {
      if (success) {
        completer.complete();
      } else {
        completer.completeError(Exception('CommandBuffer submit failed'));
      }
    },
  );
  return completer.future;
}

Future<ByteData> readTextureBytes(gpu.Texture texture) async {
  final ui.Image image = texture.asImage();
  final ByteData? bytes = await image.toByteData();
  expect(bytes, isNotNull);
  return bytes!;
}

/// The RGBA8 pixel at ([x], [y]) of [bytes] read from [texture], as 0xRRGGBBAA.
int pixelAt(ByteData bytes, gpu.Texture texture, int x, int y) {
  return bytes.getUint32((y * texture.width + x) * 4);
}

/// Matches a [StateError] saying that a RenderPass was ended by [endedBy].
Matcher throwsPassEndedBy(String endedBy) {
  return throwsA(
    isA<StateError>().having(
      (StateError e) => e.message,
      'message',
      'This RenderPass was ended by $endedBy.',
    ),
  );
}

/// Matches a [StateError] saying that a ComputePass was ended by [endedBy].
Matcher throwsComputePassEndedBy(String endedBy) {
  return throwsA(
    isA<StateError>().having(
      (StateError e) => e.message,
      'message',
      'This ComputePass was ended by $endedBy.',
    ),
  );
}

/// Whether the context runs compute. Tests that dispatch skip themselves
/// where it does not.
bool skipUnlessComputeIsSupported() {
  if (!gpu.gpuContext.supportsCompute) {
    markTestSkipped('Compute is not supported by this GpuContext.');
    return true;
  }
  return false;
}

Future<gpu.Shader> getComputeShader(String name) async {
  final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
  return library[name]!;
}

Future<gpu.ComputePipeline> createComputePipeline(String name) async {
  return gpu.gpuContext.createComputePipeline(await getComputeShader(name));
}

/// A zero-filled buffer for the three vec2 vertex positions that the compute
/// fixtures write.
gpu.DeviceBuffer createTriangleVertexBuffer() {
  return gpu.gpuContext.createDeviceBufferWithCopy(ByteData(3 * 2 * 4));
}

gpu.BufferView wholeBuffer(gpu.DeviceBuffer buffer) {
  return gpu.BufferView(buffer, offsetInBytes: 0, lengthInBytes: buffer.sizeInBytes);
}

/// The `TriangleInfo` uniform of the `ComputeTriangle` fixture.
ByteData triangleInfo(double scale) {
  return float32(<double>[scale, 0, 0, 0]);
}

/// [Colors.lime] as read back by [pixelAt]: opaque, full-intensity green.
/// (vector_math's [Colors.green] is half intensity.)
const int kLimePixel = 0x00FF00FF;

/// [Colors.red] as read back by [pixelAt].
const int kRedPixel = 0xFF0000FF;

/// Records a render pass on [commandBuffer] that clears a new 100x100 texture
/// to red and draws the triangle in [vertices] over it in lime, and returns
/// the texture.
Future<gpu.Texture> drawComputedTriangle(
  gpu.CommandBuffer commandBuffer,
  gpu.BufferView vertices,
) async {
  final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 100, 100);
  final gpu.RenderPass renderPass = commandBuffer.createRenderPass(
    gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: texture, clearValue: Colors.red)),
  );
  final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
  renderPass.bindPipeline(pipeline);
  renderPass.bindVertexBuffer(vertices);
  renderPass.bindUniform(
    pipeline.vertexShader.getUniformSlot('VertInfo'),
    gpu.gpuContext.createHostBuffer().emplace(unlitUBO(Matrix4.identity(), Colors.lime)),
  );
  renderPass.draw(3);
  return texture;
}

/// Expects the corners of [texture] to be the triangle's lime where the
/// computed triangle [covers] the whole viewport, and the red clear color
/// otherwise. The compute fixtures write a full-viewport triangle only at a
/// scale of 1.
Future<void> expectTriangleCoversViewport(gpu.Texture texture, {required bool covers}) async {
  final ByteData bytes = await readTextureBytes(texture);
  final int expected = covers ? kLimePixel : kRedPixel;
  for (final (int x, int y) in <(int, int)>[(1, 1), (98, 1), (1, 98), (98, 98)]) {
    expect(pixelAt(bytes, texture, x, y), expected, reason: 'pixel ($x, $y)');
  }
}

Future<gpu.RenderPipeline> createUnlitRenderPipeline() async {
  final gpu.ShaderLibrary? library = await gpu.ShaderLibrary.fromAsset('test.shaderbundle');
  assert(library != null);
  final gpu.Shader? vertex = library!['UnlitVertex'];
  assert(vertex != null);
  final gpu.Shader? fragment = library['UnlitFragment'];
  assert(fragment != null);
  return gpu.gpuContext.createRenderPipeline(vertex!, fragment!);
}

Future<gpu.RenderPipeline> createOptimizedOutSamplerRenderPipeline() async {
  final gpu.ShaderLibrary? library = await gpu.ShaderLibrary.fromAsset('test.shaderbundle');
  assert(library != null);
  final gpu.Shader? vertex = library!['UnlitVertex'];
  assert(vertex != null);
  final gpu.Shader? fragment = library['OptimizedOutSamplerFragment'];
  assert(fragment != null);
  return gpu.gpuContext.createRenderPipeline(vertex!, fragment!);
}

Future<gpu.RenderPipeline> createTextureRenderPipeline() async {
  final gpu.ShaderLibrary? library = await gpu.ShaderLibrary.fromAsset('test.shaderbundle');
  assert(library != null);
  final gpu.Shader? vertex = library!['TextureVertex'];
  assert(vertex != null);
  final gpu.Shader? fragment = library['TextureFragment'];
  assert(fragment != null);
  return gpu.gpuContext.createRenderPipeline(vertex!, fragment!);
}

Future<gpu.RenderPipeline> createArrayTextureRenderPipeline() async {
  final gpu.ShaderLibrary? library = await gpu.ShaderLibrary.fromAsset('test.shaderbundle');
  assert(library != null);
  final gpu.Shader? vertex = library!['TextureVertex'];
  assert(vertex != null);
  final gpu.Shader? fragment = library['ArrayTextureFragment'];
  assert(fragment != null);
  return gpu.gpuContext.createRenderPipeline(vertex!, fragment!);
}

class RenderPassState {
  RenderPassState(this.renderTexture, this.commandBuffer, this.renderPass);

  final gpu.Texture renderTexture;
  final gpu.CommandBuffer commandBuffer;
  final gpu.RenderPass renderPass;
}

/// Create a simple RenderPass with simple color and depth-stencil attachments.
RenderPassState createSimpleRenderPass({Vector4? clearColor}) {
  final gpu.Texture renderTexture = gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    100,
    100,
  );

  final gpu.Texture depthStencilTexture = gpu.gpuContext.createTexture(
    gpu.StorageMode.deviceTransient,
    100,
    100,
    format: gpu.gpuContext.defaultDepthStencilFormat,
  );

  final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

  final renderTarget = gpu.RenderTarget.singleColor(
    gpu.ColorAttachment(texture: renderTexture, clearValue: clearColor),
    depthStencilAttachment: gpu.DepthStencilAttachment(texture: depthStencilTexture),
  );

  final gpu.RenderPass renderPass = commandBuffer.createRenderPass(renderTarget);

  return RenderPassState(renderTexture, commandBuffer, renderPass);
}

RenderPassState createSimpleRenderPassWithMSAA() {
  // Create transient MSAA attachments, which will live entirely in tile memory
  // for most GPUs.

  final gpu.Texture renderTexture = gpu.gpuContext.createTexture(
    gpu.StorageMode.deviceTransient,
    100,
    100,
    format: gpu.gpuContext.defaultColorFormat,
    sampleCount: 4,
  );

  final gpu.Texture depthStencilTexture = gpu.gpuContext.createTexture(
    gpu.StorageMode.deviceTransient,
    100,
    100,
    format: gpu.gpuContext.defaultDepthStencilFormat,
    sampleCount: 4,
  );

  // Create the single-sample resolve texture that live in DRAM and will be
  // drawn to the screen.

  final gpu.Texture resolveTexture = gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    100,
    100,
    format: gpu.gpuContext.defaultColorFormat,
  );

  final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

  final renderTarget = gpu.RenderTarget.singleColor(
    gpu.ColorAttachment(
      texture: renderTexture,
      resolveTexture: resolveTexture,
      storeAction: gpu.StoreAction.multisampleResolve,
    ),
    depthStencilAttachment: gpu.DepthStencilAttachment(texture: depthStencilTexture),
  );

  final gpu.RenderPass renderPass = commandBuffer.createRenderPass(renderTarget);

  return RenderPassState(resolveTexture, commandBuffer, renderPass);
}

Future<void> drawTriangle(RenderPassState state, Vector4 color) async {
  final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();

  state.renderPass.bindPipeline(pipeline);

  final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
  final gpu.BufferView vertices = transients.emplace(
    float32(<double>[
      -0.5, 0.5, //
      0.0, -0.5, //
      0.5, 0.5, //
    ]),
  );
  final gpu.BufferView vertInfoData = transients.emplace(unlitUBO(Matrix4.identity(), color));
  state.renderPass.bindVertexBuffer(vertices);

  final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
  state.renderPass.bindUniform(vertInfo, vertInfoData);

  state.renderPass.draw(3);
}

/// A 100x100 target with a color and a depth-stencil attachment, for the
/// pipeline preparation tests.
gpu.RenderTarget createPreparationTarget(gpu.Texture colorTexture) {
  return gpu.RenderTarget.singleColor(
    gpu.ColorAttachment(texture: colorTexture, clearValue: Colors.red),
    depthStencilAttachment: gpu.DepthStencilAttachment(
      texture: gpu.gpuContext.createTexture(
        gpu.StorageMode.deviceTransient,
        100,
        100,
        format: gpu.gpuContext.defaultDepthStencilFormat,
      ),
    ),
  );
}

/// A state whose front stencil read mask is [key], which changes nothing that
/// is drawn. Each preparation test takes its own key, so that no other test
/// has already built its pipeline.
gpu.RenderPipelineState preparationState(int key) {
  return gpu.RenderPipelineState(stencilFront: gpu.StencilConfig(readMask: key));
}

/// Sets [state] on [renderPass] the way a renderer does, through the setters.
void applyPipelineState(gpu.RenderPass renderPass, gpu.RenderPipelineState state) {
  for (final (int index, gpu.ColorBlendState blend) in state.colorBlend.indexed) {
    renderPass.setColorBlendEnable(blend.enabled, colorAttachmentIndex: index);
    final gpu.ColorBlendEquation? equation = blend.equation;
    if (equation != null) {
      renderPass.setColorBlendEquation(equation, colorAttachmentIndex: index);
    }
  }
  renderPass.setDepthWriteEnable(state.depthWriteEnable);
  renderPass.setDepthCompareOperation(state.depthCompareOperation);
  final gpu.StencilConfig? stencilFront = state.stencilFront;
  if (stencilFront != null) {
    renderPass.setStencilConfig(stencilFront, targetFace: gpu.StencilFace.front);
  }
  final gpu.StencilConfig? stencilBack = state.stencilBack;
  if (stencilBack != null) {
    renderPass.setStencilConfig(stencilBack, targetFace: gpu.StencilFace.back);
  }
  renderPass.setCullMode(state.cullMode);
  renderPass.setWindingOrder(state.windingOrder);
  renderPass.setPrimitiveType(state.primitiveType);
  renderPass.setPolygonMode(state.polygonMode);
}

/// Binds what the unlit [pipeline] needs to cover the viewport in lime, and
/// draws.
void drawViewportTriangle(gpu.RenderPass renderPass, gpu.RenderPipeline pipeline) {
  final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
  renderPass.bindVertexBuffer(transients.emplace(float32(<double>[-1, -1, 3, -1, -1, 3])));
  renderPass.bindUniform(
    pipeline.vertexShader.getUniformSlot('VertInfo'),
    transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime)),
  );
  renderPass.draw(3);
}

void main() async {
  final ImageComparer comparer = await ImageComparer.create();

  test('gpu.context throws exception when Impeller is not enabled', () async {
    try {
      // ignore: unnecessary_statements
      gpu.gpuContext; // Force the context to instantiate.
      if (!impellerEnabled) {
        fail('Exception not thrown, but Impeller is not enabled.');
      }
    } catch (e) {
      if (impellerEnabled && flutterGpuEnabled) {
        fail('Exception thrown even though Impeller and Flutter GPU are both enabled: $e');
      }
      if (!impellerEnabled) {
        expect(e.toString(), contains('Flutter GPU requires the Impeller rendering backend'));
      }
    }
  });

  test('gpu.context throws exception when Flutter GPU is not enabled', () async {
    try {
      // ignore: unnecessary_statements
      gpu.gpuContext; // Force the context to instantiate.
      if (!flutterGpuEnabled) {
        fail('Exception not thrown, but Flutter GPU is not enabled.');
      }
    } catch (e) {
      if (flutterGpuEnabled && impellerEnabled) {
        fail('Exception thrown even though Flutter GPU and Impeller are both enabled: $e');
      }
      if (impellerEnabled) {
        expect(
          e.toString(),
          contains('Flutter GPU must be enabled via the Flutter GPU manifest setting'),
        );
      }
    }
  });

  test('gpu.context is available when Impeller and Flutter GPU are enabled', () async {
    try {
      // ignore: unnecessary_statements
      gpu.gpuContext; // Force the context to instantiate.
    } catch (e) {
      if (impellerEnabled && flutterGpuEnabled) {
        fail('Exception thrown even though Impeller and Flutter GPU are enabled: $e');
      }
    }
  });

  test('GpuContext.minimumUniformByteAlignment', () async {
    final int alignment = gpu.gpuContext.minimumUniformByteAlignment;
    expect(alignment, greaterThanOrEqualTo(16));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('HostBuffer.emplace', () async {
    final gpu.HostBuffer hostBuffer = gpu.gpuContext.createHostBuffer();

    final gpu.BufferView view0 = hostBuffer.emplace(
      Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
    );
    expect(view0.offsetInBytes, 0);
    expect(view0.lengthInBytes, 4);

    final gpu.BufferView view1 = hostBuffer.emplace(
      Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
    );
    // Emplacements are aligned for use as either a uniform or a storage buffer.
    final int alignment = math.max(
      gpu.gpuContext.minimumUniformByteAlignment,
      gpu.gpuContext.minimumStorageBufferByteAlignment,
    );
    expect(view1.offsetInBytes, equals(alignment));
    expect(view1.lengthInBytes, 4);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.minimumStorageBufferByteAlignment', () async {
    final int alignment = gpu.gpuContext.minimumStorageBufferByteAlignment;
    expect(alignment, greaterThanOrEqualTo(1));
    // Device alignments are powers of two.
    expect(alignment & (alignment - 1), 0);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('HostBuffer.reset', () async {
    final gpu.HostBuffer hostBuffer = gpu.gpuContext.createHostBuffer();

    final gpu.BufferView view0 = hostBuffer.emplace(
      Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
    );
    expect(view0.offsetInBytes, 0);
    expect(view0.lengthInBytes, 4);

    hostBuffer.reset();

    final gpu.BufferView view1 = hostBuffer.emplace(
      Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
    );
    expect(view1.offsetInBytes, 0);
    expect(view1.lengthInBytes, 4);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('HostBuffer reuses DeviceBuffers after N frames', () async {
    final gpu.HostBuffer hostBuffer = gpu.gpuContext.createHostBuffer();

    final gpu.BufferView view0 = hostBuffer.emplace(
      Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
    );

    for (var i = 0; i < hostBuffer.frameCount; i++) {
      hostBuffer.reset();
    }
    final gpu.BufferView view1 = hostBuffer.emplace(
      Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
    );

    expect(view0.buffer, equals(view1.buffer));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('HostBuffer.emplace starts a new block when a write would cross the end of one', () async {
    final int alignment = math.max(
      gpu.gpuContext.minimumUniformByteAlignment,
      gpu.gpuContext.minimumStorageBufferByteAlignment,
    );
    final gpu.HostBuffer hostBuffer = gpu.gpuContext.createHostBuffer(
      blockLengthInBytes: 4 * alignment,
    );

    final gpu.BufferView first = hostBuffer.emplace(ByteData(3 * alignment));
    final gpu.BufferView second = hostBuffer.emplace(ByteData(2 * alignment));

    expect(second.buffer, isNot(equals(first.buffer)));
    expect(second.offsetInBytes, 0);
    expect(second.lengthInBytes, 2 * alignment);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('HostBuffer reuses the blocks it moves into after N frames', () async {
    final gpu.HostBuffer hostBuffer = gpu.gpuContext.createHostBuffer(blockLengthInBytes: 1024);

    final rolloverBlocks = <gpu.DeviceBuffer>[];
    for (var frame = 0; frame < 2 * hostBuffer.frameCount; frame++) {
      hostBuffer.emplace(ByteData(1024));
      final gpu.BufferView view = hostBuffer.emplace(ByteData(4));
      // The view covers the write, not the rest of the block.
      expect(view.offsetInBytes, 0);
      expect(view.lengthInBytes, 4);
      rolloverBlocks.add(view.buffer);
      hostBuffer.reset();
    }

    for (var frame = 0; frame < hostBuffer.frameCount; frame++) {
      expect(rolloverBlocks[frame + hostBuffer.frameCount], same(rolloverBlocks[frame]));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createDeviceBuffer', () async {
    final gpu.DeviceBuffer deviceBuffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      4,
    );

    expect(deviceBuffer.sizeInBytes, 4);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('DeviceBuffer.overwrite', () async {
    final gpu.DeviceBuffer deviceBuffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      4,
    );

    final bool success = deviceBuffer.overwrite(
      Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
    );
    deviceBuffer.flush();
    expect(success, true);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('DeviceBuffer.flush with default arguments uploads the whole buffer', () async {
    final ByteData vertices = float32(<double>[-1, -1, 3, -1, -1, 3]);
    final gpu.DeviceBuffer buffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      vertices.lengthInBytes,
    );
    expect(buffer.overwrite(vertices), isTrue);
    buffer.flush();

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.Texture texture = await drawComputedTriangle(commandBuffer, wholeBuffer(buffer));
    await submitAndWait(commandBuffer);
    await expectTriangleCoversViewport(texture, covers: true);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('DeviceBuffer.overwrite fails when out of bounds', () async {
    final gpu.DeviceBuffer deviceBuffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      4,
    );

    final bool success = deviceBuffer.overwrite(
      Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
      destinationOffsetInBytes: 1,
    );
    deviceBuffer.flush();
    expect(success, false);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('DeviceBuffer.overwrite throws for negative destination offset', () async {
    final gpu.DeviceBuffer deviceBuffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      4,
    );

    try {
      deviceBuffer.overwrite(
        Int8List.fromList(<int>[0, 1, 2, 3]).buffer.asByteData(),
        destinationOffsetInBytes: -1,
      );
      deviceBuffer.flush();
      fail('Exception not thrown for negative destination offset.');
    } catch (e) {
      expect(e.toString(), contains('destinationOffsetInBytes must be positive'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createTexture', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 100, 100);

    // Check the defaults.
    expect(texture.width, 100);
    expect(texture.height, 100);
    expect(texture.storageMode, gpu.StorageMode.hostVisible);
    expect(texture.sampleCount, 1);
    expect(texture.textureType, gpu.TextureType.texture2D);
    expect(texture.format, gpu.PixelFormat.r8g8b8a8UNormInt);
    expect(texture.enableRenderTargetUsage, true);
    expect(texture.enableShaderReadUsage, true);
    expect(!texture.enableShaderWriteUsage, true);
    expect(texture.format.bytesPerBlock, 4);
    expect(texture.getBaseMipLevelSizeInBytes(), 40000);
    expect(texture.mipLevelCount, 1);
    expect(texture.sliceCount, 1);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createTexture allocates an r32Float texture', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      4,
      4,
      format: gpu.PixelFormat.r32Float,
    );
    expect(texture.format, gpu.PixelFormat.r32Float);
    expect(texture.format.bytesPerBlock, 4);
    expect(texture.getBaseMipLevelSizeInBytes(), 4 * 4 * 4);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('PixelFormat block introspection matches the format table', () async {
    // Uncompressed formats report block dims of 1.
    expect(gpu.PixelFormat.r8g8b8a8UNormInt.isCompressed, false);
    expect(gpu.PixelFormat.r8g8b8a8UNormInt.blockWidth, 1);
    expect(gpu.PixelFormat.r8g8b8a8UNormInt.blockHeight, 1);
    expect(gpu.PixelFormat.r8g8b8a8UNormInt.bytesPerBlock, 4);
    expect(gpu.PixelFormat.r8g8b8a8UNormInt.compressionFamily, isNull);
    expect(gpu.PixelFormat.r32Float.bytesPerBlock, 4);

    // BC1 / ETC2 RGB8: 4x4 blocks, 8 bytes per block.
    expect(gpu.PixelFormat.bc1RGBAUNormInt.isCompressed, true);
    expect(gpu.PixelFormat.bc1RGBAUNormInt.blockWidth, 4);
    expect(gpu.PixelFormat.bc1RGBAUNormInt.blockHeight, 4);
    expect(gpu.PixelFormat.bc1RGBAUNormInt.bytesPerBlock, 8);
    expect(gpu.PixelFormat.bc1RGBAUNormInt.compressionFamily, gpu.TextureCompressionFamily.bc);
    expect(gpu.PixelFormat.etc2RGB8UNormInt.bytesPerBlock, 8);
    expect(gpu.PixelFormat.etc2RGB8UNormInt.compressionFamily, gpu.TextureCompressionFamily.etc2);

    // BC7 / ETC2 RGBA / ASTC 4x4: 4x4 blocks, 16 bytes per block.
    expect(gpu.PixelFormat.bc7RGBAUNormInt.bytesPerBlock, 16);
    expect(gpu.PixelFormat.etc2RGBA8UNormInt.bytesPerBlock, 16);
    expect(gpu.PixelFormat.astc4x4LDR.bytesPerBlock, 16);
    expect(gpu.PixelFormat.astc4x4LDR.compressionFamily, gpu.TextureCompressionFamily.astc);

    // ASTC 8x8: 8x8 blocks, 16 bytes per block.
    expect(gpu.PixelFormat.astc8x8LDR.blockWidth, 8);
    expect(gpu.PixelFormat.astc8x8LDR.blockHeight, 8);
    expect(gpu.PixelFormat.astc8x8LDR.bytesPerBlock, 16);

    // All ASTC LDR variants map to the astc family.
    expect(gpu.PixelFormat.astc4x4LDRSRGB.compressionFamily, gpu.TextureCompressionFamily.astc);
    expect(gpu.PixelFormat.astc8x8LDR.compressionFamily, gpu.TextureCompressionFamily.astc);
    expect(gpu.PixelFormat.astc8x8LDRSRGB.compressionFamily, gpu.TextureCompressionFamily.astc);

    // ASTC HDR shares geometry with ASTC LDR but is its own family.
    expect(gpu.PixelFormat.astc4x4HDR.blockWidth, 4);
    expect(gpu.PixelFormat.astc4x4HDR.blockHeight, 4);
    expect(gpu.PixelFormat.astc4x4HDR.bytesPerBlock, 16);
    expect(gpu.PixelFormat.astc4x4HDR.compressionFamily, gpu.TextureCompressionFamily.astcHdr);
    expect(gpu.PixelFormat.astc8x8HDR.blockWidth, 8);
    expect(gpu.PixelFormat.astc8x8HDR.blockHeight, 8);
    expect(gpu.PixelFormat.astc8x8HDR.bytesPerBlock, 16);
    expect(gpu.PixelFormat.astc8x8HDR.compressionFamily, gpu.TextureCompressionFamily.astcHdr);
  });

  test('GpuContext.supportsTextureCompression returns a bool per family', () async {
    // The exact answer depends on the device, but each query must return.
    expect(gpu.gpuContext.supportsTextureCompression(gpu.TextureCompressionFamily.bc), isA<bool>());
    expect(
      gpu.gpuContext.supportsTextureCompression(gpu.TextureCompressionFamily.etc2),
      isA<bool>(),
    );
    expect(
      gpu.gpuContext.supportsTextureCompression(gpu.TextureCompressionFamily.astc),
      isA<bool>(),
    );
    expect(
      gpu.gpuContext.supportsTextureCompression(gpu.TextureCompressionFamily.astcHdr),
      isA<bool>(),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.supportsTextureFormat rejects render-target on compressed', () async {
    // Sample-only is always permitted to be queried (subject to the family
    // capability); render-target and shader-write are always rejected for
    // compressed formats.
    expect(
      gpu.gpuContext.supportsTextureFormat(gpu.PixelFormat.bc7RGBAUNormInt, renderTarget: true),
      false,
    );
    expect(
      gpu.gpuContext.supportsTextureFormat(gpu.PixelFormat.bc7RGBAUNormInt, shaderWrite: true),
      false,
    );
    // Uncompressed formats are not gated by per-format usage today.
    expect(
      gpu.gpuContext.supportsTextureFormat(gpu.PixelFormat.r8g8b8a8UNormInt, renderTarget: true),
      true,
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.getMipLevelSizeInBytes is block-aware for compressed formats', () async {
    if (!gpu.gpuContext.supportsTextureCompression(gpu.TextureCompressionFamily.bc)) {
      markTestSkipped('BC texture compression is not supported on this device.');
      return;
    }
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      16,
      16,
      format: gpu.PixelFormat.bc1RGBAUNormInt,
      enableRenderTargetUsage: false,
      mipLevelCount: 3,
    );
    // 16x16 -> 4x4 blocks * 8 bytes = 128.
    expect(texture.getMipLevelSizeInBytes(0), 128);
    // 8x8 -> 2x2 blocks * 8 bytes = 32.
    expect(texture.getMipLevelSizeInBytes(1), 32);
    // 4x4 -> 1x1 block * 8 bytes = 8.
    expect(texture.getMipLevelSizeInBytes(2), 8);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createTexture allocates a compressed texture when supported', () async {
    if (!gpu.gpuContext.supportsTextureCompression(gpu.TextureCompressionFamily.bc)) {
      markTestSkipped('BC texture compression is not supported on this device.');
      return;
    }
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      8,
      8,
      format: gpu.PixelFormat.bc1RGBAUNormInt,
      enableRenderTargetUsage: false,
    );
    expect(texture.format, gpu.PixelFormat.bc1RGBAUNormInt);
    expect(texture.format.isCompressed, true);
    // 8x8 -> 2x2 blocks * 8 bytes = 32.
    expect(texture.getBaseMipLevelSizeInBytes(), 32);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.overwrite uploads block-aligned compressed data', () async {
    if (!gpu.gpuContext.supportsTextureCompression(gpu.TextureCompressionFamily.bc)) {
      markTestSkipped('BC texture compression is not supported on this device.');
      return;
    }
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      8,
      8,
      format: gpu.PixelFormat.bc1RGBAUNormInt,
      enableRenderTargetUsage: false,
    );
    final ByteData bytes = Uint8List(32).buffer.asByteData();
    texture.overwrite(bytes);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.overwrite rejects wrong size for compressed format', () async {
    if (!gpu.gpuContext.supportsTextureCompression(gpu.TextureCompressionFamily.bc)) {
      markTestSkipped('BC texture compression is not supported on this device.');
      return;
    }
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      8,
      8,
      format: gpu.PixelFormat.bc1RGBAUNormInt,
      enableRenderTargetUsage: false,
    );
    try {
      // 8x8 BC1 needs 32 bytes; 16 is wrong.
      texture.overwrite(Uint8List(16).buffer.asByteData());
      fail('Exception not thrown for wrong compressed buffer size.');
    } catch (e) {
      expect(e.toString(), contains('must exactly match the size of mip level 0'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createTexture rejects compressed format as render target', () async {
    try {
      gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        8,
        8,
        format: gpu.PixelFormat.bc1RGBAUNormInt,
      );
      fail('Exception not thrown for compressed render target.');
    } catch (e) {
      expect(e.toString(), contains('sample-only'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createTexture rejects compressed format with shader write', () async {
    try {
      gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        8,
        8,
        format: gpu.PixelFormat.bc1RGBAUNormInt,
        enableRenderTargetUsage: false,
        enableShaderWriteUsage: true,
      );
      fail('Exception not thrown for compressed shader write.');
    } catch (e) {
      expect(e.toString(), contains('sample-only'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createTexture rejects compressed format with MSAA', () async {
    try {
      gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        8,
        8,
        format: gpu.PixelFormat.bc1RGBAUNormInt,
        enableRenderTargetUsage: false,
        sampleCount: 4,
      );
      fail('Exception not thrown for compressed MSAA.');
    } catch (e) {
      expect(e.toString(), contains('sample-only'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createTexture rejects non-block-aligned compressed dimensions', () async {
    try {
      // 5 is not a multiple of the 4x4 BC1 block.
      gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        5,
        8,
        format: gpu.PixelFormat.bc1RGBAUNormInt,
        enableRenderTargetUsage: false,
      );
      fail('Exception not thrown for non-block-aligned compressed dimensions.');
    } catch (e) {
      expect(e.toString(), contains('multiple of the block size'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.fullMipCount', () async {
    // Matches Impeller's `ISize::MipCount`: `floor(log2(min(w, h)))`,
    // clamped to a minimum of 1.
    expect(gpu.Texture.fullMipCount(1, 1), 1);
    expect(gpu.Texture.fullMipCount(2, 1), 1);
    expect(gpu.Texture.fullMipCount(2, 2), 1);
    expect(gpu.Texture.fullMipCount(4, 4), 2);
    expect(gpu.Texture.fullMipCount(8, 8), 3);
    expect(gpu.Texture.fullMipCount(100, 100), 6);
    expect(gpu.Texture.fullMipCount(1024, 1024), 10);
    // Non-square: count uses the smaller dimension.
    expect(gpu.Texture.fullMipCount(1024, 1), 1);
    expect(gpu.Texture.fullMipCount(1, 256), 1);
  });

  test('GpuContext.createTexture with mipLevelCount allocates a mip chain', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      8,
      8,
      mipLevelCount: 3,
    );
    expect(texture.mipLevelCount, 3);
    // Per-level sizes: 8*8*4=256, 4*4*4=64, 2*2*4=16.
    expect(texture.getMipLevelSizeInBytes(0), 256);
    expect(texture.getMipLevelSizeInBytes(1), 64);
    expect(texture.getMipLevelSizeInBytes(2), 16);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createTexture rejects out-of-range mipLevelCount', () async {
    try {
      gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 8, 8, mipLevelCount: 0);
      fail('Exception not thrown for mipLevelCount=0.');
    } catch (e) {
      expect(e.toString(), contains('mipLevelCount'));
    }
    try {
      // Max for 8x8 is 3.
      gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 8, 8, mipLevelCount: 4);
      fail('Exception not thrown for mipLevelCount above the maximum.');
    } catch (e) {
      expect(e.toString(), contains('mipLevelCount'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test(
    'GpuContext.createTexture fails if invalid sampleCount and texture type is passed.',
    () async {
      try {
        gpu.gpuContext.createTexture(
          gpu.StorageMode.hostVisible,
          100,
          100,
          sampleCount: 4,
          textureType: gpu.TextureType.texture2D,
        );
        fail('Exception not thrown when creating an invalid texture.');
      } catch (e) {
        expect(e.toString(), contains('Texture creation failed'));
      }
    },
    skip: !(impellerEnabled && flutterGpuEnabled),
  );

  test('Texture.overwrite', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 2, 2);

    const red = ui.Color.fromARGB(0xFF, 0xFF, 0, 0);
    const green = ui.Color.fromARGB(0xFF, 0, 0xFF, 0);
    texture.overwrite(
      Int32List.fromList(<int>[red.value, green.value, green.value, red.value]).buffer.asByteData(),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('CommandBuffer.copyBufferToTexture writes tightly packed texture regions', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 2, 2);
    final ByteData pixels = Uint8List.fromList(<int>[
      0xFF, 0x00, 0x00, 0xFF, // red
      0x00, 0xFF, 0x00, 0xFF, // green
      0x00, 0x00, 0xFF, 0xFF, // blue
      0xFF, 0xFF, 0x00, 0xFF, // yellow
    ]).buffer.asByteData();
    final gpu.DeviceBuffer source = gpu.gpuContext.createDeviceBufferWithCopy(pixels);

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    commandBuffer.copyBufferToTexture(
      gpu.BufferView(source, offsetInBytes: 0, lengthInBytes: 4),
      gpu.TextureRegion(texture, width: 1, height: 1),
    );
    commandBuffer.copyBufferToTexture(
      gpu.BufferView(source, offsetInBytes: 4, lengthInBytes: 4),
      gpu.TextureRegion(texture, x: 1, width: 1, height: 1),
    );
    commandBuffer.copyBufferToTexture(
      gpu.BufferView(source, offsetInBytes: 8, lengthInBytes: 8),
      gpu.TextureRegion(texture, y: 1, width: 2, height: 1),
    );
    await submitAndWait(commandBuffer);

    final ByteData bytes = await readTextureBytes(texture);
    expect(bytes.getUint8(0), 0xFF);
    expect(bytes.getUint8(1), 0x00);
    expect(bytes.getUint8(2), 0x00);
    expect(bytes.getUint8(3), 0xFF);
    final int bottomRightOffset = (1 + 1 * texture.width) * 4;
    expect(bytes.getUint8(bottomRightOffset), 0xFF);
    expect(bytes.getUint8(bottomRightOffset + 1), 0xFF);
    expect(bytes.getUint8(bottomRightOffset + 2), 0x00);
    expect(bytes.getUint8(bottomRightOffset + 3), 0xFF);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('CommandBuffer.copyTextureToTexture copies a texture region', () async {
    final gpu.Texture sourceTexture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      2,
      2,
    );
    final gpu.Texture destinationTexture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      2,
      2,
    );
    final ByteData pixels = Uint8List.fromList(<int>[
      0x00,
      0x00,
      0x00,
      0xFF,
      0x11,
      0x22,
      0x33,
      0xFF,
      0x44,
      0x55,
      0x66,
      0xFF,
      0xAA,
      0xBB,
      0xCC,
      0xFF,
    ]).buffer.asByteData();
    sourceTexture.overwrite(pixels);

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    commandBuffer.copyTextureToTexture(
      gpu.TextureRegion(sourceTexture, x: 1, y: 1, width: 1, height: 1),
      gpu.TextureDestinationRegion(destinationTexture),
    );
    await submitAndWait(commandBuffer);

    final ByteData bytes = await readTextureBytes(destinationTexture);
    expect(bytes.getUint8(0), 0xAA);
    expect(bytes.getUint8(1), 0xBB);
    expect(bytes.getUint8(2), 0xCC);
    expect(bytes.getUint8(3), 0xFF);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('CommandBuffer.copyTextureToBuffer appends successfully', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 4, 4);
    final ByteData pixels = Uint8List.fromList(List<int>.filled(4 * 4 * 4, 0xFF)).buffer
        .asByteData();
    texture.overwrite(pixels);

    final gpu.DeviceBuffer destination = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      2 * 2 * texture.format.bytesPerBlock,
    );
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    commandBuffer.copyTextureToBuffer(
      gpu.TextureRegion(texture, width: 2, height: 2),
      gpu.BufferView(
        destination,
        offsetInBytes: 0,
        lengthInBytes: 2 * 2 * texture.format.bytesPerBlock,
      ),
    );
    await submitAndWait(commandBuffer);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('CommandBuffer.copyBufferToTexture validates copy size', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 2, 2);
    final gpu.DeviceBuffer source = gpu.gpuContext.createDeviceBufferWithCopy(
      Uint8List.fromList(<int>[0xFF, 0x00, 0x00, 0xFF]).buffer.asByteData(),
    );
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    try {
      commandBuffer.copyBufferToTexture(
        gpu.BufferView(source, offsetInBytes: 0, lengthInBytes: 4),
        gpu.TextureRegion(texture),
      );
      fail('Exception not thrown for wrong copy size.');
    } catch (e) {
      expect(e.toString(), contains('must match the destination texture region size'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.overwrite throws for wrong buffer size', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 100, 100);

    const red = ui.Color.fromARGB(0xFF, 0xFF, 0, 0);
    try {
      texture.overwrite(
        Int32List.fromList(<int>[red.value, red.value, red.value, red.value]).buffer.asByteData(),
      );
      fail('Exception not thrown for wrong buffer size.');
    } catch (e) {
      expect(
        e.toString(),
        contains(
          'The length of sourceBytes (bytes: 16) must exactly match the size of mip level 0 (bytes: 40000)',
        ),
      );
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.overwrite writes to a non-zero mip level', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      8,
      8,
      mipLevelCount: 3,
    );
    const red = ui.Color.fromARGB(0xFF, 0xFF, 0, 0);
    const blue = ui.Color.fromARGB(0xFF, 0, 0, 0xFF);

    // Mip 0: 8x8 = 64 texels.
    texture.overwrite(Int32List.fromList(List<int>.filled(64, red.value)).buffer.asByteData());
    // Mip 1: 4x4 = 16 texels.
    texture.overwrite(
      Int32List.fromList(List<int>.filled(16, blue.value)).buffer.asByteData(),
      mipLevel: 1,
    );
    // Mip 2: 2x2 = 4 texels.
    texture.overwrite(
      Int32List.fromList(List<int>.filled(4, red.value)).buffer.asByteData(),
      mipLevel: 2,
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.overwrite throws for an out-of-range mipLevel', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      4,
      4,
      mipLevelCount: 2,
    );
    const red = ui.Color.fromARGB(0xFF, 0xFF, 0, 0);
    try {
      texture.overwrite(Int32List.fromList(<int>[red.value]).buffer.asByteData(), mipLevel: 2);
      fail('Exception not thrown for out-of-range mipLevel.');
    } catch (e) {
      expect(e.toString(), contains('mipLevel (2) must be in the range [0, 1]'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.overwrite throws for an out-of-range slice', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 2, 2);
    const red = ui.Color.fromARGB(0xFF, 0xFF, 0, 0);
    try {
      texture.overwrite(
        Int32List.fromList(List<int>.filled(4, red.value)).buffer.asByteData(),
        slice: 1,
      );
      fail('Exception not thrown for out-of-range slice.');
    } catch (e) {
      expect(e.toString(), contains('slice (1) must be in the range [0, 0]'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.overwrite writes each face of a cubemap', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      2,
      2,
      textureType: gpu.TextureType.textureCube,
    );
    expect(texture.sliceCount, 6);
    const colors = <ui.Color>[
      ui.Color.fromARGB(0xFF, 0xFF, 0, 0),
      ui.Color.fromARGB(0xFF, 0, 0xFF, 0),
      ui.Color.fromARGB(0xFF, 0, 0, 0xFF),
      ui.Color.fromARGB(0xFF, 0xFF, 0xFF, 0),
      ui.Color.fromARGB(0xFF, 0xFF, 0, 0xFF),
      ui.Color.fromARGB(0xFF, 0, 0xFF, 0xFF),
    ];
    for (var slice = 0; slice < 6; slice++) {
      final int v = colors[slice].value;
      texture.overwrite(Int32List.fromList(<int>[v, v, v, v]).buffer.asByteData(), slice: slice);
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.asImage returns a valid ui.Image handle', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 100, 100);

    final ui.Image image = texture.asImage();
    expect(image.width, 100);
    expect(image.height, 100);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.fromImage wraps a ui.Image without a copy', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawPaint(ui.Paint()..color = const ui.Color(0xFF00FF00));
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(16, 24);
    picture.dispose();

    final texture = gpu.Texture.fromImage(gpu.gpuContext, image);
    expect(texture.width, 16);
    expect(texture.height, 24);
    expect(texture.sampleCount, 1);
    expect(texture.textureType, gpu.TextureType.texture2D);
    expect(texture.enableShaderReadUsage, true);
    expect(texture.mipLevelCount, greaterThanOrEqualTo(1));
    expect(
      texture.format,
      anyOf(gpu.PixelFormat.r8g8b8a8UNormInt, gpu.PixelFormat.b8g8r8a8UNormInt),
    );

    // The wrapped texture is GPU resident and can be handed back to the UI.
    final ui.Image roundTrip = texture.asImage();
    expect(roundTrip.width, 16);
    expect(roundTrip.height, 24);

    image.dispose();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.fromImage shares storage with the source image', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawPaint(ui.Paint()..color = const ui.Color(0xFFFF0000));
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(8, 8);
    picture.dispose();

    final texture = gpu.Texture.fromImage(gpu.gpuContext, image);
    // Disposing the source image must not invalidate the wrapper, which holds
    // its own reference to the shared texture. Reading the texture back as an
    // image exercises the native texture (not the cached Dart fields).
    image.dispose();
    expect(texture.isValid, true);
    final ui.Image roundTrip = texture.asImage();
    expect(roundTrip.width, 8);
    expect(roundTrip.height, 8);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Texture.asImage throws when not shader readable', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      100,
      100,
      enableShaderReadUsage: false,
    );

    try {
      texture.asImage();
      fail('Exception not thrown when not shader readable.');
    } catch (e) {
      expect(
        e.toString(),
        contains('Only shader readable Flutter GPU textures can be used as UI Images'),
      );
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuImageSurface acquireNextFrame returns a presentable color texture', () async {
    final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(17, 19);

    expect(surface.width, 17);
    expect(surface.height, 19);
    expect(surface.format, gpu.gpuContext.defaultColorFormat);
    expect(surface.currentImage, isNull);
    expect(surface.debugBackingTextureCount, 0);

    final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();

    expect(frame.colorTexture.width, 17);
    expect(frame.colorTexture.height, 19);
    expect(frame.colorTexture.format, gpu.gpuContext.defaultColorFormat);
    expect(frame.colorTexture.enableRenderTargetUsage, isTrue);
    expect(frame.colorTexture.enableShaderReadUsage, isTrue);
    expect(frame.colorTexture.isValid, isTrue);
    expect(surface.debugBackingTextureCount, 1);

    frame.discard();
    expect(frame.colorTexture.isValid, isFalse);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuImageSurface present updates currentImage', () async {
    final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(17, 19);
    final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    final gpu.GpuPresentStatus status = frame.present(commandBuffer);
    expect(status, gpu.GpuPresentStatus.success);
    expect(frame.colorTexture.isValid, isFalse);

    final ui.Image? currentImage = surface.currentImage;
    expect(currentImage, isNotNull);
    expect(currentImage!.width, 17);
    expect(currentImage.height, 19);

    commandBuffer.submit();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuImageSurface present must happen before command buffer submit', () async {
    final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(17, 19);
    final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    commandBuffer.submit();

    try {
      frame.present(commandBuffer);
      fail('Exception not thrown for presenting after command buffer submit.');
    } catch (e) {
      expect(e.toString(), contains('SurfaceFrame.present must be called before submitting'));
    }
    frame.discard();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuImageSurface cannot present or discard the same frame twice', () async {
    final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(17, 19);
    final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    frame.present(commandBuffer);
    commandBuffer.submit();

    expect(() => frame.present(gpu.gpuContext.createCommandBuffer()), throwsA(isA<StateError>()));

    // Discarding an inactive frame is intentionally a no-op.
    frame.discard();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test(
    'GpuImageSurface acquireNextFrame throws if the previous present was never submitted',
    () async {
      final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(17, 19);
      final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();
      final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

      frame.present(commandBuffer);
      // Intentionally skip commandBuffer.submit() to simulate the footgun.

      expect(surface.acquireNextFrame, throwsA(isA<StateError>()));

      // Submitting clears the pending state so acquisition can resume.
      commandBuffer.submit();
      final gpu.GpuImageSurfaceFrame nextFrame = surface.acquireNextFrame();
      nextFrame.discard();
    },
    skip: !(impellerEnabled && flutterGpuEnabled),
  );

  test('GpuImageSurface discard releases an unpresented frame for reuse', () async {
    final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(17, 19);
    final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();
    expect(surface.debugBackingTextureCount, 1);

    frame.discard();
    expect(frame.colorTexture.isValid, isFalse);

    final gpu.GpuImageSurfaceFrame nextFrame = surface.acquireNextFrame();
    expect(surface.debugBackingTextureCount, 1);
    expect(nextFrame.colorTexture.isValid, isTrue);

    nextFrame.discard();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuImageSurface keeps current image out of the next acquired frame', () async {
    final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(17, 19);
    final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    frame.present(commandBuffer);
    commandBuffer.submit();
    expect(surface.currentImage!.width, 17);
    expect(surface.debugBackingTextureCount, 1);

    final gpu.GpuImageSurfaceFrame nextFrame = surface.acquireNextFrame();
    expect(surface.debugBackingTextureCount, 2);

    nextFrame.discard();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuImageSurface resize affects future acquired frames', () async {
    final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(17, 19);
    final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();

    expect(
      () => surface.resize(23, 29),
      throwsA(
        isA<StateError>().having(
          (StateError error) => error.message,
          'message',
          contains('SurfaceFrame is acquired'),
        ),
      ),
    );

    frame.discard();
    surface.resize(23, 29);
    expect(surface.width, 23);
    expect(surface.height, 29);
    expect(surface.debugBackingTextureCount, 0);

    final gpu.GpuImageSurfaceFrame resizedFrame = surface.acquireNextFrame();
    expect(resizedFrame.colorTexture.width, 23);
    expect(resizedFrame.colorTexture.height, 29);
    resizedFrame.discard();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuImageSurface can render clear color into presented image', () async {
    final gpu.GpuImageSurface surface = gpu.gpuContext.createImageSurface(100, 100);
    final gpu.GpuImageSurfaceFrame frame = surface.acquireNextFrame();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: frame.colorTexture, clearValue: Colors.lime),
      ),
    );

    frame.present(commandBuffer);
    commandBuffer.submit();
    await comparer.addGoldenImage(surface.currentImage!, 'flutter_gpu_test_clear_color.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.setStencilReference doesnt throw for valid values', () async {
    final RenderPassState state = createSimpleRenderPass();

    state.renderPass.setStencilReference(0);
    state.renderPass.setStencilReference(2 << 30);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.setStencilReference throws for invalid values', () async {
    final RenderPassState state = createSimpleRenderPass();

    try {
      state.renderPass.setStencilReference(-1);
      fail('Exception not thrown for out of bounds stencil reference.');
    } catch (e) {
      expect(e.toString(), contains('The stencil reference value must be in the range'));
    }

    try {
      state.renderPass.setStencilReference(2 << 31);
      fail('Exception not thrown for out of bounds stencil reference.');
    } catch (e) {
      expect(e.toString(), contains('The stencil reference value must be in the range'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.setStencilConfig doesnt throw for valid values', () async {
    final RenderPassState state = createSimpleRenderPass();

    state.renderPass.setStencilConfig(gpu.StencilConfig());
    state.renderPass.setStencilConfig(
      gpu.StencilConfig(
        compareFunction: gpu.CompareFunction.notEqual,
        depthFailureOperation: gpu.StencilOperation.decrementWrap,
        depthStencilPassOperation: gpu.StencilOperation.incrementWrap,
        stencilFailureOperation: gpu.StencilOperation.invert,
        readMask: 0,
        writeMask: 0,
      ),
      targetFace: gpu.StencilFace.back,
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.setStencilConfig throws for invalid masks', () async {
    final RenderPassState state = createSimpleRenderPass();

    try {
      state.renderPass.setStencilConfig(gpu.StencilConfig(readMask: -1));
      fail('Exception not thrown for invalid stencil read mask.');
    } catch (e) {
      expect(e.toString(), contains('The stencil read mask must be in the range'));
    }
    try {
      state.renderPass.setStencilConfig(gpu.StencilConfig(readMask: 0xFFFFFFFF + 1));
      fail('Exception not thrown for invalid stencil read mask.');
    } catch (e) {
      expect(e.toString(), contains('The stencil read mask must be in the range'));
    }

    try {
      state.renderPass.setStencilConfig(gpu.StencilConfig(writeMask: -1));
      fail('Exception not thrown for invalid stencil write mask.');
    } catch (e) {
      expect(e.toString(), contains('The stencil write mask must be in the range'));
    }
    try {
      state.renderPass.setStencilConfig(gpu.StencilConfig(writeMask: 0xFFFFFFFF + 1));
      fail('Exception not thrown for invalid stencil write mask.');
    } catch (e) {
      expect(e.toString(), contains('The stencil write mask must be in the range'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Binding a dead-code-eliminated sampler does not crash', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createOptimizedOutSamplerRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-0.5, -0.5, 0.5, -0.5, 0.0, 0.5]),
    );
    state.renderPass.bindVertexBuffer(vertices);
    state.renderPass.bindUniform(
      pipeline.vertexShader.getUniformSlot('VertInfo'),
      transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime)),
    );

    // `tex` is optimized out. Binding it used to crash; now it either binds or
    // is skipped, and either way the pass must draw.
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 1, 1);
    try {
      state.renderPass.bindTexture(pipeline.fragmentShader.getUniformSlot('tex'), texture);
    } on Exception {
      // Optimized out; binding it is a no-op.
    }

    state.renderPass.draw(3);
    state.commandBuffer.submit();
    expect(state.renderTexture.asImage(), isNotNull);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.bindTexture throws for deviceTransient Textures', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    // Although this is a non-texture uniform slot, it'll work fine for the
    // purposes of testing this error.
    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');

    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.deviceTransient,
      100,
      100,
    );

    try {
      state.renderPass.bindTexture(vertInfo, texture);
      fail('Exception not thrown when binding a transient texture.');
    } catch (e) {
      expect(
        e.toString(),
        contains('Textures with StorageMode.deviceTransient cannot be bound to a RenderPass'),
      );
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.maxSamplerAnisotropy reports at least 1', () async {
    expect(gpu.gpuContext.maxSamplerAnisotropy, greaterThanOrEqualTo(1));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.maxRenderTargetWidth and Height report a usable size', () async {
    // OpenGL ES 3.0 and up guarantee a GL_MAX_TEXTURE_SIZE of at least 2048
    // (OpenGL ES 2.0 only 64), and Vulkan's and Metal's minimums exceed it.
    final int width = gpu.gpuContext.maxRenderTargetWidth;
    final int height = gpu.gpuContext.maxRenderTargetHeight;
    expect(width, greaterThanOrEqualTo(2048));
    expect(height, greaterThanOrEqualTo(2048));

    // Render targets of the maximum width and of the maximum height can be
    // created and attached. (On OpenGL ES, the texture's storage and the
    // framebuffer are set up later on the reactor, so this only proves the
    // size is accepted at creation there.) Each is a single row or column,
    // rather than width x height, which could exhaust a CI runner's memory.
    for (final (int w, int h) in <(int, int)>[(width, 1), (1, height)]) {
      final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, w, h);
      final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
      commandBuffer.createRenderPass(
        gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: texture)),
      );
      commandBuffer.submit();
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.bindTexture throws for invalid SamplerOptions.maxAnisotropy', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    // Although this is a non-texture uniform slot, it'll work fine for the
    // purposes of testing this error.
    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');

    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 100, 100);

    try {
      state.renderPass.bindTexture(
        vertInfo,
        texture,
        sampler: gpu.SamplerOptions(maxAnisotropy: 0),
      );
      fail('Exception not thrown for a maxAnisotropy less than 1.');
    } catch (e) {
      expect(e.toString(), contains('maxAnisotropy must be at least 1'));
    }

    // Anisotropic filtering requires all filters to be linear.
    try {
      state.renderPass.bindTexture(
        vertInfo,
        texture,
        sampler: gpu.SamplerOptions(maxAnisotropy: 16),
      );
      fail('Exception not thrown for anisotropy with non-linear filters.');
    } catch (e) {
      expect(e.toString(), contains('must all be linear'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Performs no draw calls. Just clears the render target to a solid green color.
  test('Two RenderPasses in one CommandBuffer both render', () async {
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.Texture textureA = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
    );
    final gpu.Texture textureB = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
    );

    final gpu.RenderPass passA = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: textureA, clearValue: Colors.red)),
    );
    await drawTriangle(RenderPassState(textureA, commandBuffer, passA), Colors.lime);
    final gpu.RenderPass passB = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: textureB, clearValue: Colors.blue)),
    );
    await drawTriangle(RenderPassState(textureB, commandBuffer, passB), Colors.yellow);
    await submitAndWait(commandBuffer);

    final ByteData bytesA = await readTextureBytes(textureA);
    expect(pixelAt(bytesA, textureA, 50, 50), 0x00FF00FF);
    expect(pixelAt(bytesA, textureA, 2, 2), 0xFF0000FF);
    final ByteData bytesB = await readTextureBytes(textureB);
    expect(pixelAt(bytesB, textureB, 50, 50), 0xFFFF00FF);
    expect(pixelAt(bytesB, textureB, 2, 2), 0x0000FFFF);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('A RenderPass after a copy in one CommandBuffer loads its output', () async {
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
    );
    final red = Uint8List(100 * 100 * 4);
    for (var i = 0; i < red.length; i += 4) {
      red[i] = 0xFF;
      red[i + 3] = 0xFF;
    }
    final gpu.DeviceBuffer source = gpu.gpuContext.createDeviceBufferWithCopy(
      red.buffer.asByteData(),
    );

    commandBuffer.copyBufferToTexture(
      gpu.BufferView(source, offsetInBytes: 0, lengthInBytes: red.length),
      gpu.TextureRegion(texture),
    );
    final gpu.RenderPass renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: texture, loadAction: gpu.LoadAction.load),
      ),
    );
    await drawTriangle(RenderPassState(texture, commandBuffer, renderPass), Colors.lime);
    await submitAndWait(commandBuffer);

    final ByteData bytes = await readTextureBytes(texture);
    expect(pixelAt(bytes, texture, 50, 50), 0x00FF00FF);
    expect(pixelAt(bytes, texture, 2, 2), 0xFF0000FF);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('A copy after a RenderPass in one CommandBuffer reads its output', () async {
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.Texture rendered = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 4, 4);
    final gpu.Texture copied = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 4, 4);

    commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: rendered, clearValue: Colors.lime)),
    );
    commandBuffer.copyTextureToTexture(
      gpu.TextureRegion(rendered),
      gpu.TextureDestinationRegion(copied),
    );
    await submitAndWait(commandBuffer);

    final ByteData bytes = await readTextureBytes(copied);
    expect(pixelAt(bytes, copied, 0, 0), 0x00FF00FF);
    expect(pixelAt(bytes, copied, 3, 3), 0x00FF00FF);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass throws once the next RenderPass is created', () async {
    final RenderPassState state = createSimpleRenderPass();
    state.commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: state.renderTexture)),
    );
    expect(
      () => state.renderPass.setCullMode(gpu.CullMode.none),
      throwsPassEndedBy('CommandBuffer.createRenderPass()'),
    );
    expect(() => state.renderPass.draw(3), throwsPassEndedBy('CommandBuffer.createRenderPass()'));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass throws once a copy is recorded', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 1, 1);
    final gpu.DeviceBuffer source = gpu.gpuContext.createDeviceBufferWithCopy(
      Uint8List.fromList(<int>[0xFF, 0x00, 0x00, 0xFF]).buffer.asByteData(),
    );
    state.commandBuffer.copyBufferToTexture(
      gpu.BufferView(source, offsetInBytes: 0, lengthInBytes: 4),
      gpu.TextureRegion(texture),
    );
    expect(
      () => state.renderPass.setCullMode(gpu.CullMode.none),
      throwsPassEndedBy('CommandBuffer.copyBufferToTexture()'),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass throws once its CommandBuffer is submitted', () async {
    final RenderPassState state = createSimpleRenderPass();
    await submitAndWait(state.commandBuffer);
    expect(
      () => state.renderPass.setCullMode(gpu.CullMode.none),
      throwsPassEndedBy('CommandBuffer.submit()'),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('CommandBuffer.createRenderPass throws after submit', () async {
    final RenderPassState state = createSimpleRenderPass();
    await submitAndWait(state.commandBuffer);
    expect(
      () => state.commandBuffer.createRenderPass(
        gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: state.renderTexture)),
      ),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'CommandBuffer.createRenderPass() was called after the CommandBuffer was submitted.',
        ),
      ),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('CommandBuffer.copyBufferToTexture throws after submit', () async {
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 1, 1);
    final gpu.DeviceBuffer source = gpu.gpuContext.createDeviceBufferWithCopy(
      Uint8List.fromList(<int>[0xFF, 0x00, 0x00, 0xFF]).buffer.asByteData(),
    );
    await submitAndWait(commandBuffer);
    expect(
      () => commandBuffer.copyBufferToTexture(
        gpu.BufferView(source, offsetInBytes: 0, lengthInBytes: 4),
        gpu.TextureRegion(texture),
      ),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'CommandBuffer.copyBufferToTexture() was called after the CommandBuffer was submitted.',
        ),
      ),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass throws once ended', () async {
    final RenderPassState state = createSimpleRenderPass();
    state.renderPass.end();
    expect(
      () => state.renderPass.setCullMode(gpu.CullMode.none),
      throwsPassEndedBy('RenderPass.end()'),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.end can be called more than once', () async {
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 4, 4);
    final gpu.RenderPass renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: texture, clearValue: Colors.lime)),
    );
    renderPass.end();
    renderPass.end();
    await submitAndWait(commandBuffer);
    // Ending it again after submit does nothing either.
    renderPass.end();
    expect(() => renderPass.setCullMode(gpu.CullMode.none), throwsPassEndedBy('RenderPass.end()'));

    final ByteData bytes = await readTextureBytes(texture);
    expect(pixelAt(bytes, texture, 0, 0), 0x00FF00FF);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.end does nothing on a pass ended by the next command', () async {
    final RenderPassState state = createSimpleRenderPass();
    await submitAndWait(state.commandBuffer);
    state.renderPass.end();
    expect(
      () => state.renderPass.setCullMode(gpu.CullMode.none),
      throwsPassEndedBy('CommandBuffer.submit()'),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.supportsCompute is true on Metal and Vulkan only', () async {
    expect(
      gpu.gpuContext.supportsCompute,
      impellerBackend == 'metal' || impellerBackend == 'vulkan',
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Compute throws where GpuContext.supportsCompute is false', () async {
    if (gpu.gpuContext.supportsCompute) {
      markTestSkipped('Compute is supported by this GpuContext.');
      return;
    }
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    expect(() => commandBuffer.createComputePass(), throwsUnsupportedError);
    final gpu.Shader shader = await getComputeShader('ComputeTriangle');
    expect(() => gpu.gpuContext.createComputePipeline(shader), throwsUnsupportedError);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('A compute pass writes vertices that a later render pass draws', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline pipeline = await createComputePipeline('ComputeTriangle');
    final gpu.DeviceBuffer vertices = createTriangleVertexBuffer();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    computePass.bindPipeline(pipeline);
    computePass.bindUniform(
      pipeline.shader.getUniformSlot('TriangleInfo'),
      gpu.gpuContext.createHostBuffer().emplace(triangleInfo(1.0)),
    );
    computePass.bindStorageBuffer(
      pipeline.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    computePass.dispatch(1);
    final gpu.Texture texture = await drawComputedTriangle(commandBuffer, wholeBuffer(vertices));
    await submitAndWait(commandBuffer);

    // The vertex buffer starts zeroed, so the triangle only covers the
    // viewport if the dispatch wrote it before the draw read it.
    await expectTriangleCoversViewport(texture, covers: true);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('A render pass draws computed vertices where the compute shader placed them', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline pipeline = await createComputePipeline('ComputeTriangle');
    final gpu.DeviceBuffer vertices = createTriangleVertexBuffer();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    computePass.bindPipeline(pipeline);
    computePass.bindUniform(
      pipeline.shader.getUniformSlot('TriangleInfo'),
      gpu.gpuContext.createHostBuffer().emplace(triangleInfo(0.5)),
    );
    computePass.bindStorageBuffer(
      pipeline.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    computePass.dispatch(1);
    final gpu.Texture texture = await drawComputedTriangle(commandBuffer, wholeBuffer(vertices));
    await submitAndWait(commandBuffer);

    // At a scale of 0.5 the shader writes the vertices (-0.5, -0.5),
    // (1.5, -0.5) and (-0.5, 1.5). In the 100x100 texture, with y pointing
    // down, the triangle covers the pixels right of x = 25, above y = 75 and
    // left of the diagonal x - y = 50. Each check is at least 5 pixels from an
    // edge.
    final ByteData bytes = await readTextureBytes(texture);
    final expected = <(int, int), int>{
      // Inside, near each edge.
      (30, 70): kLimePixel,
      (50, 50): kLimePixel,
      (70, 30): kLimePixel,
      (30, 10): kLimePixel,
      // Left of x = 25, below y = 75, and past the diagonal.
      (20, 50): kRedPixel,
      (50, 80): kRedPixel,
      (80, 20): kRedPixel,
      // The corners.
      (1, 1): kRedPixel,
      (98, 1): kRedPixel,
      (1, 98): kRedPixel,
      (98, 98): kRedPixel,
    };
    for (final MapEntry<(int, int), int> entry in expected.entries) {
      final (int x, int y) = entry.key;
      expect(pixelAt(bytes, texture, x, y), entry.value, reason: 'pixel ($x, $y)');
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Dependent dispatches in one compute pass see earlier writes', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline generate = await createComputePipeline('ComputeTriangle');
    final gpu.ComputePipeline scale = await createComputePipeline('ComputeScale');
    final gpu.DeviceBuffer vertices = createTriangleVertexBuffer();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    computePass.bindPipeline(generate);
    computePass.bindUniform(
      generate.shader.getUniformSlot('TriangleInfo'),
      gpu.gpuContext.createHostBuffer().emplace(triangleInfo(0.25)),
    );
    computePass.bindStorageBuffer(
      generate.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    computePass.dispatch(1);
    computePass.bindPipeline(scale);
    computePass.bindStorageBuffer(
      scale.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    // Each dispatch doubles what the one before it wrote, without a barrier
    // and with the bindings left in place: 0.25 to 0.5 to 1. A dispatch with
    // no workgroups does nothing.
    computePass.dispatch(1);
    computePass.dispatch(0);
    computePass.dispatch(1, 1, 0);
    computePass.dispatch(1);
    final gpu.Texture texture = await drawComputedTriangle(commandBuffer, wholeBuffer(vertices));
    await submitAndWait(commandBuffer);

    await expectTriangleCoversViewport(texture, covers: true);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Compute passes in separate CommandBuffers see earlier writes', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline generate = await createComputePipeline('ComputeTriangle');
    final gpu.ComputePipeline scale = await createComputePipeline('ComputeScale');
    final gpu.DeviceBuffer vertices = createTriangleVertexBuffer();

    final gpu.CommandBuffer first = gpu.gpuContext.createCommandBuffer();
    final gpu.ComputePass generatePass = first.createComputePass();
    generatePass.bindPipeline(generate);
    generatePass.bindUniform(
      generate.shader.getUniformSlot('TriangleInfo'),
      gpu.gpuContext.createHostBuffer().emplace(triangleInfo(0.5)),
    );
    generatePass.bindStorageBuffer(
      generate.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    generatePass.dispatch(1);
    first.submit();

    final gpu.CommandBuffer second = gpu.gpuContext.createCommandBuffer();
    final gpu.ComputePass scalePass = second.createComputePass();
    scalePass.bindPipeline(scale);
    scalePass.bindStorageBuffer(
      scale.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    scalePass.dispatch(1);
    final gpu.Texture texture = await drawComputedTriangle(second, wholeBuffer(vertices));
    await submitAndWait(second);

    await expectTriangleCoversViewport(texture, covers: true);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('A binding set binds compute shader resources', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline pipeline = await createComputePipeline('ComputeTriangle');
    final gpu.DeviceBuffer vertices = createTriangleVertexBuffer();
    final gpu.DeviceBuffer otherVertices = createTriangleVertexBuffer();
    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BindingSet bindingSet = gpu.gpuContext.createBindingSet(
      uniforms: <gpu.UniformSlot, gpu.BufferView>{
        pipeline.shader.getUniformSlot('TriangleInfo'): transients.emplace(triangleInfo(1.0)),
      },
      storageBuffers: <gpu.StorageBufferSlot, gpu.BufferView>{
        pipeline.shader.getStorageBufferSlot('Vertices'): wholeBuffer(otherVertices),
      },
    );
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    computePass.bindPipeline(pipeline);
    computePass.bindSet(bindingSet);
    // An individual bind overrides the set's binding.
    computePass.bindStorageBuffer(
      pipeline.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    computePass.dispatch(1);
    final gpu.Texture texture = await drawComputedTriangle(commandBuffer, wholeBuffer(vertices));
    final gpu.Texture otherTexture = await drawComputedTriangle(
      commandBuffer,
      wholeBuffer(otherVertices),
    );
    await submitAndWait(commandBuffer);

    await expectTriangleCoversViewport(texture, covers: true);
    await expectTriangleCoversViewport(otherTexture, covers: false);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('A compute shader samples a bound texture', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline pipeline = await createComputePipeline('ComputeTextureTriangle');
    final gpu.Texture scaleTexture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      1,
      1,
    );
    // A red channel of 1 scales the triangle to cover the viewport.
    scaleTexture.overwrite(Uint8List.fromList(<int>[0xFF, 0, 0, 0xFF]).buffer.asByteData());
    final gpu.DeviceBuffer vertices = createTriangleVertexBuffer();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    computePass.bindPipeline(pipeline);
    computePass.bindTexture(pipeline.shader.getUniformSlot('scale_texture'), scaleTexture);
    computePass.bindStorageBuffer(
      pipeline.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    computePass.dispatch(1);
    final gpu.Texture texture = await drawComputedTriangle(commandBuffer, wholeBuffer(vertices));
    await submitAndWait(commandBuffer);

    await expectTriangleCoversViewport(texture, covers: true);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Shader.getStorageBufferSlot reflects the storage buffer layout', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.Shader shader = await getComputeShader('ComputeReflection');
    final gpu.StorageBufferSlot input = shader.getStorageBufferSlot('InputData');
    expect(input.sizeInBytes, 16);
    expect(input.runtimeArrayStrideInBytes, 16);
    final gpu.StorageBufferSlot output = shader.getStorageBufferSlot('OutputData');
    expect(output.sizeInBytes, 0);
    expect(output.runtimeArrayStrideInBytes, 16);
    final gpu.StorageBufferSlot accumulator = shader.getStorageBufferSlot('Accumulator');
    expect(accumulator.sizeInBytes, 16);
    expect(accumulator.runtimeArrayStrideInBytes, 0);
    expect(identical(shader.getStorageBufferSlot('InputData'), input), isTrue);

    // There is no slot for a storage buffer the shader does not declare.
    expect(() => shader.getStorageBufferSlot('NotAStorageBuffer'), throwsArgumentError);

    // `Unused` is declared but never read. Metal's shader compiler removes it
    // and Vulkan's keeps it, but it reflects the same on both.
    final gpu.StorageBufferSlot unused = shader.getStorageBufferSlot('Unused');
    expect(unused.sizeInBytes, 16);
    expect(unused.runtimeArrayStrideInBytes, 0);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('ComputePass.bindStorageBuffer validates the BufferView', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.Shader shader = await getComputeShader('ComputeReflection');
    // InputData is a 16-byte header followed by 16-byte elements.
    final gpu.StorageBufferSlot input = shader.getStorageBufferSlot('InputData');
    final int alignment = gpu.gpuContext.minimumStorageBufferByteAlignment;
    final gpu.DeviceBuffer buffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.devicePrivate,
      alignment + 256,
    );
    gpu.BufferView view(int offset, int length) {
      return gpu.BufferView(buffer, offsetInBytes: offset, lengthInBytes: length);
    }

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.ComputePass computePass = commandBuffer.createComputePass();

    // A header and zero, one or two elements.
    computePass.bindStorageBuffer(input, view(0, 16));
    computePass.bindStorageBuffer(input, view(0, 48));
    computePass.bindStorageBuffer(input, view(alignment, 32));

    // Shorter than the header.
    expect(
      () => computePass.bindStorageBuffer(input, view(0, 8)),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.message,
          'message',
          contains('needs at least 16 bytes'),
        ),
      ),
    );
    // A partial trailing element.
    expect(
      () => computePass.bindStorageBuffer(input, view(0, 40)),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.message,
          'message',
          contains('partial element'),
        ),
      ),
    );
    // Past the end of the buffer, or empty.
    expect(() => computePass.bindStorageBuffer(input, view(alignment, 512)), throwsArgumentError);
    expect(() => computePass.bindStorageBuffer(input, view(0, 0)), throwsArgumentError);
    // A storage buffer the shader does not declare has no slot to bind.
    expect(
      () => computePass.bindStorageBuffer(
        shader.getStorageBufferSlot('NotAStorageBuffer'),
        view(0, 16),
      ),
      throwsArgumentError,
    );
    // An offset that is not a multiple of the alignment.
    if (alignment > 1) {
      expect(
        () => computePass.bindStorageBuffer(input, view(alignment ~/ 2, 32)),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.message,
            'message',
            contains('minimumStorageBufferByteAlignment'),
          ),
        ),
      );
    }

    // Binding sets check storage buffer views the same way.
    expect(
      () => gpu.gpuContext.createBindingSet(
        storageBuffers: <gpu.StorageBufferSlot, gpu.BufferView>{input: view(0, 40)},
      ),
      throwsArgumentError,
    );
    gpu.gpuContext.createBindingSet(
      storageBuffers: <gpu.StorageBufferSlot, gpu.BufferView>{input: view(0, 32)},
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Storage buffers only bind to compute shaders', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.DeviceBuffer buffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.devicePrivate,
      64,
    );
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    // The vertex shader declares no storage buffers, nor does a compute pass
    // take its uniforms.
    expect(
      () => computePass.bindStorageBuffer(
        pipeline.vertexShader.getStorageBufferSlot('VertInfo'),
        wholeBuffer(buffer),
      ),
      throwsArgumentError,
    );
    expect(
      () => computePass.bindUniform(
        pipeline.vertexShader.getUniformSlot('VertInfo'),
        wholeBuffer(buffer),
      ),
      throwsA(isA<Exception>()),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('ComputePass.dispatch throws without a pipeline or a binding', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline pipeline = await createComputePipeline('ComputeTriangle');
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.ComputePass computePass = commandBuffer.createComputePass();

    expect(() => computePass.dispatch(1), throwsStateError);
    // With no workgroups there is nothing to dispatch, so nothing is needed.
    computePass.dispatch(0);
    expect(() => computePass.dispatch(-1), throwsRangeError);

    computePass.bindPipeline(pipeline);
    computePass.bindUniform(
      pipeline.shader.getUniformSlot('TriangleInfo'),
      gpu.gpuContext.createHostBuffer().emplace(triangleInfo(1.0)),
    );
    expect(
      () => computePass.dispatch(1),
      throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'message',
          contains("storage buffer 'Vertices', but nothing is bound to it"),
        ),
      ),
    );

    // Once bound, the same pass dispatches.
    computePass.bindStorageBuffer(
      pipeline.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(createTriangleVertexBuffer()),
    );
    computePass.dispatch(1);
    // Clearing drops the bindings but keeps the pipeline.
    computePass.clearBindings();
    expect(() => computePass.dispatch(1), throwsA(isA<Exception>()));
    await submitAndWait(commandBuffer);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Resources a compute shader never uses must be bound on every backend', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline generate = await createComputePipeline('ComputeTriangle');
    final gpu.ComputePipeline scale = await createComputePipeline('ComputeScaleWithUnused');
    final gpu.DeviceBuffer vertices = createTriangleVertexBuffer();
    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();

    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    computePass.bindPipeline(generate);
    computePass.bindUniform(
      generate.shader.getUniformSlot('TriangleInfo'),
      transients.emplace(triangleInfo(0.5)),
    );
    computePass.bindStorageBuffer(
      generate.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    computePass.dispatch(1);

    // `Unused` and `UnusedInfo` are declared but never read. Metal's shader
    // compiler removes them and Vulkan's keeps them, so the shader only takes
    // the same bindings on both if they are required on both.
    computePass.bindPipeline(scale);
    computePass.bindStorageBuffer(
      scale.shader.getStorageBufferSlot('Vertices'),
      wholeBuffer(vertices),
    );
    Matcher throwsUnbound(String binding) {
      return throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'message',
          contains('$binding, but nothing is bound to it'),
        ),
      );
    }

    expect(() => computePass.dispatch(1), throwsUnbound("uniform struct 'UnusedInfo'"));
    computePass.bindUniform(
      scale.shader.getUniformSlot('UnusedInfo'),
      transients.emplace(float32(<double>[0, 0, 0, 0])),
    );
    expect(() => computePass.dispatch(1), throwsUnbound("storage buffer 'Unused'"));
    final gpu.StorageBufferSlot unused = scale.shader.getStorageBufferSlot('Unused');
    expect(unused.sizeInBytes, 16);
    // The binding is validated like any other.
    expect(
      () => computePass.bindStorageBuffer(
        unused,
        gpu.BufferView(createTriangleVertexBuffer(), offsetInBytes: 0, lengthInBytes: 8),
      ),
      throwsArgumentError,
    );
    computePass.bindStorageBuffer(
      unused,
      wholeBuffer(gpu.gpuContext.createDeviceBufferWithCopy(ByteData(16))),
    );
    computePass.dispatch(1);
    final gpu.Texture texture = await drawComputedTriangle(commandBuffer, wholeBuffer(vertices));
    await submitAndWait(commandBuffer);

    // Half size doubled covers the viewport.
    await expectTriangleCoversViewport(texture, covers: true);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext reports compute limits where compute is supported', () async {
    final gpu.ComputeExtent size = gpu.gpuContext.maxComputeWorkgroupSize;
    final gpu.ComputeExtent count = gpu.gpuContext.maxComputeWorkgroupCount;
    if (!gpu.gpuContext.supportsCompute) {
      expect(gpu.gpuContext.maxComputeWorkgroupInvocations, 0);
      expect(size, const gpu.ComputeExtent(0, 0, 0));
      expect(count, const gpu.ComputeExtent(0, 0, 0));
      expect(gpu.gpuContext.maxComputeSharedMemorySizeInBytes, 0);
      return;
    }
    // At least the portable floor that every device with compute meets.
    expect(gpu.gpuContext.maxComputeWorkgroupInvocations, greaterThanOrEqualTo(128));
    expect(size.x, greaterThanOrEqualTo(128));
    expect(size.y, greaterThanOrEqualTo(128));
    expect(size.z, greaterThanOrEqualTo(64));
    expect(count.x, greaterThan(0));
    expect(count.y, greaterThan(0));
    expect(count.z, greaterThan(0));
    expect(gpu.gpuContext.maxComputeSharedMemorySizeInBytes, greaterThanOrEqualTo(16384));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createComputePipeline rejects a workgroup over the device limits', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.Shader shader = await getComputeShader('ComputeOversized');
    expect(
      () => gpu.gpuContext.createComputePipeline(shader),
      throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'message',
          contains('has a workgroup size of 1024x1024x1'),
        ),
      ),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.createComputePipeline rejects a render shader', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.RenderPipeline renderPipeline = await createUnlitRenderPipeline();
    expect(
      () => gpu.gpuContext.createComputePipeline(renderPipeline.vertexShader),
      throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'message',
          contains('is not a compute shader'),
        ),
      ),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('ComputePass throws once the next pass is created', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.ComputePipeline pipeline = await createComputePipeline('ComputeTriangle');
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.ComputePass first = commandBuffer.createComputePass();
    final gpu.ComputePass second = commandBuffer.createComputePass();
    expect(() => first.dispatch(1), throwsComputePassEndedBy('CommandBuffer.createComputePass()'));

    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 4, 4);
    final gpu.RenderPass renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: texture)),
    );
    expect(
      () => second.bindPipeline(pipeline),
      throwsComputePassEndedBy('CommandBuffer.createRenderPass()'),
    );

    // A compute pass ends the render pass before it too.
    final gpu.ComputePass third = commandBuffer.createComputePass();
    expect(
      () => renderPass.setCullMode(gpu.CullMode.none),
      throwsPassEndedBy('CommandBuffer.createComputePass()'),
    );
    await submitAndWait(commandBuffer);
    expect(() => third.clearBindings(), throwsComputePassEndedBy('CommandBuffer.submit()'));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('ComputePass throws once a copy is recorded', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 1, 1);
    final gpu.DeviceBuffer source = gpu.gpuContext.createDeviceBufferWithCopy(
      Uint8List.fromList(<int>[0xFF, 0x00, 0x00, 0xFF]).buffer.asByteData(),
    );
    commandBuffer.copyBufferToTexture(
      gpu.BufferView(source, offsetInBytes: 0, lengthInBytes: 4),
      gpu.TextureRegion(texture),
    );
    expect(
      () => computePass.dispatch(1),
      throwsComputePassEndedBy('CommandBuffer.copyBufferToTexture()'),
    );
    await submitAndWait(commandBuffer);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('ComputePass throws once ended, and end can be called again', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.ComputePass computePass = commandBuffer.createComputePass();
    computePass.end();
    computePass.end();
    expect(() => computePass.dispatch(1), throwsComputePassEndedBy('ComputePass.end()'));
    await submitAndWait(commandBuffer);
    computePass.end();
    expect(() => computePass.clearBindings(), throwsComputePassEndedBy('ComputePass.end()'));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('CommandBuffer.createComputePass throws after submit', () async {
    if (skipUnlessComputeIsSupported()) {
      return;
    }
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    await submitAndWait(commandBuffer);
    expect(
      () => commandBuffer.createComputePass(),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          'CommandBuffer.createComputePass() was called after the CommandBuffer was submitted.',
        ),
      ),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Can render clear color', () async {
    final RenderPassState state = createSimpleRenderPass(clearColor: Colors.lime);

    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_clear_color.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.doesSupportFramebufferRenderMipmap returns a bool', () async {
    expect(gpu.gpuContext.doesSupportFramebufferRenderMipmap, isA<bool>());
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Can render into a cube map slice', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      4,
      4,
      textureType: gpu.TextureType.textureCube,
    );
    expect(texture.sliceCount, 6);

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final renderTarget = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: texture, slice: 2, clearValue: Colors.lime),
    );
    commandBuffer.createRenderPass(renderTarget);
    commandBuffer.submit();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Can render into a non-zero mip level', () async {
    // Rendering into a non-zero mip level needs ES 3.0 or
    // GL_OES_fbo_render_mipmap on the GLES backend.
    if (!gpu.gpuContext.doesSupportFramebufferRenderMipmap) {
      markTestSkipped('Backend does not support rendering into non-zero mip levels.');
      return;
    }
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      8,
      8,
      mipLevelCount: 3,
    );

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final renderTarget = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: texture, mipLevel: 1, clearValue: Colors.lime),
    );
    commandBuffer.createRenderPass(renderTarget);
    commandBuffer.submit();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('ColorAttachment throws for an out-of-range mipLevel', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      4,
      4,
      mipLevelCount: 2,
    );
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final renderTarget = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: texture, mipLevel: 2),
    );
    try {
      commandBuffer.createRenderPass(renderTarget);
      fail('Exception not thrown for out-of-range mipLevel.');
    } catch (e) {
      expect(e.toString(), contains('mipLevel (2) must be in the range [0, 1]'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('ColorAttachment throws for an out-of-range slice', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 4, 4);
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final renderTarget = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: texture, slice: 1),
    );
    try {
      commandBuffer.createRenderPass(renderTarget);
      fail('Exception not thrown for out-of-range slice.');
    } catch (e) {
      expect(e.toString(), contains('slice (1) must be in the range [0, 0]'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderTarget throws when attachment sizes do not match', () async {
    // The color attachment renders into mip 1 (4x4) while the depth-stencil
    // attachment renders into mip 0 (8x8).
    final gpu.Texture color = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      8,
      8,
      mipLevelCount: 2,
    );
    final gpu.Texture depthStencil = gpu.gpuContext.createTexture(
      gpu.StorageMode.deviceTransient,
      8,
      8,
      format: gpu.gpuContext.defaultDepthStencilFormat,
    );
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final renderTarget = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: color, mipLevel: 1),
      depthStencilAttachment: gpu.DepthStencilAttachment(texture: depthStencil),
    );
    try {
      commandBuffer.createRenderPass(renderTarget);
      fail('Exception not thrown for mismatched attachment sizes.');
    } catch (e) {
      expect(e.toString(), contains('must render into the same size'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Regression test for https://github.com/flutter/flutter/issues/157324
  test('Can bind uniforms in range', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');

    final ByteData vertInfoData = float32(<double>[
      1, 0, 0, 0, // mvp
      0, 1, 0, 0, // mvp
      0, 0, 1, 0, // mvp
      0, 0, 0, 1, // mvp
      0, 1, 0, 1, // color
    ]);
    final gpu.DeviceBuffer uniformBuffer = gpu.gpuContext.createDeviceBufferWithCopy(vertInfoData);
    final gooduniformBufferView = gpu.BufferView(
      uniformBuffer,
      offsetInBytes: 0,
      lengthInBytes: uniformBuffer.sizeInBytes,
    );
    state.renderPass.bindUniform(vertInfo, gooduniformBufferView);

    final badUniformBufferView = gpu.BufferView(
      uniformBuffer,
      offsetInBytes: 0,
      lengthInBytes: uniformBuffer.sizeInBytes + 1,
    );
    try {
      state.renderPass.bindUniform(vertInfo, badUniformBufferView);
      fail('Exception not thrown for bad buffer view range.');
    } catch (e) {
      expect(e.toString(), contains('Failed to bind uniform'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Shader.getUniformSlot returns the same slot for repeat lookups', () async {
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.UniformSlot first = pipeline.vertexShader.getUniformSlot('VertInfo');
    final gpu.UniformSlot second = pipeline.vertexShader.getUniformSlot('VertInfo');
    expect(identical(first, second), isTrue);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.bindUniform throws for an unknown uniform name', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.DeviceBuffer uniformBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
      float32(<double>[1, 2, 3, 4]),
    );
    final uniformBufferView = gpu.BufferView(
      uniformBuffer,
      offsetInBytes: 0,
      lengthInBytes: uniformBuffer.sizeInBytes,
    );
    final gpu.UniformSlot unknownSlot = pipeline.vertexShader.getUniformSlot('DoesNotExist');
    try {
      state.renderPass.bindUniform(unknownSlot, uniformBufferView);
      fail('Exception not thrown for an unknown uniform name.');
    } catch (e) {
      expect(e.toString(), contains('Failed to bind uniform'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Renders a green triangle pointing downwards.
  test('Can render triangle', () async {
    final RenderPassState state = createSimpleRenderPass();
    await drawTriangle(state, Colors.lime);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_triangle.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Renders the same green triangle as the non-indexed test, this time by
  // walking a 3-entry index buffer with drawIndexed.
  test('Can render triangle with drawIndexed', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5]),
    );
    final gpu.BufferView indices = transients.emplace(
      Uint16List.fromList(<int>[0, 1, 2]).buffer.asByteData(),
    );
    state.renderPass.bindVertexBuffer(vertices);
    state.renderPass.bindIndexBuffer(indices, gpu.IndexType.int16);
    state.renderPass.bindUniform(
      pipeline.vertexShader.getUniformSlot('VertInfo'),
      transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime)),
    );
    state.renderPass.drawIndexed(3);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_triangle.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Renders the same green triangle as the non-indexed test, this time
  // supplying the uniform through a reusable BindingSet instead of a per-draw
  // bindUniform call.
  test('Can render triangle with a BindingSet', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    state.renderPass.bindVertexBuffer(
      transients.emplace(float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5])),
    );

    final gpu.BindingSet bindings = gpu.gpuContext.createBindingSet(
      uniforms: <gpu.UniformSlot, gpu.BufferView>{
        pipeline.vertexShader.getUniformSlot('VertInfo'): transients.emplace(
          unlitUBO(Matrix4.identity(), Colors.lime),
        ),
      },
    );
    // Binding the same set repeatedly is the expected per-draw usage, and
    // must leave exactly one binding in the slot.
    state.renderPass.bindSet(bindings);
    state.renderPass.bindSet(bindings);
    state.renderPass.draw(3);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_triangle.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Set bindings are applied before individual binds, so a bindUniform to the
  // same slot wins. The set paints the triangle red and the override paints it
  // the green of the shared triangle golden.
  test('Individual binds override a bound BindingSet', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    state.renderPass.bindVertexBuffer(
      transients.emplace(float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5])),
    );

    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
    state.renderPass.bindSet(
      gpu.gpuContext.createBindingSet(
        uniforms: <gpu.UniformSlot, gpu.BufferView>{
          vertInfo: transients.emplace(unlitUBO(Matrix4.identity(), Vector4(1.0, 0.0, 0.0, 1.0))),
        },
      ),
    );
    state.renderPass.bindUniform(
      vertInfo,
      transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime)),
    );
    state.renderPass.draw(3);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_triangle.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // A texture and uniform bound through a set must reach the shader exactly
  // like the per-draw binds they replace, on every backend.
  test('BindingSet bindings render the same as per-draw binds', () async {
    final gpu.Texture texture = gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 2, 2);
    final magenta = Uint8List(2 * 2 * 4);
    for (var i = 0; i < magenta.length; i += 4) {
      magenta[i] = 0xFF;
      magenta[i + 1] = 0x00;
      magenta[i + 2] = 0xFF;
      magenta[i + 3] = 0xFF;
    }
    texture.overwrite(magenta.buffer.asByteData());

    // A fullscreen quad. Each vertex is position (vec3), texture_coords
    // (vec2), and a white color (vec4) so the sampled texel passes through.
    final quad = <double>[
      -1, -1, 0, 0, 0, 1, 1, 1, 1, //
      1, -1, 0, 1, 0, 1, 1, 1, 1, //
      1, 1, 0, 1, 1, 1, 1, 1, 1, //
      -1, -1, 0, 0, 0, 1, 1, 1, 1, //
      1, 1, 0, 1, 1, 1, 1, 1, 1, //
      -1, 1, 0, 0, 1, 1, 1, 1, 1, //
    ];

    Future<ByteData> renderQuad({required bool withBindingSet}) async {
      final RenderPassState state = createSimpleRenderPass();
      final gpu.RenderPipeline pipeline = await createTextureRenderPipeline();
      state.renderPass.bindPipeline(pipeline);

      final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
      state.renderPass.bindVertexBuffer(transients.emplace(float32(quad)));

      final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
      final gpu.UniformSlot tex = pipeline.fragmentShader.getUniformSlot('tex');
      final gpu.BufferView mvp = transients.emplace(mvpUBO(Matrix4.identity()));
      if (withBindingSet) {
        state.renderPass.bindSet(
          gpu.gpuContext.createBindingSet(
            uniforms: <gpu.UniformSlot, gpu.BufferView>{vertInfo: mvp},
            textures: <gpu.UniformSlot, gpu.TextureBinding>{tex: gpu.TextureBinding(texture)},
          ),
        );
      } else {
        state.renderPass.bindUniform(vertInfo, mvp);
        state.renderPass.bindTexture(tex, texture);
      }
      state.renderPass.draw(6);
      await submitAndWait(state.commandBuffer);
      return readTextureBytes(state.renderTexture);
    }

    final ByteData perDraw = await renderQuad(withBindingSet: false);
    final ByteData viaSet = await renderQuad(withBindingSet: true);
    expect(viaSet.lengthInBytes, perDraw.lengthInBytes);
    expect(
      Uint8List.view(viaSet.buffer, viaSet.offsetInBytes, viaSet.lengthInBytes),
      Uint8List.view(perDraw.buffer, perDraw.offsetInBytes, perDraw.lengthInBytes),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // A set validates its entries once at creation, so a name the shader does
  // not declare must fail there rather than silently at draw time.
  test('createBindingSet throws for an unknown uniform name', () async {
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView view = transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime));

    try {
      gpu.gpuContext.createBindingSet(
        uniforms: <gpu.UniformSlot, gpu.BufferView>{
          pipeline.vertexShader.getUniformSlot('DoesNotExist'): view,
        },
      );
      fail('Exception not thrown for an unknown uniform name.');
    } catch (e) {
      expect(e.toString(), contains("no uniform struct named 'DoesNotExist'"));
    }

    try {
      gpu.gpuContext.createBindingSet(
        textures: <gpu.UniformSlot, gpu.TextureBinding>{
          pipeline.fragmentShader.getUniformSlot('DoesNotExist'): gpu.TextureBinding(
            gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 1, 1),
          ),
        },
      );
      fail('Exception not thrown for an unknown texture name.');
    } catch (e) {
      expect(e.toString(), contains("no texture named 'DoesNotExist'"));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('bindSet throws RangeError for out-of-range slot', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BindingSet bindings = gpu.gpuContext.createBindingSet(
      uniforms: <gpu.UniformSlot, gpu.BufferView>{
        pipeline.vertexShader.getUniformSlot('VertInfo'): transients.emplace(
          unlitUBO(Matrix4.identity(), Colors.lime),
        ),
      },
    );

    expect(() => state.renderPass.bindSet(bindings, slot: -1), throwsRangeError);
    expect(
      () => state.renderPass.bindSet(bindings, slot: gpu.RenderPass.maxBindingSets),
      throwsRangeError,
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Samples a texture whose mip chain was uploaded by hand with
  // Texture.overwrite(mipLevel:) rather than generated, exercising the
  // manually-mipped sampling path end to end through Flutter GPU. The quad is
  // magnified, so the shader samples the base level and the golden is the four
  // colored quadrants of mip 0.
  test('Can sample a manually-mipped texture', () async {
    // Both backends this test runs on (Metal and ANGLE GLES 3) support
    // sampling hand-uploaded mip chains. This is the capability an app should
    // check before relying on them.
    expect(gpu.gpuContext.doesSupportManuallyMippedTextures, true);

    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      8,
      8,
      mipLevelCount: 2,
    );

    // Mip 0 is an 8x8, 2x2 grid of red/green/blue/white quadrants.
    final mip0 = Uint8List(8 * 8 * 4);
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        final int i = (y * 8 + x) * 4;
        final bool right = x >= 4;
        final bool bottom = y >= 4;
        var r = 0, g = 0, b = 0;
        if (!right && !bottom) {
          r = 0xFF; // Top-left red.
        } else if (right && !bottom) {
          g = 0xFF; // Top-right green.
        } else if (!right && bottom) {
          b = 0xFF; // Bottom-left blue.
        } else {
          r = g = b = 0xFF; // Bottom-right white.
        }
        mip0[i] = r;
        mip0[i + 1] = g;
        mip0[i + 2] = b;
        mip0[i + 3] = 0xFF;
      }
    }
    texture.overwrite(mip0.buffer.asByteData());

    // Mip 1 is a 4x4 of solid orange. Uploading it keeps the declared chain
    // complete so the texture samples on backends that require every level.
    final mip1 = Uint8List(4 * 4 * 4);
    for (var i = 0; i < mip1.length; i += 4) {
      mip1[i] = 0xFF; // r
      mip1[i + 1] = 0x80; // g
      mip1[i + 2] = 0x00; // b
      mip1[i + 3] = 0xFF; // a
    }
    texture.overwrite(mip1.buffer.asByteData(), mipLevel: 1);

    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createTextureRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    // A fullscreen quad. Each vertex is position (vec3), texture_coords (vec2),
    // and a white color (vec4) so the sampled texel passes through unmodified.
    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[
        -1, -1, 0, 0, 0, 1, 1, 1, 1, //
        1, -1, 0, 1, 0, 1, 1, 1, 1, //
        1, 1, 0, 1, 1, 1, 1, 1, 1, //
        -1, -1, 0, 0, 0, 1, 1, 1, 1, //
        1, 1, 0, 1, 1, 1, 1, 1, 1, //
        -1, 1, 0, 0, 1, 1, 1, 1, 1, //
      ]),
    );
    state.renderPass.bindVertexBuffer(vertices);
    state.renderPass.bindUniform(
      pipeline.vertexShader.getUniformSlot('VertInfo'),
      transients.emplace(mvpUBO(Matrix4.identity())),
    );
    state.renderPass.bindTexture(pipeline.fragmentShader.getUniformSlot('tex'), texture);
    state.renderPass.draw(6);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_manually_mipped_texture.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('2D array textures can be created and uploaded per layer', () async {
    if (!gpu.gpuContext.doesSupportTextureArrays) {
      // Creating an array texture on a backend that does not support them
      // fails fast at creation instead of later at upload.
      expect(
        () => gpu.gpuContext.createTexture(
          gpu.StorageMode.hostVisible,
          4,
          4,
          textureType: gpu.TextureType.texture2DArray,
          layerCount: 2,
        ),
        throwsArgumentError,
      );
      return;
    }

    // More than 6 layers, to cover slices beyond the cubemap face range.
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      4,
      4,
      textureType: gpu.TextureType.texture2DArray,
      layerCount: 8,
    );
    expect(texture.textureType, gpu.TextureType.texture2DArray);
    expect(texture.layerCount, 8);
    expect(texture.sliceCount, 8);

    final layer = Uint8List(4 * 4 * 4);
    for (var slice = 0; slice < texture.sliceCount; slice++) {
      layer.fillRange(0, layer.length, 0x10 * (slice + 1));
      texture.overwrite(layer.buffer.asByteData(), slice: slice);
    }

    // Out-of-range slices and layer counts are rejected.
    expect(() => texture.overwrite(layer.buffer.asByteData(), slice: 8), throwsException);
    expect(
      () => gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        4,
        4,
        textureType: gpu.TextureType.texture2DArray,
        layerCount: 0,
      ),
      throwsArgumentError,
    );
    expect(
      () => gpu.gpuContext.createTexture(gpu.StorageMode.hostVisible, 4, 4, layerCount: 2),
      throwsArgumentError,
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('sampling a 2D array texture reads the selected layer', () async {
    if (!gpu.gpuContext.doesSupportTextureArrays) {
      return;
    }

    // Each layer is a solid gray with a distinct, ascending intensity so the
    // check below is independent of RGBA/BGRA channel order.
    const layerValues = <int>[0x28, 0x78, 0xDC];
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      4,
      4,
      textureType: gpu.TextureType.texture2DArray,
      layerCount: layerValues.length,
    );
    final layer = Uint8List(4 * 4 * 4);
    for (var slice = 0; slice < layerValues.length; slice++) {
      layer.fillRange(0, layer.length, layerValues[slice]);
      texture.overwrite(layer.buffer.asByteData(), slice: slice);
    }

    final gpu.RenderPipeline pipeline = await createArrayTextureRenderPipeline();
    for (var slice = 0; slice < layerValues.length; slice++) {
      final RenderPassState state = createSimpleRenderPass();
      state.renderPass.bindPipeline(pipeline);

      // A fullscreen quad with white vertex colors, so the sampled layer value
      // passes through unmodified.
      final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
      final gpu.BufferView vertices = transients.emplace(
        float32(<double>[
          -1, -1, 0, 0, 0, 1, 1, 1, 1, //
          1, -1, 0, 1, 0, 1, 1, 1, 1, //
          1, 1, 0, 1, 1, 1, 1, 1, 1, //
          -1, -1, 0, 0, 0, 1, 1, 1, 1, //
          1, 1, 0, 1, 1, 1, 1, 1, 1, //
          -1, 1, 0, 0, 1, 1, 1, 1, 1, //
        ]),
      );
      state.renderPass.bindVertexBuffer(vertices);
      state.renderPass.bindUniform(
        pipeline.vertexShader.getUniformSlot('VertInfo'),
        transients.emplace(mvpUBO(Matrix4.identity())),
      );
      state.renderPass.bindUniform(
        pipeline.fragmentShader.getUniformSlot('FragInfo'),
        transients.emplace(float32(<double>[slice.toDouble()])),
      );
      state.renderPass.bindTexture(pipeline.fragmentShader.getUniformSlot('tex'), texture);
      state.renderPass.draw(6);
      state.commandBuffer.submit();

      final ByteData pixels = await readTextureBytes(state.renderTexture);
      final int value = pixels.getUint8(0);
      expect(
        (value - layerValues[slice]).abs(),
        lessThanOrEqualTo(1),
        reason: 'Expected layer $slice value ${layerValues[slice]}, got $value',
      );
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('drawIndexed throws when no index buffer is bound', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5]),
    );
    state.renderPass.bindVertexBuffer(vertices);
    state.renderPass.bindUniform(
      pipeline.vertexShader.getUniformSlot('VertInfo'),
      transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime)),
    );

    expect(
      () => state.renderPass.drawIndexed(3),
      throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'message',
          contains('Failed to append drawIndexed'),
        ),
      ),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Regression test for flutter/flutter#186393: a Flutter GPU shader whose
  // uniform block uses an instance variable name that does not normalize
  // to the block name (e.g. `uniform ColorParams { ... } params;`) used
  // to silently bind every member to GL location -1 on the OpenGL ES
  // backend, producing a black render. `impellerc` now canonicalizes the
  // instance name to `_<BlockName>` for GL targets so the block resolves
  // correctly on all backends.
  test('Uniform block with non-conforming instance name binds on all backends', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    final gpu.RenderPipeline pipeline = gpu.gpuContext.createRenderPipeline(
      library['UnlitVertex']!,
      library['UnlitFragmentAltInstance']!,
    );
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5]),
    );
    state.renderPass.bindVertexBuffer(vertices);

    // Vertex shader writes v_color from VertInfo.color; pick white so the
    // final pixel color is dictated entirely by ColorParams.base_color.
    state.renderPass.bindUniform(
      pipeline.vertexShader.getUniformSlot('VertInfo'),
      transients.emplace(unlitUBO(Matrix4.identity(), Vector4(1, 1, 1, 1))),
    );

    // Bind the fragment shader's uniform block by its *block* name. Without
    // canonicalization, GLES would bind the members to location -1 and
    // sample zeros here.
    state.renderPass.bindUniform(
      pipeline.fragmentShader.getUniformSlot('ColorParams'),
      transients.emplace(float32(<double>[1.0, 0.0, 0.0, 1.0])),
    );

    state.renderPass.draw(3);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_uniform_block_alt_instance.png');

    // Belt-and-suspenders: also assert programmatically that the center of
    // the rendered triangle is red. If the bug regresses, the uniform reads
    // zero and the triangle renders as fully transparent black. Sampling a
    // single pixel inside the triangle catches that without relying on
    // golden-file plumbing.
    final ByteData? bytes = await image.toByteData();
    expect(bytes, isNotNull);
    final int centerOffset = (image.width ~/ 2 + image.height ~/ 2 * image.width) * 4;
    final int b0 = bytes!.getUint8(centerOffset);
    final int b1 = bytes.getUint8(centerOffset + 1);
    final int b2 = bytes.getUint8(centerOffset + 2);
    final int b3 = bytes.getUint8(centerOffset + 3);
    // Format may be RGBA or BGRA depending on backend; check that exactly
    // one of the first three channels is red-saturated and the others are
    // dark, with full alpha.
    expect(
      b0 + b1 + b2,
      greaterThan(200),
      reason:
          'Center pixel was black (channels=$b0,$b1,$b2,$b3); '
          'uniform block likely failed to bind.',
    );
    expect(b3, greaterThan(200), reason: 'Center pixel alpha was low (channels=$b0,$b1,$b2,$b3).');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // A custom VertexLayout that matches the shader bundle's default for the
  // UnlitVertex shader (one buffer at slot 0, vec2 position at offset 0)
  // should produce identical pipeline behavior. This pins the shape of the
  // VertexLayout/VertexBuffer/VertexAttribute/VertexFormat API and the FFI
  // plumbing through createRenderPipeline.
  test('Can render triangle with explicit VertexLayout', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    final gpu.RenderPipeline pipeline = gpu.gpuContext.createRenderPipeline(
      library['UnlitVertex']!,
      library['UnlitFragment']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 8,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(name: 'position', format: gpu.VertexFormat.float32x2),
            ],
          ),
        ],
      ),
    );
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5]),
    );
    final gpu.BufferView vertInfo = transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime));
    state.renderPass.bindVertexBuffer(vertices);
    state.renderPass.bindUniform(pipeline.vertexShader.getUniformSlot('VertInfo'), vertInfo);
    state.renderPass.draw(3);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_triangle.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Can render instanced triangles with instance-rate vertex buffer', () async {
    const triangleVertexCount = 3;
    const triangleInstanceCount = 4;
    final RenderPassState state = createSimpleRenderPass();

    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    final gpu.RenderPipeline pipeline = gpu.gpuContext.createRenderPipeline(
      library['InstancedVertex']!,
      library['InstancedFragment']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: <gpu.VertexBuffer>[
          gpu.VertexBuffer(
            strideInBytes: 8,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(name: 'position', format: gpu.VertexFormat.float32x2),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 24,
            stepMode: gpu.VertexStepMode.instance,
            attributes: <gpu.VertexAttribute>[
              gpu.VertexAttribute(name: 'instance_offset', format: gpu.VertexFormat.float32x2),
              gpu.VertexAttribute(
                name: 'instance_color',
                offsetInBytes: 8,
                format: gpu.VertexFormat.float32x4,
              ),
            ],
          ),
        ],
      ),
    );
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[
        -0.18, 0.18, //
        0.0, -0.18, //
        0.18, 0.18, //
      ]),
    );
    final gpu.BufferView instances = transients.emplace(
      float32(<double>[
        -0.45, 0.45, 1, 0, 0, 1, //
        0.45, 0.45, 0, 1, 0, 1, //
        -0.45, -0.45, 0, 0, 1, 1, //
        0.45, -0.45, 1, 1, 0, 1, //
      ]),
    );
    final gpu.BufferView vertInfo = transients.emplace(mvpUBO(Matrix4.identity()));
    state.renderPass.bindVertexBuffer(vertices);
    state.renderPass.bindVertexBuffer(instances, slot: 1);
    state.renderPass.bindUniform(pipeline.vertexShader.getUniformSlot('VertInfo'), vertInfo);
    state.renderPass.draw(triangleVertexCount, instanceCount: triangleInstanceCount);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_instanced_triangles.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('createRenderPipeline rejects VertexLayout with wrong attribute format', () async {
    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    try {
      gpu.gpuContext.createRenderPipeline(
        library['UnlitVertex']!,
        library['UnlitFragment']!,
        vertexLayout: const gpu.VertexLayout(
          buffers: <gpu.VertexBuffer>[
            gpu.VertexBuffer(
              strideInBytes: 8,
              attributes: <gpu.VertexAttribute>[
                // UnlitVertex declares a float `vec2 position`, so binding
                // a uint32x2 (different scalar type class) here must throw.
                // Component-count mismatches are NOT errors: a buffer can
                // supply more or fewer components than the shader reads,
                // matching the default-substitution rules every modern HAL
                // uses.
                gpu.VertexAttribute(name: 'position', format: gpu.VertexFormat.uint32x2),
              ],
            ),
          ],
        ),
      );
      fail('Expected exception for mismatched VertexFormat scalar type.');
    } catch (e) {
      expect(
        e.toString(),
        contains("format does not match the vertex shader's declared input type"),
      );
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('VertexFormat sizes follow from the format names', () {
    final pattern = RegExp(r'^(?:float|sint|uint|snorm|unorm)(8|16|32)(?:x([234]))?(?:Bgra)?$');
    expect(gpu.VertexFormat.values.length, 50);
    for (final gpu.VertexFormat format in gpu.VertexFormat.values) {
      if (format == gpu.VertexFormat.unorm10_10_10_2) {
        expect(format.bytesPerElement, 4);
        expect(format.componentCount, 4);
        continue;
      }
      final RegExpMatch? match = pattern.firstMatch(format.name);
      expect(match, isNotNull, reason: format.name);
      final int components = int.parse(match!.group(2) ?? '1');
      expect(format.componentCount, components, reason: format.name);
      expect(
        format.bytesPerElement,
        int.parse(match.group(1)!) ~/ 8 * components,
        reason: format.name,
      );
    }
    // The values the enum first shipped with keep their indices.
    expect(gpu.VertexFormat.float32.index, 0);
    expect(gpu.VertexFormat.uint32.index, 4);
    expect(gpu.VertexFormat.sint32x4.index, 11);
  });

  test('GpuContext.supportsVertexFormat agrees with createRenderPipeline', () async {
    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    // Every backend has to support these.
    for (final format in <gpu.VertexFormat>[
      gpu.VertexFormat.float32x2,
      gpu.VertexFormat.unorm8x4,
      gpu.VertexFormat.snorm8x2,
      gpu.VertexFormat.unorm16x2,
      gpu.VertexFormat.snorm16x4,
    ]) {
      expect(gpu.gpuContext.supportsVertexFormat(format), isTrue, reason: format.name);
    }

    // UnlitVertex declares `vec2 position`, which float and normalized formats
    // can feed and integer formats cannot.
    for (final gpu.VertexFormat format in gpu.VertexFormat.values) {
      final bool supported = gpu.gpuContext.supportsVertexFormat(format);
      final bool integer = format.name.startsWith('sint') || format.name.startsWith('uint');
      Object? error;
      try {
        gpu.gpuContext.createRenderPipeline(
          library['UnlitVertex']!,
          library['UnlitFragment']!,
          vertexLayout: gpu.VertexLayout(
            buffers: <gpu.VertexBuffer>[
              gpu.VertexBuffer(
                strideInBytes: 16,
                attributes: <gpu.VertexAttribute>[
                  gpu.VertexAttribute(name: 'position', format: format),
                ],
              ),
            ],
          ),
        );
      } catch (e) {
        error = e;
      }
      if (!supported) {
        expect(
          error.toString(),
          allOf(contains('VertexFormat.${format.name}'), contains('supportsVertexFormat')),
        );
      } else if (integer) {
        expect(
          error.toString(),
          contains("format does not match the vertex shader's declared input type"),
          reason: format.name,
        );
      } else {
        expect(error, isNull, reason: format.name);
      }
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('createRenderPipeline rejects VertexAttribute that overruns stride', () async {
    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    try {
      gpu.gpuContext.createRenderPipeline(
        library['UnlitVertex']!,
        library['UnlitFragment']!,
        vertexLayout: const gpu.VertexLayout(
          buffers: <gpu.VertexBuffer>[
            gpu.VertexBuffer(
              strideInBytes: 8,
              attributes: <gpu.VertexAttribute>[
                // float32x2 (8 bytes) at offset 4 with stride 8 overruns by 4.
                gpu.VertexAttribute(
                  name: 'position',
                  offsetInBytes: 4,
                  format: gpu.VertexFormat.float32x2,
                ),
              ],
            ),
          ],
        ),
      );
      fail('Expected exception for offset+format overruning stride.');
    } catch (e) {
      expect(e.toString(), contains('overruns stride'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('createRenderPipeline rejects VertexLayout with overlapping attributes', () async {
    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    try {
      gpu.gpuContext.createRenderPipeline(
        library['UnlitVertex']!,
        library['UnlitFragment']!,
        vertexLayout: const gpu.VertexLayout(
          buffers: <gpu.VertexBuffer>[
            gpu.VertexBuffer(
              strideInBytes: 8,
              attributes: <gpu.VertexAttribute>[
                // Two attributes both occupying bytes [0, 8) in the same
                // buffer. The second one isn't a real shader input, but
                // the overlap check fires before the name check.
                gpu.VertexAttribute(name: 'position', format: gpu.VertexFormat.float32x2),
                gpu.VertexAttribute(name: 'aliased', format: gpu.VertexFormat.float32x2),
              ],
            ),
          ],
        ),
      );
      fail('Expected exception for overlapping VertexAttributes.');
    } catch (e) {
      final msg = e.toString();
      expect(msg, contains('overlaps'));
      expect(msg, contains("'position'"));
      expect(msg, contains("'aliased'"));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('bindVertexBuffer throws RangeError for out-of-range slot', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5]),
    );

    expect(() => state.renderPass.bindVertexBuffer(vertices, slot: -1), throwsRangeError);
    expect(() => state.renderPass.bindVertexBuffer(vertices, slot: 16), throwsRangeError);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('bindVertexBuffer and bindIndexBuffer reject views outside their buffer', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.DeviceBuffer buffer = gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      24,
    );

    for (final view in <gpu.BufferView>[
      gpu.BufferView(buffer, offsetInBytes: 8, lengthInBytes: 24),
      gpu.BufferView(buffer, offsetInBytes: -4, lengthInBytes: 8),
      gpu.BufferView(buffer, offsetInBytes: 0, lengthInBytes: -1),
      // Starts 15 below the largest int (`-1 >>> 1`), so its end wraps past it.
      gpu.BufferView(buffer, offsetInBytes: (-1 >>> 1) - 15, lengthInBytes: 32),
    ]) {
      expect(() => state.renderPass.bindVertexBuffer(view), throwsRangeError);
      expect(() => state.renderPass.bindIndexBuffer(view, gpu.IndexType.int16), throwsRangeError);
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('drawIndexed rejects more indices than the bound index buffer holds', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    state.renderPass.bindVertexBuffer(
      transients.emplace(float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5])),
    );
    state.renderPass.bindUniform(
      pipeline.vertexShader.getUniformSlot('VertInfo'),
      transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime)),
    );

    // Three 16-bit indices.
    state.renderPass.bindIndexBuffer(
      transients.emplace(Uint16List.fromList(<int>[0, 1, 2]).buffer.asByteData()),
      gpu.IndexType.int16,
    );
    expect(() => state.renderPass.drawIndexed(4), throwsRangeError);
    state.renderPass.drawIndexed(3);

    // The same six bytes hold one 32-bit index.
    state.renderPass.bindIndexBuffer(
      transients.emplace(Uint16List.fromList(<int>[0, 1, 2]).buffer.asByteData()),
      gpu.IndexType.int32,
    );
    expect(() => state.renderPass.drawIndexed(2), throwsRangeError);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('draw throws StateError on sparse vertex buffer bindings', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5]),
    );

    // Bind only slot 1 (skipping slot 0). draw() must surface a clear
    // error rather than letting the underlying HAL validation fail
    // silently or render with an empty slot.
    state.renderPass.bindVertexBuffer(vertices, slot: 1);
    expect(
      () => state.renderPass.draw(3),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          allOf(contains('sparse'), contains('slot(s) 0')),
        ),
      ),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('draw calls reject negative instanceCount', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5]),
    );
    state.renderPass.bindVertexBuffer(vertices);

    expect(() => state.renderPass.draw(3, instanceCount: -1), throwsRangeError);
    expect(() => state.renderPass.drawIndexed(3, instanceCount: -1), throwsRangeError);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('draw calls with zero count or instanceCount are no-ops', () async {
    final RenderPassState state = createSimpleRenderPass();
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    state.renderPass.draw(0);
    state.renderPass.draw(3, instanceCount: 0);
    state.renderPass.drawIndexed(0);
    state.renderPass.drawIndexed(3, instanceCount: 0);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('createRenderPipeline rejects VertexAttribute with unknown name', () async {
    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    try {
      gpu.gpuContext.createRenderPipeline(
        library['UnlitVertex']!,
        library['UnlitFragment']!,
        vertexLayout: const gpu.VertexLayout(
          buffers: <gpu.VertexBuffer>[
            gpu.VertexBuffer(
              strideInBytes: 8,
              attributes: <gpu.VertexAttribute>[
                gpu.VertexAttribute(
                  name: 'nonexistent_attribute',
                  format: gpu.VertexFormat.float32x2,
                ),
              ],
            ),
          ],
        ),
      );
      fail('Expected exception for unknown attribute name.');
    } catch (e) {
      expect(
        e.toString(),
        contains('does not match any input declared by the bound vertex shader'),
      );
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // The awaited library exposes the bundle's shaders and can drive a pipeline.
  test('ShaderLibrary.fromAsset loads a usable library', () async {
    final gpu.ShaderLibrary? library = await gpu.ShaderLibrary.fromAsset('test.shaderbundle');
    expect(library, isNotNull);

    final gpu.Shader? vertex = library!['UnlitVertex'];
    final gpu.Shader? fragment = library['UnlitFragment'];
    expect(vertex, isNotNull);
    expect(fragment, isNotNull);

    // The shaders are real enough to build a pipeline from.
    final gpu.RenderPipeline pipeline = gpu.gpuContext.createRenderPipeline(vertex!, fragment!);
    expect(pipeline.vertexShader, vertex);
    expect(pipeline.fragmentShader, fragment);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Two distinct shader bundles can ship the same entrypoint names without
  // colliding in the shared shader registry. `test.shaderbundle` and
  // `test_alt.shaderbundle` both export `UnlitFragment` and `UnlitVertex`
  // entrypoints; without the per-bundle namespacing they would register at
  // the same registry key and the second load would evict the first. With
  // namespacing the asset paths (the bundle library_ids) make the keys
  // distinct, so both bundles can be loaded and used in the same process.
  test('Two shader bundles with the same entrypoint names do not collide', () async {
    final gpu.ShaderLibrary? libraryA = await gpu.ShaderLibrary.fromAsset('test.shaderbundle');
    final gpu.ShaderLibrary? libraryB = await gpu.ShaderLibrary.fromAsset('test_alt.shaderbundle');
    expect(libraryA, isNotNull);
    expect(libraryB, isNotNull);

    final gpu.Shader? unlitVertexA = libraryA!['UnlitVertex'];
    final gpu.Shader? unlitFragmentA = libraryA['UnlitFragment'];
    final gpu.Shader? unlitVertexB = libraryB!['UnlitVertex'];
    final gpu.Shader? unlitFragmentB = libraryB['UnlitFragment'];
    expect(unlitVertexA, isNotNull);
    expect(unlitFragmentA, isNotNull);
    expect(unlitVertexB, isNotNull);
    expect(unlitFragmentB, isNotNull);

    // Both pipelines must register and remain usable. Without namespacing,
    // `RuntimeEffectContents::RegisterShader`-style eviction would tear one
    // of these pipelines down at registration time and the second draw
    // would render against invalid state. With namespacing they coexist.
    final gpu.RenderPipeline pipelineA = gpu.gpuContext.createRenderPipeline(
      unlitVertexA!,
      unlitFragmentA!,
    );
    final gpu.RenderPipeline pipelineB = gpu.gpuContext.createRenderPipeline(
      unlitVertexB!,
      unlitFragmentB!,
    );

    void drawWithPipeline(RenderPassState state, gpu.RenderPipeline pipeline, Vector4 color) {
      state.renderPass.bindPipeline(pipeline);
      final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
      final gpu.BufferView vertices = transients.emplace(
        float32(<double>[-0.5, 0.5, 0.0, -0.5, 0.5, 0.5]),
      );
      final gpu.BufferView vertInfoData = transients.emplace(unlitUBO(Matrix4.identity(), color));
      state.renderPass.bindVertexBuffer(vertices);
      final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
      state.renderPass.bindUniform(vertInfo, vertInfoData);
      state.renderPass.draw(3);
    }

    final RenderPassState stateA = createSimpleRenderPass();
    drawWithPipeline(stateA, pipelineA, Colors.lime);
    stateA.commandBuffer.submit();

    final RenderPassState stateB = createSimpleRenderPass();
    drawWithPipeline(stateB, pipelineB, Colors.lime);
    stateB.commandBuffer.submit();
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Renders a green triangle pointing downwards using polygon mode line.
  test('Can render triangle with polygon mode line.', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    // Configure blending with defaults (just to test the bindings).
    state.renderPass.setColorBlendEnable(true);
    state.renderPass.setColorBlendEquation(gpu.ColorBlendEquation());

    // Set polygon mode.
    state.renderPass.setPolygonMode(gpu.PolygonMode.line);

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
    state.renderPass.bindVertexBuffer(vertices);

    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
    state.renderPass.bindUniform(vertInfo, vertInfoData);
    state.renderPass.draw(3);

    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_triangle_polygon_mode.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Renders a green triangle pointing downwards, with 4xMSAA.
  test('Can render triangle with MSAA', () async {
    final RenderPassState state = createSimpleRenderPassWithMSAA();
    await drawTriangle(state, Colors.lime);
    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_triangle_msaa.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled && gpu.gpuContext.doesSupportOffscreenMSAA));

  test('Rendering with MSAA throws exception when offscreen MSAA is not supported', () async {
    try {
      final RenderPassState state = createSimpleRenderPassWithMSAA();
      await drawTriangle(state, Colors.lime);
      state.commandBuffer.submit();
      fail('Exception not thrown when offscreen MSAA is not supported.');
    } catch (e) {
      expect(
        e.toString(),
        contains(
          'The backend does not support multisample anti-aliasing for offscreen color and stencil attachments',
        ),
      );
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled && !gpu.gpuContext.doesSupportOffscreenMSAA));

  // Renders a hollow green triangle pointing downwards.
  test('Can render hollowed out triangle using stencil ops', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    // Configure blending with defaults (just to test the bindings).
    state.renderPass.setColorBlendEnable(true);
    state.renderPass.setColorBlendEquation(gpu.ColorBlendEquation());

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[
        -0.5, 0.5, //
        0.0, -0.5, //
        0.5, 0.5, //
      ]),
    );
    final gpu.BufferView innerClipVertInfo = transients.emplace(
      float32(<double>[
        0.5, 0, 0, 0, // mvp
        0, 0.5, 0, 0, // mvp
        0, 0, 0.5, 0, // mvp
        0, 0, 0, 1, // mvp
        0, 1, 0, 1, // color
      ]),
    );
    final gpu.BufferView outerGreenVertInfo = transients.emplace(
      float32(<double>[
        1, 0, 0, 0, // mvp
        0, 1, 0, 0, // mvp
        0, 0, 1, 0, // mvp
        0, 0, 0, 1, // mvp
        0, 1, 0, 1, // color
      ]),
    );
    state.renderPass.bindVertexBuffer(vertices);

    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');

    // First, punch out a scaled down triangle in the stencil buffer.
    // Since the stencil buffer is initialized to 0, we set the stencil ref to 1
    // and the compare to `equial`, which will result in the stencil test
    // failing. But on failure, we increment the stencil in order to punch out
    // the triangle.

    state.renderPass.bindUniform(vertInfo, innerClipVertInfo);
    state.renderPass.setStencilReference(1);
    state.renderPass.setStencilConfig(
      gpu.StencilConfig(
        compareFunction: gpu.CompareFunction.equal,
        stencilFailureOperation: gpu.StencilOperation.incrementClamp,
      ),
    );
    state.renderPass.draw(3);

    // Next, render the outer triangle with the stencil ref set to zero, so that
    // the stencil test passes everywhere except where the inner triangle was
    // punched out.

    state.renderPass.setStencilReference(0);
    // Set the stencil config to turn off the increment. For this golden test
    // we technically don't need to do this, but we do it here just to exercise
    // the API.
    state.renderPass.setStencilConfig(
      gpu.StencilConfig(compareFunction: gpu.CompareFunction.equal),
    );
    state.renderPass.bindUniform(vertInfo, outerGreenVertInfo);
    state.renderPass.draw(3);

    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_triangle_stencil.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('Drawing respects cull mode', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    state.renderPass.setColorBlendEnable(true);
    state.renderPass.setColorBlendEquation(gpu.ColorBlendEquation());

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    // Counter-clockwise triangle.
    final triangle = <double>[
      -0.5, 0.5, //
      0.0, -0.5, //
      0.5, 0.5, //
    ];
    final gpu.BufferView vertices = transients.emplace(float32(triangle));

    void drawTriangle(Vector4 color) {
      final gpu.BufferView vertInfoUboFront = transients.emplace(
        unlitUBO(Matrix4.identity(), color),
      );

      final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
      state.renderPass.bindVertexBuffer(vertices);
      state.renderPass.bindUniform(vertInfo, vertInfoUboFront);
      state.renderPass.draw(3);
    }

    // Draw the green rectangle.
    // Defaults to clockwise winding order. So frontface culling should not
    // impact the green triangle.
    state.renderPass.setCullMode(gpu.CullMode.frontFace);
    drawTriangle(Colors.lime);

    // Backface cull a red triangle.
    state.renderPass.setCullMode(gpu.CullMode.backFace);
    drawTriangle(Colors.red);

    // Invert the winding mode and frontface cull a red rectangle.
    state.renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
    state.renderPass.setCullMode(gpu.CullMode.frontFace);
    drawTriangle(Colors.red);

    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_cull_mode.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Renders a hexagon using line strip primitive type.
  test('Can render hollow hexagon using line strip primitive type', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    // Configure blending with defaults (just to test the bindings).
    state.renderPass.setColorBlendEnable(true);
    state.renderPass.setColorBlendEquation(gpu.ColorBlendEquation());

    // Set primitive type
    state.renderPass.setPrimitiveType(gpu.PrimitiveType.lineStrip);

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[1.0, 0.0, 0.5, 0.8, -0.5, 0.8, -1.0, 0.0, -0.5, -0.8, 0.5, -0.8, 1.0, 0.0]),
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
    state.renderPass.bindVertexBuffer(vertices);

    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
    state.renderPass.bindUniform(vertInfo, vertInfoData);
    state.renderPass.draw(7);

    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_hexgon_line_strip.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Renders the middle part triangle using scissor.
  test('Can render portion of the triangle using scissor', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    // Configure blending with defaults (just to test the bindings).
    state.renderPass.setColorBlendEnable(true);
    state.renderPass.setColorBlendEquation(gpu.ColorBlendEquation());

    // Set primitive type.
    state.renderPass.setPrimitiveType(gpu.PrimitiveType.triangle);

    // Set scissor.
    state.renderPass.setScissor(gpu.Scissor(x: 25, width: 50, height: 100));

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-1.0, -1.0, 0.0, 1.0, 1.0, -1.0]),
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
    state.renderPass.bindVertexBuffer(vertices);

    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
    state.renderPass.bindUniform(vertInfo, vertInfoData);
    state.renderPass.draw(3);

    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_scissor.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.setScissor doesnt throw for valid values', () async {
    final RenderPassState state = createSimpleRenderPass();

    state.renderPass.setScissor(gpu.Scissor(x: 25, width: 50, height: 100));
    state.renderPass.setScissor(gpu.Scissor(width: 50, height: 100));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.setScissor throws for invalid values', () async {
    final RenderPassState state = createSimpleRenderPass();

    try {
      state.renderPass.setScissor(gpu.Scissor(x: -1, width: 50, height: 100));
      fail('Exception not thrown for invalid scissor.');
    } catch (e) {
      expect(e.toString(), contains('Invalid values for scissor. All values should be positive.'));
    }

    try {
      state.renderPass.setScissor(gpu.Scissor(width: 50, height: -100));
      fail('Exception not thrown for invalid scissor.');
    } catch (e) {
      expect(e.toString(), contains('Invalid values for scissor. All values should be positive.'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.setViewport doesnt throw for valid values', () async {
    final RenderPassState state = createSimpleRenderPass();

    state.renderPass.setViewport(gpu.Viewport(x: 25, width: 50, height: 100));
    state.renderPass.setViewport(gpu.Viewport(width: 50, height: 100));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.setViewport throws for invalid values', () async {
    final RenderPassState state = createSimpleRenderPass();

    try {
      state.renderPass.setViewport(gpu.Viewport(x: -1, width: 50, height: 100));
      fail('Exception not thrown for invalid viewport.');
    } catch (e) {
      expect(e.toString(), contains('Invalid values for viewport. All values should be positive.'));
    }

    try {
      state.renderPass.setViewport(gpu.Viewport(width: 50, height: -100));
      fail('Exception not thrown for invalid viewport.');
    } catch (e) {
      expect(e.toString(), contains('Invalid values for viewport. All values should be positive.'));
    }
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  // Renders the middle part triangle using viewport.
  test('Can render portion of the triangle using viewport', () async {
    final RenderPassState state = createSimpleRenderPass();

    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    state.renderPass.bindPipeline(pipeline);

    // Configure blending with defaults (just to test the bindings).
    state.renderPass.setColorBlendEnable(true);
    state.renderPass.setColorBlendEquation(gpu.ColorBlendEquation());

    // Set primitive type.
    state.renderPass.setPrimitiveType(gpu.PrimitiveType.triangle);

    // Set viewport.
    state.renderPass.setViewport(gpu.Viewport(x: 25, width: 50, height: 100));

    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    final gpu.BufferView vertices = transients.emplace(
      float32(<double>[-1.0, -1.0, 0.0, 1.0, 1.0, -1.0]),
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
    state.renderPass.bindVertexBuffer(vertices);

    final gpu.UniformSlot vertInfo = pipeline.vertexShader.getUniformSlot('VertInfo');
    state.renderPass.bindUniform(vertInfo, vertInfoData);
    state.renderPass.draw(3);

    state.commandBuffer.submit();

    final ui.Image image = state.renderTexture.asImage();
    await comparer.addGoldenImage(image, 'flutter_gpu_test_viewport.png');
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.prepareRenderPipeline builds a pipeline ahead of its draw', () async {
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
    );
    final gpu.RenderTarget renderTarget = createPreparationTarget(texture);
    final gpu.RenderPipelineState state = preparationState(0xA1);
    final int prepared = gpu.gpuContext.preparedPipelineCount;
    final int built = gpu.gpuContext.builtPipelineCount;
    final int compiledAtDraw = gpu.gpuContext.drawCompiledPipelineCount;

    final gpu.PreparedPipeline preparedPipeline = gpu.gpuContext.prepareRenderPipeline(
      pipeline,
      target: gpu.RenderTargetLayout.of(renderTarget),
      state: state,
    );
    expect(preparedPipeline.pipeline, same(pipeline));
    expect(gpu.gpuContext.preparedPipelineCount, prepared + 1);

    await preparedPipeline.ready;
    expect(preparedPipeline.status, gpu.PipelineStatus.ready);
    expect(preparedPipeline.isReady, isTrue);
    expect(preparedPipeline.error, isNull);
    expect(gpu.gpuContext.builtPipelineCount, built + 1);
    // Awaiting a pipeline that is already built completes too.
    await preparedPipeline.ready;

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.RenderPass renderPass = commandBuffer.createRenderPass(renderTarget);
    renderPass.bindPipeline(pipeline);
    applyPipelineState(renderPass, state);
    expect(renderPass.isBoundPipelineReady, isTrue);
    drawViewportTriangle(renderPass, pipeline);
    await submitAndWait(commandBuffer);

    // The draw found the pipeline that was prepared, and did not build one.
    expect(gpu.gpuContext.drawCompiledPipelineCount, compiledAtDraw);
    expect(gpu.gpuContext.preparedPipelineCount, prepared + 1);
    final ByteData bytes = await readTextureBytes(texture);
    expect(pixelAt(bytes, texture, 50, 50), kLimePixel);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.draw builds a pipeline that was not prepared', () async {
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
    );
    final gpu.RenderTarget renderTarget = createPreparationTarget(texture);
    final gpu.RenderPipelineState state = preparationState(0xA2);
    final int prepared = gpu.gpuContext.preparedPipelineCount;
    final int compiledAtDraw = gpu.gpuContext.drawCompiledPipelineCount;

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.RenderPass renderPass = commandBuffer.createRenderPass(renderTarget);
    renderPass.bindPipeline(pipeline);
    applyPipelineState(renderPass, state);
    drawViewportTriangle(renderPass, pipeline);
    await submitAndWait(commandBuffer);

    expect(gpu.gpuContext.drawCompiledPipelineCount, compiledAtDraw + 1);
    final ByteData bytes = await readTextureBytes(texture);
    expect(pixelAt(bytes, texture, 50, 50), kLimePixel);

    // Preparing what a draw already built has nothing left to build.
    final gpu.PreparedPipeline preparedPipeline = gpu.gpuContext.prepareRenderPipeline(
      pipeline,
      target: gpu.RenderTargetLayout.of(renderTarget),
      state: state,
    );
    expect(preparedPipeline.status, gpu.PipelineStatus.ready);
    expect(gpu.gpuContext.preparedPipelineCount, prepared);
    await preparedPipeline.ready;
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.prepareRenderPipeline shares one build between equal keys', () async {
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
    );
    final target = gpu.RenderTargetLayout.of(createPreparationTarget(texture));
    final int prepared = gpu.gpuContext.preparedPipelineCount;

    final gpu.PreparedPipeline first = gpu.gpuContext.prepareRenderPipeline(
      pipeline,
      target: target,
      state: preparationState(0xA3),
    );
    // Equal values, not the same objects.
    final gpu.PreparedPipeline second = gpu.gpuContext.prepareRenderPipeline(
      pipeline,
      target: gpu.RenderTargetLayout(
        colorFormats: <gpu.PixelFormat>[texture.format],
        depthStencilFormat: gpu.gpuContext.defaultDepthStencilFormat,
      ),
      state: preparationState(0xA3),
    );
    expect(gpu.gpuContext.preparedPipelineCount, prepared + 1);

    final gpu.PreparedPipeline other = gpu.gpuContext.prepareRenderPipeline(
      pipeline,
      target: target,
      state: preparationState(0xA4),
    );
    expect(gpu.gpuContext.preparedPipelineCount, prepared + 2);

    await Future.wait(<Future<void>>[first.ready, second.ready, other.ready]);
    expect(first.isReady, isTrue);
    expect(second.isReady, isTrue);
    expect(other.isReady, isTrue);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderPass.isBoundPipelineReady starts the build and reports it', () async {
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
    );
    final gpu.RenderTarget renderTarget = createPreparationTarget(texture);
    final int prepared = gpu.gpuContext.preparedPipelineCount;
    final int compiledAtDraw = gpu.gpuContext.drawCompiledPipelineCount;

    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.RenderPass renderPass = commandBuffer.createRenderPass(renderTarget);
    // Nothing is bound yet, so there is nothing to build.
    expect(renderPass.isBoundPipelineReady, isFalse);
    expect(gpu.gpuContext.preparedPipelineCount, prepared);

    renderPass.bindPipeline(pipeline);
    // Every setter that is part of the pipeline, so that the state the pass
    // reports is checked against the state it draws with.
    renderPass.setColorBlendEnable(true);
    renderPass.setColorBlendEquation(
      gpu.ColorBlendEquation(sourceAlphaBlendFactor: gpu.BlendFactor.sourceAlpha),
    );
    renderPass.setDepthWriteEnable(true);
    renderPass.setDepthCompareOperation(gpu.CompareFunction.lessEqual);
    renderPass.setStencilConfig(gpu.StencilConfig(readMask: 0xA5));
    renderPass.setStencilConfig(
      gpu.StencilConfig(writeMask: 0xA5, depthFailureOperation: gpu.StencilOperation.invert),
      targetFace: gpu.StencilFace.back,
    );
    renderPass.setCullMode(gpu.CullMode.backFace);
    renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
    renderPass.setPrimitiveType(gpu.PrimitiveType.triangleStrip);
    renderPass.setPolygonMode(gpu.PolygonMode.fill);

    expect(renderPass.isBoundPipelineReady, isFalse);
    expect(gpu.gpuContext.preparedPipelineCount, prepared + 1);

    final gpu.RenderPipelineState state = renderPass.pipelineState;
    expect(state.colorBlend, hasLength(1));
    expect(state.colorBlend[0].enabled, isTrue);
    expect(state.colorBlend[0].equation!.sourceAlphaBlendFactor, gpu.BlendFactor.sourceAlpha);
    expect(state.depthWriteEnable, isTrue);
    expect(state.depthCompareOperation, gpu.CompareFunction.lessEqual);
    expect(state.stencilFront!.readMask, 0xA5);
    expect(state.stencilBack!.writeMask, 0xA5);
    expect(state.stencilBack!.depthFailureOperation, gpu.StencilOperation.invert);
    expect(state.cullMode, gpu.CullMode.backFace);
    expect(state.windingOrder, gpu.WindingOrder.counterClockwise);
    expect(state.primitiveType, gpu.PrimitiveType.triangleStrip);
    expect(state.polygonMode, gpu.PolygonMode.fill);

    // The state the pass reports names the pipeline the pass is waiting for,
    // so preparing it starts nothing new.
    final gpu.PreparedPipeline preparedPipeline = gpu.gpuContext.prepareRenderPipeline(
      pipeline,
      target: gpu.RenderTargetLayout.of(renderTarget),
      state: state,
    );
    expect(gpu.gpuContext.preparedPipelineCount, prepared + 1);
    await preparedPipeline.ready;
    expect(renderPass.isBoundPipelineReady, isTrue);

    // Other state is another pipeline.
    renderPass.setCullMode(gpu.CullMode.frontFace);
    expect(renderPass.isBoundPipelineReady, isFalse);
    expect(gpu.gpuContext.preparedPipelineCount, prepared + 2);
    renderPass.setCullMode(gpu.CullMode.backFace);
    expect(renderPass.isBoundPipelineReady, isTrue);

    // A counter clockwise triangle that covers the viewport.
    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    renderPass.bindVertexBuffer(transients.emplace(float32(<double>[-1, -1, -1, 3, 3, -1])));
    renderPass.bindUniform(
      pipeline.vertexShader.getUniformSlot('VertInfo'),
      transients.emplace(unlitUBO(Matrix4.identity(), Colors.lime)),
    );
    renderPass.draw(3);
    await submitAndWait(commandBuffer);
    expect(gpu.gpuContext.drawCompiledPipelineCount, compiledAtDraw);

    expect(() => renderPass.isBoundPipelineReady, throwsPassEndedBy('CommandBuffer.submit()'));
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.prepareRenderPipeline matches a multisampled pass', () async {
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final RenderPassState state = createSimpleRenderPassWithMSAA();
    final gpu.RenderPass renderPass = state.renderPass;
    renderPass.bindPipeline(pipeline);
    renderPass.setStencilConfig(gpu.StencilConfig(readMask: 0xA6));
    final int compiledAtDraw = gpu.gpuContext.drawCompiledPipelineCount;

    // Without offscreen MSAA the pass draws into the resolve texture, and four
    // samples still name the pipeline it uses.
    final gpu.PreparedPipeline preparedPipeline = gpu.gpuContext.prepareRenderPipeline(
      pipeline,
      target: gpu.RenderTargetLayout(
        colorFormats: <gpu.PixelFormat>[gpu.gpuContext.defaultColorFormat],
        depthStencilFormat: gpu.gpuContext.defaultDepthStencilFormat,
        sampleCount: 4,
      ),
      state: renderPass.pipelineState,
    );
    await preparedPipeline.ready;
    expect(renderPass.isBoundPipelineReady, isTrue);

    drawViewportTriangle(renderPass, pipeline);
    await submitAndWait(state.commandBuffer);
    expect(gpu.gpuContext.drawCompiledPipelineCount, compiledAtDraw);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('PreparedPipeline reports a pipeline the backend cannot build', () async {
    final gpu.ShaderLibrary library = (await gpu.ShaderLibrary.fromAsset('test.shaderbundle'))!;
    // The fragment shader reads an input that the vertex shader does not
    // write. Vulkan drivers are free to build such a pipeline anyway.
    final gpu.RenderPipeline pipeline = gpu.gpuContext.createRenderPipeline(
      library['UnlitVertex']!,
      library['TextureFragment']!,
    );
    final gpu.Texture texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
    );
    final gpu.RenderTarget renderTarget = createPreparationTarget(texture);
    final gpu.RenderPipelineState state = preparationState(0xA7);
    final int failed = gpu.gpuContext.failedPipelineCount;

    final gpu.PreparedPipeline preparedPipeline = gpu.gpuContext.prepareRenderPipeline(
      pipeline,
      target: gpu.RenderTargetLayout.of(renderTarget),
      state: state,
    );
    Object? error;
    try {
      await preparedPipeline.ready;
    } catch (e) {
      error = e;
    }

    if (impellerBackend != 'vulkan') {
      expect(preparedPipeline.status, gpu.PipelineStatus.failed);
    }
    if (preparedPipeline.status == gpu.PipelineStatus.ready) {
      expect(error, isNull);
      expect(preparedPipeline.error, isNull);
      return;
    }

    expect(preparedPipeline.status, gpu.PipelineStatus.failed);
    expect(preparedPipeline.isReady, isFalse);
    expect(preparedPipeline.error, contains('flutter_gpu_texture_fragment_main'));
    expect(error, isA<Exception>());
    expect(error.toString(), contains('Failed to build the render pipeline'));
    expect(gpu.gpuContext.failedPipelineCount, failed + 1);
    // Asking again after the failure reports it again.
    await expectLater(preparedPipeline.ready, throwsA(isA<Exception>()));

    // The failure is known before any draw, so the draw is refused when it is
    // recorded, instead of being dropped when the pass is encoded.
    final gpu.CommandBuffer commandBuffer = gpu.gpuContext.createCommandBuffer();
    final gpu.RenderPass renderPass = commandBuffer.createRenderPass(renderTarget);
    renderPass.bindPipeline(pipeline);
    applyPipelineState(renderPass, state);
    expect(renderPass.isBoundPipelineReady, isFalse);
    final gpu.HostBuffer transients = gpu.gpuContext.createHostBuffer();
    renderPass.bindVertexBuffer(transients.emplace(float32(<double>[-1, -1, 3, -1, -1, 3])));
    expect(
      () => renderPass.draw(3),
      throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'message',
          contains('Failed to append draw'),
        ),
      ),
    );
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('GpuContext.prepareRenderPipeline rejects a malformed target layout', () async {
    final gpu.RenderPipeline pipeline = await createUnlitRenderPipeline();
    final int prepared = gpu.gpuContext.preparedPipelineCount;

    Matcher throwsArgumentErrorWith(String message) {
      return throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.toString(),
          'message',
          contains(message),
        ),
      );
    }

    expect(
      () => gpu.gpuContext.prepareRenderPipeline(
        pipeline,
        target: const gpu.RenderTargetLayout(
          colorFormats: <gpu.PixelFormat>[gpu.PixelFormat.r8g8b8a8UNormInt],
          sampleCount: 2,
        ),
      ),
      throwsArgumentErrorWith('sampleCount must be 1 or 4'),
    );
    expect(
      () => gpu.gpuContext.prepareRenderPipeline(
        pipeline,
        target: const gpu.RenderTargetLayout(
          colorFormats: <gpu.PixelFormat>[gpu.PixelFormat.unknown],
        ),
      ),
      throwsArgumentErrorWith('colorFormats[0]'),
    );
    expect(
      () => gpu.gpuContext.prepareRenderPipeline(
        pipeline,
        target: gpu.RenderTargetLayout(
          colorFormats: List<gpu.PixelFormat>.filled(9, gpu.PixelFormat.r8g8b8a8UNormInt),
        ),
      ),
      throwsArgumentErrorWith('at most 8'),
    );
    expect(
      () => gpu.gpuContext.prepareRenderPipeline(
        pipeline,
        target: const gpu.RenderTargetLayout(
          colorFormats: <gpu.PixelFormat>[gpu.PixelFormat.r8g8b8a8UNormInt],
        ),
        state: gpu.RenderPipelineState(stencilBack: gpu.StencilConfig(readMask: -1)),
      ),
      throwsArgumentErrorWith('stencil read mask'),
    );
    expect(gpu.gpuContext.preparedPipelineCount, prepared);
  }, skip: !(impellerEnabled && flutterGpuEnabled));

  test('RenderTargetLayout.of describes the attachments of a target', () async {
    final gpu.Texture color = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      100,
      100,
      format: gpu.PixelFormat.r16g16b16a16Float,
    );
    final gpu.Texture depthStencil = gpu.gpuContext.createTexture(
      gpu.StorageMode.deviceTransient,
      100,
      100,
      format: gpu.gpuContext.defaultDepthStencilFormat,
    );

    var layout = gpu.RenderTargetLayout.of(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: color),
        depthStencilAttachment: gpu.DepthStencilAttachment(texture: depthStencil),
      ),
    );
    expect(layout.colorFormats, <gpu.PixelFormat>[gpu.PixelFormat.r16g16b16a16Float]);
    expect(layout.depthStencilFormat, gpu.gpuContext.defaultDepthStencilFormat);
    expect(layout.sampleCount, 1);

    layout = gpu.RenderTargetLayout.of(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: color)),
    );
    expect(layout.depthStencilFormat, isNull);
  }, skip: !(impellerEnabled && flutterGpuEnabled));
}
