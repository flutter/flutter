// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

part of flutter_gpu;

/// The attachments a pipeline draws into, which a [RenderPass] fixes for every
/// pipeline drawn in it.
///
/// A backend pipeline is built for one layout, so
/// [GpuContext.prepareRenderPipeline] needs the layout of the pass that will
/// draw with the pipeline.
final class RenderTargetLayout {
  /// Describes a target with one color attachment per entry of
  /// [colorFormats].
  const RenderTargetLayout({
    required this.colorFormats,
    this.depthStencilFormat,
    this.sampleCount = 1,
  });

  /// The layout of [target], for preparing the pipelines that a pass created
  /// with [CommandBuffer.createRenderPass] for it will draw.
  factory RenderTargetLayout.of(RenderTarget target) {
    final List<ColorAttachment> colors = target.colorAttachments;
    return RenderTargetLayout(
      colorFormats: <PixelFormat>[
        for (final ColorAttachment color in colors) color.texture.format,
      ],
      depthStencilFormat: target.depthStencilAttachment?.texture.format,
      sampleCount: colors.isEmpty ? 1 : colors.first.texture.sampleCount,
    );
  }

  /// The format of each color attachment, in attachment order.
  final List<PixelFormat> colorFormats;

  /// The format of the depth-stencil attachment, or null if there is none.
  final PixelFormat? depthStencilFormat;

  /// The sample count of the color attachments, 1 or 4.
  ///
  /// Where [GpuContext.doesSupportOffscreenMSAA] is false a pass draws
  /// straight into the resolve texture, and a count of 4 here means 1.
  final int sampleCount;
}

/// How one color attachment blends, mirroring
/// [RenderPass.setColorBlendEnable] and [RenderPass.setColorBlendEquation].
final class ColorBlendState {
  /// Describes an attachment that does not blend unless [enabled] is true.
  const ColorBlendState({this.enabled = false, this.equation});

  /// Whether the attachment blends.
  final bool enabled;

  /// The blend equation, which is part of the pipeline even while [enabled]
  /// is false.
  ///
  /// Null stands for the equation of a pass that never calls
  /// [RenderPass.setColorBlendEquation] for the attachment, which adds the
  /// source scaled by [BlendFactor.sourceAlpha] to the destination scaled by
  /// [BlendFactor.oneMinusSourceAlpha], for color and for alpha.
  final ColorBlendEquation? equation;
}

/// The fixed-function state that is built into a backend pipeline, mirroring
/// the [RenderPass] setters of the same names.
///
/// The defaults are the state of a pass that calls none of those setters. The
/// viewport, the scissor and the stencil reference are not part of a pipeline.
final class RenderPipelineState {
  /// Describes the state of a pass that calls only the setters given here.
  const RenderPipelineState({
    this.colorBlend = const <ColorBlendState>[],
    this.depthWriteEnable = false,
    this.depthCompareOperation = CompareFunction.always,
    this.stencilFront,
    this.stencilBack,
    this.cullMode = CullMode.none,
    this.windingOrder = WindingOrder.clockwise,
    this.primitiveType = PrimitiveType.triangle,
    this.polygonMode = PolygonMode.fill,
  });

  /// The blend state of each color attachment, in attachment order.
  /// Attachments past the end of the list do not blend.
  final List<ColorBlendState> colorBlend;

  /// See [RenderPass.setDepthWriteEnable].
  final bool depthWriteEnable;

  /// See [RenderPass.setDepthCompareOperation].
  final CompareFunction depthCompareOperation;

  /// The stencil configuration of front faces, or null for the one a pass
  /// starts with. See [RenderPass.setStencilConfig].
  final StencilConfig? stencilFront;

  /// The stencil configuration of back faces, or null for the one a pass
  /// starts with. See [RenderPass.setStencilConfig].
  final StencilConfig? stencilBack;

  /// See [RenderPass.setCullMode].
  final CullMode cullMode;

  /// See [RenderPass.setWindingOrder].
  final WindingOrder windingOrder;

  /// See [RenderPass.setPrimitiveType].
  final PrimitiveType primitiveType;

  /// See [RenderPass.setPolygonMode].
  final PolygonMode polygonMode;
}

/// Where the build of a backend pipeline stands.
// Note: When modifying this enum, also update
//       `PipelinePreparation::Status` in `gpu/pipeline_preparation.h`.
enum PipelineStatus {
  /// The pipeline is still building. A draw that needs it waits for it.
  pending,

  /// The pipeline is built. A draw that uses it compiles nothing.
  ready,

  /// The backend could not build the pipeline. Draws that need it throw.
  failed,
}

/// A backend pipeline that is building, or was built, ahead of the draws that
/// use it. Created by [GpuContext.prepareRenderPipeline].
///
/// The handle does not own the pipeline. Dropping it neither cancels the build
/// nor discards its result.
///
/// A hot reload of the pipeline's shaders discards what was built from the
/// old code without changing handles created before it, so prepare again
/// after one.
final class PreparedPipeline extends NativeFieldWrapperClass1 {
  PreparedPipeline._(
    GpuContext gpuContext,
    this.pipeline,
    RenderTargetLayout target,
    RenderPipelineState state,
  ) {
    final String? error = _initialize(
      gpuContext,
      pipeline,
      _packPipelineState(target, state),
      _onComplete,
    );
    if (error != null) {
      throw ArgumentError(error);
    }
  }

  /// The pipeline this was prepared from.
  final RenderPipeline pipeline;

  Completer<void>? _completer;

  /// Where the build stands. Reading it never waits.
  PipelineStatus get status => PipelineStatus.values[_getStatus()];

  /// Whether the pipeline is built, so that a draw using it compiles nothing.
  /// Reading it never waits.
  bool get isReady => status == PipelineStatus.ready;

  /// Why the build failed, or null unless [status] is
  /// [PipelineStatus.failed].
  String? get error => _getError();

  /// Completes when the pipeline is built, or with an error if the backend
  /// could not build it.
  Future<void> get ready {
    final Completer<void> completer = _completer ??= Completer<void>();
    _settle();
    return completer.future;
  }

  void _onComplete() {
    _settle();
  }

  // Only a `ready` that someone asked for can complete with an error, so a
  // failed build that nobody awaits is not an unhandled one.
  void _settle() {
    final Completer<void>? completer = _completer;
    if (completer == null || completer.isCompleted) {
      return;
    }
    switch (status) {
      case PipelineStatus.pending:
        break;
      case PipelineStatus.ready:
        completer.complete();
      case PipelineStatus.failed:
        completer.completeError(
          Exception(error ?? 'Failed to build the render pipeline'),
        );
    }
  }

  static const int _kMaxColorAttachments = 8;

  /// Packs the pipeline key into the ints the C++ side expects, which
  /// `UnpackPipelineState` in `gpu/prepared_pipeline.h` documents.
  static ByteData _packPipelineState(
    RenderTargetLayout target,
    RenderPipelineState state,
  ) {
    final int colorCount = target.colorFormats.length;
    if (colorCount > _kMaxColorAttachments) {
      throw ArgumentError(
        'RenderTargetLayout.colorFormats must hold at most '
        '$_kMaxColorAttachments formats (got $colorCount).',
      );
    }
    const int headerInts = 21;
    const int colorInts = 9;
    final Int32List packed = Int32List(headerInts + colorCount * colorInts);
    packed[0] = target.sampleCount;
    packed[1] = (target.depthStencilFormat ?? PixelFormat.unknown).index;
    packed[2] = colorCount;
    packed[3] = state.cullMode.index;
    packed[4] = state.windingOrder.index;
    packed[5] = state.primitiveType.index;
    packed[6] = state.polygonMode.index;
    packed[7] = state.depthWriteEnable ? 1 : 0;
    packed[8] = state.depthCompareOperation.index;
    _packStencil(packed, 9, state.stencilFront);
    _packStencil(packed, 15, state.stencilBack);
    for (int i = 0; i < colorCount; i++) {
      final int base = headerInts + i * colorInts;
      packed[base] = target.colorFormats[i].index;
      if (i >= state.colorBlend.length) {
        continue;
      }
      final ColorBlendState blend = state.colorBlend[i];
      packed[base + 1] = blend.enabled ? 1 : 0;
      final ColorBlendEquation? equation = blend.equation;
      if (equation == null) {
        continue;
      }
      packed[base + 2] = 1;
      packed[base + 3] = equation.colorBlendOperation.index;
      packed[base + 4] = equation.sourceColorBlendFactor.index;
      packed[base + 5] = equation.destinationColorBlendFactor.index;
      packed[base + 6] = equation.alphaBlendOperation.index;
      packed[base + 7] = equation.sourceAlphaBlendFactor.index;
      packed[base + 8] = equation.destinationAlphaBlendFactor.index;
    }
    return packed.buffer.asByteData();
  }

  static void _packStencil(Int32List packed, int base, StencilConfig? config) {
    final StencilConfig stencil = config ?? StencilConfig();
    if (stencil.readMask < 0 || stencil.readMask > 0xFFFFFFFF) {
      throw ArgumentError(
        'The stencil read mask must be in the range [0, 2^32 - 1]',
      );
    }
    if (stencil.writeMask < 0 || stencil.writeMask > 0xFFFFFFFF) {
      throw ArgumentError(
        'The stencil write mask must be in the range [0, 2^32 - 1]',
      );
    }
    packed[base] = stencil.compareFunction.index;
    packed[base + 1] = stencil.stencilFailureOperation.index;
    packed[base + 2] = stencil.depthFailureOperation.index;
    packed[base + 3] = stencil.depthStencilPassOperation.index;
    packed[base + 4] = stencil.readMask;
    packed[base + 5] = stencil.writeMask;
  }

  /// Wrap with native counterpart.
  @Native<
    Handle Function(Handle, Pointer<Void>, Pointer<Void>, Handle, Handle)
  >(symbol: 'InternalFlutterGpu_PreparedPipeline_Initialize')
  external String? _initialize(
    GpuContext gpuContext,
    RenderPipeline pipeline,
    ByteData packedState,
    void Function() onComplete,
  );

  @Native<Int Function(Pointer<Void>)>(
    symbol: 'InternalFlutterGpu_PreparedPipeline_GetStatus',
    isLeaf: true,
  )
  external int _getStatus();

  @Native<Handle Function(Pointer<Void>)>(
    symbol: 'InternalFlutterGpu_PreparedPipeline_GetError',
  )
  external String? _getError();
}
