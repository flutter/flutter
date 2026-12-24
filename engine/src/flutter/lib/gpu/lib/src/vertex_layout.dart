// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of flutter_gpu;

/// The format of a single vertex attribute as it is stored in a vertex buffer.
///
/// Each value names a scalar type, a bit width, and a component count.
///
/// * `float` formats store floats and feed float shader inputs.
/// * `unorm` and `snorm` formats store integers that the GPU converts to
///   floats as it reads them, mapping the full integer range onto 0 to 1
///   (`unorm`) or -1 to 1 (`snorm`). They also feed float shader inputs.
/// * `uint` and `sint` formats store integers that reach the shader unchanged.
///   They feed integer shader inputs of the same signedness (`uvec4`, `ivec2`,
///   and so on). The GPU widens narrow integers to 32 bits as it reads them.
///
/// The component count may differ from the shader input's. Components the
/// buffer does not supply read as `(0, 0, 0, 1)`, and extra ones are ignored.
///
/// Not every device supports every format. [GpuContext.supportsVertexFormat]
/// is the check, and [GpuContext.createRenderPipeline] throws when a layout
/// uses a format the device lacks. The `float32` formats and the 1, 2 and 4
/// component `unorm` and `snorm` formats work everywhere. On OpenGL ES,
///
/// * `uint` and `sint` formats need OpenGL ES 3.0, and shaders built as GLSL
///   ES 3.00, since earlier versions have no integer vertex inputs,
/// * `float16` formats need OpenGL ES 3.0 or `OES_vertex_half_float`,
/// * [unorm10_10_10_2] needs OpenGL ES 3.0,
/// * [unorm8x4Bgra] is never available.
///
/// On any backend a device may lack the 3 component form of an 8 or 16-bit
/// format, or widen it to 4 components with a copy on each upload, so prefer
/// the 4 component form.
// TODO(https://github.com/flutter/flutter/issues/186309): Add the 64-bit float
// formats once Impeller has them.
enum VertexFormat {
  /// One 32-bit float (4 bytes).
  float32(bytesPerElement: 4, componentCount: 1),

  /// Two 32-bit floats (8 bytes).
  float32x2(bytesPerElement: 8, componentCount: 2),

  /// Three 32-bit floats (12 bytes).
  float32x3(bytesPerElement: 12, componentCount: 3),

  /// Four 32-bit floats (16 bytes).
  float32x4(bytesPerElement: 16, componentCount: 4),

  /// One 32-bit unsigned integer (4 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint32(bytesPerElement: 4, componentCount: 1),

  /// Two 32-bit unsigned integers (8 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint32x2(bytesPerElement: 8, componentCount: 2),

  /// Three 32-bit unsigned integers (12 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint32x3(bytesPerElement: 12, componentCount: 3),

  /// Four 32-bit unsigned integers (16 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint32x4(bytesPerElement: 16, componentCount: 4),

  /// One 32-bit signed integer (4 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint32(bytesPerElement: 4, componentCount: 1),

  /// Two 32-bit signed integers (8 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint32x2(bytesPerElement: 8, componentCount: 2),

  /// Three 32-bit signed integers (12 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint32x3(bytesPerElement: 12, componentCount: 3),

  /// Four 32-bit signed integers (16 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint32x4(bytesPerElement: 16, componentCount: 4),

  /// One 16-bit float (2 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  float16(bytesPerElement: 2, componentCount: 1),

  /// Two 16-bit floats (4 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  float16x2(bytesPerElement: 4, componentCount: 2),

  /// Three 16-bit floats (6 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  float16x3(bytesPerElement: 6, componentCount: 3),

  /// Four 16-bit floats (8 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  float16x4(bytesPerElement: 8, componentCount: 4),

  /// One 8-bit unsigned integer (1 byte).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint8(bytesPerElement: 1, componentCount: 1),

  /// Two 8-bit unsigned integers (2 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint8x2(bytesPerElement: 2, componentCount: 2),

  /// Three 8-bit unsigned integers (3 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  uint8x3(bytesPerElement: 3, componentCount: 3),

  /// Four 8-bit unsigned integers (4 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint8x4(bytesPerElement: 4, componentCount: 4),

  /// One 8-bit signed integer (1 byte).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint8(bytesPerElement: 1, componentCount: 1),

  /// Two 8-bit signed integers (2 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint8x2(bytesPerElement: 2, componentCount: 2),

  /// Three 8-bit signed integers (3 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  sint8x3(bytesPerElement: 3, componentCount: 3),

  /// Four 8-bit signed integers (4 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint8x4(bytesPerElement: 4, componentCount: 4),

  /// One 8-bit unsigned normalized integer (1 byte).
  unorm8(bytesPerElement: 1, componentCount: 1),

  /// Two 8-bit unsigned normalized integers (2 bytes).
  unorm8x2(bytesPerElement: 2, componentCount: 2),

  /// Three 8-bit unsigned normalized integers (3 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  unorm8x3(bytesPerElement: 3, componentCount: 3),

  /// Four 8-bit unsigned normalized integers (4 bytes).
  unorm8x4(bytesPerElement: 4, componentCount: 4),

  /// One 8-bit signed normalized integer (1 byte).
  snorm8(bytesPerElement: 1, componentCount: 1),

  /// Two 8-bit signed normalized integers (2 bytes).
  snorm8x2(bytesPerElement: 2, componentCount: 2),

  /// Three 8-bit signed normalized integers (3 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  snorm8x3(bytesPerElement: 3, componentCount: 3),

  /// Four 8-bit signed normalized integers (4 bytes).
  snorm8x4(bytesPerElement: 4, componentCount: 4),

  /// Four 8-bit unsigned normalized integers stored in blue, green, red, alpha
  /// order (4 bytes). The shader reads them as red, green, blue, alpha.
  ///
  /// This is the byte order of a 32-bit ARGB color value, such as
  /// `Color.toARGB32()` from `dart:ui`, written to a little-endian buffer.
  ///
  /// OpenGL ES does not support this and Vulkan may not, check
  /// [GpuContext.supportsVertexFormat].
  unorm8x4Bgra(bytesPerElement: 4, componentCount: 4),

  /// One 16-bit unsigned integer (2 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint16(bytesPerElement: 2, componentCount: 1),

  /// Two 16-bit unsigned integers (4 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint16x2(bytesPerElement: 4, componentCount: 2),

  /// Three 16-bit unsigned integers (6 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  uint16x3(bytesPerElement: 6, componentCount: 3),

  /// Four 16-bit unsigned integers (8 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  uint16x4(bytesPerElement: 8, componentCount: 4),

  /// One 16-bit signed integer (2 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint16(bytesPerElement: 2, componentCount: 1),

  /// Two 16-bit signed integers (4 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint16x2(bytesPerElement: 4, componentCount: 2),

  /// Three 16-bit signed integers (6 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  sint16x3(bytesPerElement: 6, componentCount: 3),

  /// Four 16-bit signed integers (8 bytes).
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  sint16x4(bytesPerElement: 8, componentCount: 4),

  /// One 16-bit unsigned normalized integer (2 bytes).
  unorm16(bytesPerElement: 2, componentCount: 1),

  /// Two 16-bit unsigned normalized integers (4 bytes).
  unorm16x2(bytesPerElement: 4, componentCount: 2),

  /// Three 16-bit unsigned normalized integers (6 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  unorm16x3(bytesPerElement: 6, componentCount: 3),

  /// Four 16-bit unsigned normalized integers (8 bytes).
  unorm16x4(bytesPerElement: 8, componentCount: 4),

  /// One 16-bit signed normalized integer (2 bytes).
  snorm16(bytesPerElement: 2, componentCount: 1),

  /// Two 16-bit signed normalized integers (4 bytes).
  snorm16x2(bytesPerElement: 4, componentCount: 2),

  /// Three 16-bit signed normalized integers (6 bytes).
  ///
  /// Some devices do not support this, check
  /// [GpuContext.supportsVertexFormat].
  snorm16x3(bytesPerElement: 6, componentCount: 3),

  /// Four 16-bit signed normalized integers (8 bytes).
  snorm16x4(bytesPerElement: 8, componentCount: 4),

  /// Four unsigned normalized integers packed into one 32-bit word (4 bytes).
  /// The first three components take 10 bits each, starting from the lowest
  /// bit, and the fourth takes the highest 2 bits.
  ///
  /// Compact storage for normals and tangents.
  ///
  /// OpenGL ES may not support this, check [GpuContext.supportsVertexFormat].
  unorm10_10_10_2(bytesPerElement: 4, componentCount: 4);

  const VertexFormat({
    required this.bytesPerElement,
    required this.componentCount,
  });

  /// Total size in bytes of a single attribute element of this format.
  final int bytesPerElement;

  /// Number of scalar components in a single attribute element.
  final int componentCount;
}

/// Controls how a [VertexBuffer] advances through its elements while drawing.
///
/// The step mode is a property of the buffer slot, not of an individual
/// attribute. All attributes in the same [VertexBuffer] advance together.
enum VertexStepMode {
  /// Advance to the next buffer element for each vertex.
  ///
  /// This is the default mode and is appropriate for ordinary mesh data such
  /// as positions, normals, texture coordinates, and vertex colors. During an
  /// instanced draw, a vertex-rate buffer supplies the same sequence of vertex
  /// elements to every instance.
  vertex,

  /// Advance to the next buffer element for each instance.
  ///
  /// Use this for per-instance data such as an object offset, transform, or
  /// tint color. During a draw with `instanceCount: n`, the first instance
  /// reads element 0 from this buffer, the second instance reads element 1,
  /// and so on.
  instance,
}

/// Describes a single vertex attribute: which shader input it feeds (by name),
/// its byte offset within the owning vertex buffer's element, and its format.
///
/// The [name] must exactly match an `in` (or equivalent stage input)
/// declaration in the bound vertex shader. Looking the attribute up by name
/// (rather than by raw location index) keeps Dart-side layouts robust to
/// shader source edits, mirroring how uniform bindings are resolved by name
/// via `Shader.getUniformSlot`.
///
/// Two attributes within the same [VertexBuffer] must not occupy overlapping
/// byte ranges (i.e. `[offsetInBytes, offsetInBytes + format.bytesPerElement)`
/// ranges must be disjoint across the buffer's attributes).
final class VertexAttribute {
  /// Creates a vertex attribute description bound to the shader-side input
  /// named [name], reading its data in the given [format] starting at byte
  /// [offsetInBytes] into each element of the owning vertex buffer.
  const VertexAttribute({
    required this.name,
    required this.format,
    this.offsetInBytes = 0,
  });

  /// Name of the shader-side input this attribute feeds (e.g. `position`).
  final String name;

  /// Format of each attribute element.
  final VertexFormat format;

  /// Byte offset of this attribute from the start of each element in the
  /// owning vertex buffer. Must satisfy
  /// `offsetInBytes + format.bytesPerElement <= VertexBuffer.strideInBytes`.
  ///
  /// Defaults to 0, which is the common case for a structure-of-arrays
  /// layout where each buffer holds exactly one attribute.
  final int offsetInBytes;
}

/// Describes one vertex buffer slot: its per-element stride, step mode, and
/// the attributes that are read from it.
///
/// A buffer's position in [VertexLayout.buffers] determines the binding
/// slot it is bound to via [RenderPass.bindVertexBuffer]; the first buffer
/// is slot 0, the second is slot 1, and so on. Sparse binding slots are
/// not currently supported.
///
/// The [stepMode] determines whether the buffer advances once per vertex or
/// once per instance. Keep the default [VertexStepMode.vertex] for mesh data
/// that describes the geometry being repeated. Use [VertexStepMode.instance]
/// for data that changes from one instance to the next when calling
/// [RenderPass.draw] or [RenderPass.drawIndexed] with an `instanceCount`
/// greater than 1.
// TODO(https://github.com/flutter/flutter/issues/186307): Add support for
// instance step rates greater than one.
// TODO(https://github.com/flutter/flutter/issues/186308): Allow sparse
// vertex buffer binding slots.
final class VertexBuffer {
  /// Creates a vertex buffer slot description with the given per-element
  /// [strideInBytes] and the list of [attributes] that the vertex shader
  /// reads from this buffer.
  const VertexBuffer({
    required this.strideInBytes,
    required this.attributes,
    this.stepMode = VertexStepMode.vertex,
  });

  /// Byte distance from the start of one element to the start of the next
  /// element in this vertex buffer (not the gap between an element's end and
  /// the next element's start). Equivalent to the size of a single vertex
  /// element plus any trailing padding before the next element begins. For a
  /// tightly packed structure-of-arrays buffer carrying a single attribute,
  /// this is the same as `attributes[0].format.bytesPerElement`.
  final int strideInBytes;

  /// Attributes read from this vertex buffer by the vertex shader.
  final List<VertexAttribute> attributes;

  /// How this vertex buffer advances while drawing.
  ///
  /// Defaults to [VertexStepMode.vertex]. Set this to
  /// [VertexStepMode.instance] when the buffer contains one element per
  /// instance rather than one element per vertex.
  final VertexStepMode stepMode;
}

/// A complete vertex input layout: zero or more vertex buffer slots and the
/// attributes that read from each one.
///
/// Pass an instance of this class to `GpuContext.createRenderPipeline` to
/// override the default interleaved layout that the shader bundle declares
/// (e.g. to bind position and color attributes from separate buffers, or to
/// consume a structure-of-arrays mesh without converting to interleaved
/// form on the CPU).
final class VertexLayout {
  /// Creates a vertex input layout that reads from the given [buffers].
  const VertexLayout({required this.buffers});

  /// Vertex buffer slots this layout uses. Each buffer's position in this
  /// list determines the binding slot it must be bound to via
  /// [RenderPass.bindVertexBuffer] before drawing.
  final List<VertexBuffer> buffers;
}
