// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// ignore_for_file: public_member_api_docs

part of flutter_gpu;

base class ColorAttachment {
  ColorAttachment({
    this.loadAction = LoadAction.clear,
    this.storeAction = StoreAction.store,
    vm.Vector4? clearValue = null,
    required this.texture,
    this.resolveTexture = null,
    this.mipLevel = 0,
    this.slice = 0,
  }) : clearValue = clearValue ?? vm.Vector4.zero();

  LoadAction loadAction;
  StoreAction storeAction;
  vm.Vector4 clearValue;

  Texture texture;
  Texture? resolveTexture;

  /// The mip level of [texture] to render into. Must be in the range
  /// `[0, texture.mipLevelCount)`.
  ///
  /// Rendering into a non-zero mip level is supported on Metal and Vulkan but
  /// not currently on the GLES backend. See
  /// [GpuContext.doesSupportFramebufferRenderMipmap].
  int mipLevel;

  /// The slice of [texture] to render into. For cubemap textures this selects
  /// the face in the order `+X, -X, +Y, -Y, +Z, -Z`; for 2D array textures it
  /// selects the layer. Must be in the range `[0, texture.sliceCount)`
  /// (always 0 for other texture types).
  int slice;

  void _validate() {
    if (resolveTexture != null) {
      if (resolveTexture!.format != texture.format) {
        throw Exception(
          "ColorAttachment MSAA resolve texture must have the same format as the texture",
        );
      }
      if (resolveTexture!.width != texture.width ||
          resolveTexture!.height != texture.height) {
        throw Exception(
          "ColorAttachment MSAA resolve texture must have the same dimensions as the texture",
        );
      }
      if (resolveTexture!.sampleCount != 1) {
        throw Exception(
          "ColorAttachment MSAA resolve texture must have a sample count of 1",
        );
      }
      if (texture.sampleCount <= 1) {
        throw Exception(
          "ColorAttachment must have a sample count greater than 1 when a MSAA resolve texture is set",
        );
      }
      if (storeAction != StoreAction.multisampleResolve &&
          storeAction != StoreAction.storeAndMultisampleResolve) {
        throw Exception(
          "ColorAttachment StoreAction must be multisampleResolve or storeAndMultisampleResolve when a resolve texture is set",
        );
      }
      if (resolveTexture!.storageMode == StorageMode.deviceTransient) {
        throw Exception(
          "ColorAttachment MSAA resolve texture must not have a storage mode of deviceTransient",
        );
      }
    }
  }
}

base class DepthStencilAttachment {
  DepthStencilAttachment({
    this.depthLoadAction = LoadAction.clear,
    this.depthStoreAction = StoreAction.dontCare,
    this.depthClearValue = 0.0,
    this.stencilLoadAction = LoadAction.clear,
    this.stencilStoreAction = StoreAction.dontCare,
    this.stencilClearValue = 0,
    required this.texture,
    this.mipLevel = 0,
    this.slice = 0,
  });

  LoadAction depthLoadAction;
  StoreAction depthStoreAction;
  double depthClearValue;

  LoadAction stencilLoadAction;
  StoreAction stencilStoreAction;
  int stencilClearValue;

  Texture texture;

  /// The mip level of [texture] to render into. Must match the mip level of
  /// the color attachments so all attachments share the same size. See
  /// [ColorAttachment.mipLevel].
  int mipLevel;

  /// The slice of [texture] to render into. See [ColorAttachment.slice].
  int slice;

  void _validate() {
    if (texture.storageMode == StorageMode.deviceTransient) {
      if (depthLoadAction == LoadAction.load) {
        throw Exception(
          "DepthStencilAttachment depthLoadAction must not be load when the texture has a storage mode of deviceTransient",
        );
      }
      if (stencilLoadAction == LoadAction.load) {
        throw Exception(
          "DepthStencilAttachment stencilLoadAction must not be load when the texture has a storage mode of deviceTransient",
        );
      }
    }
  }
}

base class StencilConfig {
  StencilConfig({
    this.compareFunction = CompareFunction.always,
    this.stencilFailureOperation = StencilOperation.keep,
    this.depthFailureOperation = StencilOperation.keep,
    this.depthStencilPassOperation = StencilOperation.keep,
    this.readMask = 0xFFFFFFFF,
    this.writeMask = 0xFFFFFFFF,
  });

  CompareFunction compareFunction;
  StencilOperation stencilFailureOperation;
  StencilOperation depthFailureOperation;
  StencilOperation depthStencilPassOperation;
  int readMask;
  int writeMask;
}

// Note: When modifying this enum, also update
//       `InternalFlutterGpu_RenderPass_SetStencilConfig` in `gpu/render_pass.cc`.
enum StencilFace { both, front, back }

base class ColorBlendEquation {
  ColorBlendEquation({
    this.colorBlendOperation = BlendOperation.add,
    this.sourceColorBlendFactor = BlendFactor.one,
    this.destinationColorBlendFactor = BlendFactor.oneMinusSourceAlpha,
    this.alphaBlendOperation = BlendOperation.add,
    this.sourceAlphaBlendFactor = BlendFactor.one,
    this.destinationAlphaBlendFactor = BlendFactor.oneMinusSourceAlpha,
  });

  BlendOperation colorBlendOperation;
  BlendFactor sourceColorBlendFactor;
  BlendFactor destinationColorBlendFactor;

  BlendOperation alphaBlendOperation;
  BlendFactor sourceAlphaBlendFactor;
  BlendFactor destinationAlphaBlendFactor;
}

base class SamplerOptions {
  SamplerOptions({
    this.minFilter = MinMagFilter.nearest,
    this.magFilter = MinMagFilter.nearest,
    this.mipFilter = MipFilter.nearest,
    this.widthAddressMode = SamplerAddressMode.clampToEdge,
    this.heightAddressMode = SamplerAddressMode.clampToEdge,
    this.maxAnisotropy = 1,
  });

  MinMagFilter minFilter;
  MinMagFilter magFilter;
  MipFilter mipFilter;
  SamplerAddressMode widthAddressMode;
  SamplerAddressMode heightAddressMode;

  /// The maximum anisotropy clamp used when sampling. The default value of 1
  /// disables anisotropic filtering.
  ///
  /// When greater than 1, [minFilter], [magFilter], and [mipFilter] must all
  /// be linear. Values beyond [GpuContext.maxSamplerAnisotropy] are clamped
  /// to it, and a maximum of 1 means the device does not support anisotropic
  /// filtering.
  ///
  /// Anisotropic filtering samples across the mip chain, so populate mip
  /// levels (via [Texture.overwrite] or by rendering into them) to get the
  /// full quality benefit.
  int maxAnisotropy;

  void _validate() {
    if (maxAnisotropy < 1) {
      throw Exception("SamplerOptions.maxAnisotropy must be at least 1");
    }
    if (maxAnisotropy > 1 &&
        (minFilter != MinMagFilter.linear ||
            magFilter != MinMagFilter.linear ||
            mipFilter != MipFilter.linear)) {
      throw Exception(
        "When SamplerOptions.maxAnisotropy is greater than 1, minFilter, "
        "magFilter, and mipFilter must all be linear",
      );
    }
  }
}

/// Textures the GPU only ever writes have no backing memory to sample, so
/// they cannot be read by a shader.
void _validateBindableTexture(Texture texture) {
  assert(() {
    if (texture.storageMode == StorageMode.deviceTransient) {
      throw Exception(
        "Textures with StorageMode.deviceTransient cannot be bound to a RenderPass",
      );
    }
    return true;
  }());
}

base class Scissor {
  Scissor({this.x = 0, this.y = 0, this.width = 0, this.height = 0});

  int x, y, width, height;

  void _validate() {
    if (x < 0 || y < 0 || width < 0 || height < 0) {
      throw Exception(
        "Invalid values for scissor. All values should be positive.",
      );
    }
  }
}

base class DepthRange {
  DepthRange({this.zNear = 0.0, this.zFar = 1.0});

  double zNear;
  double zFar;
}

base class Viewport {
  Viewport({
    this.x = 0,
    this.y = 0,
    this.width = 0,
    this.height = 0,
    DepthRange? depthRange = null,
  }) : this.depthRange = depthRange ?? DepthRange();

  int x, y, width, height;
  DepthRange depthRange;

  void _validate() {
    if (x < 0 || y < 0 || width < 0 || height < 0) {
      throw Exception(
        "Invalid values for viewport. All values should be positive.",
      );
    }
  }
}

base class RenderTarget {
  const RenderTarget({
    this.colorAttachments = const <ColorAttachment>[],
    this.depthStencilAttachment,
  });

  RenderTarget.singleColor(
    ColorAttachment colorAttachment, {
    DepthStencilAttachment? depthStencilAttachment,
  }) : this(
         colorAttachments: [colorAttachment],
         depthStencilAttachment: depthStencilAttachment,
       );

  _validate() {
    for (final color in colorAttachments) {
      color._validate();
    }
    if (depthStencilAttachment != null) {
      depthStencilAttachment!._validate();
    }
  }

  /// Validates attachment mip levels, slices, and sizes. Out-of-range
  /// subresources and mismatched sizes are undefined behavior in the engine,
  /// and the engine-side checks are compiled out in release builds, so this
  /// runs unconditionally.
  void _validateAttachments() {
    // The size of the first attachment, against which the rest are checked.
    // Each attachment renders into its mip level, clamped to a minimum of 1x1.
    int? width;
    int? height;
    void accumulate(Texture texture, int mipLevel) {
      final int w = texture.width >> mipLevel;
      final int h = texture.height >> mipLevel;
      final int mipWidth = w < 1 ? 1 : w;
      final int mipHeight = h < 1 ? 1 : h;
      if (width == null) {
        width = mipWidth;
        height = mipHeight;
      } else if (width != mipWidth || height != mipHeight) {
        throw Exception(
          "All render target attachments must render into the same size. "
          "Check that all color and depth-stencil attachments use matching "
          "texture sizes and mip levels.",
        );
      }
    }

    for (final color in colorAttachments) {
      _validateAttachmentSubresource(
        color.texture,
        color.mipLevel,
        color.slice,
        "ColorAttachment",
      );
      if (color.resolveTexture != null) {
        _validateAttachmentSubresource(
          color.resolveTexture!,
          color.mipLevel,
          color.slice,
          "ColorAttachment resolve texture",
        );
      }
      accumulate(color.texture, color.mipLevel);
    }

    final ds = depthStencilAttachment;
    if (ds != null) {
      _validateAttachmentSubresource(
        ds.texture,
        ds.mipLevel,
        ds.slice,
        "DepthStencilAttachment",
      );
      accumulate(ds.texture, ds.mipLevel);
    }
  }

  final List<ColorAttachment> colorAttachments;
  final DepthStencilAttachment? depthStencilAttachment;
}

void _validateAttachmentSubresource(
  Texture texture,
  int mipLevel,
  int slice,
  String label,
) {
  if (mipLevel < 0 || mipLevel >= texture.mipLevelCount) {
    throw Exception(
      "$label mipLevel ($mipLevel) must be in the range [0, ${texture.mipLevelCount - 1}] for this texture",
    );
  }
  if (slice < 0 || slice >= texture.sliceCount) {
    throw Exception(
      "$label slice ($slice) must be in the range [0, ${texture.sliceCount - 1}] for textures of type ${texture.textureType}",
    );
  }
}

/// A pass that draws into a [RenderTarget], created by
/// [CommandBuffer.createRenderPass].
///
/// A pass records until [end] is called, or until its command buffer creates
/// the next pass, records a copy, or is submitted. After that, every method
/// except [end] throws a [StateError] naming what ended the pass.
base class RenderPass extends NativeFieldWrapperClass1
    implements _CommandBufferPass {
  /// The maximum number of vertex buffer slots that can be bound to a single
  /// draw. Matches `flutter::gpu::RenderPass::kMaxVertexBufferSlots` on the
  /// native side, which in turn matches `impeller::kMaxVertexBuffers`; keep
  /// them in sync.
  static const int _kMaxVertexBufferSlots = 16;

  /// The number of binding set slots that can be bound to a single draw.
  /// Matches `flutter::gpu::RenderPass::kMaxBindingSets` on the native side;
  /// keep them in sync. See [bindSet].
  static const int maxBindingSets = 4;

  /// Bitmask of slots that have been bound via [bindVertexBuffer] since the
  /// most recent [clearBindings] (or since this RenderPass was created).
  /// Bit `i` is set when slot `i` has been bound.
  int _boundVertexSlotsMask = 0;

  /// Highest slot index that has been bound, or -1 if no slot has been
  /// bound. Tracked so [draw] can detect sparse bindings without scanning
  /// the entire bitmask.
  int _maxBoundVertexSlot = -1;

  /// The number of indices the bound index buffer holds, or -1 if none is
  /// bound. Checked by [drawIndexed].
  int _boundIndexCount = -1;

  final CommandBuffer _commandBuffer;

  /// The call that ended this pass, or null while it is recording.
  String? _endedBy;

  /// The fixed-function state set on this pass, kept for [pipelineState].
  /// Matches `flutter::gpu::PipelineState::kMaxColorAttachments` on the
  /// native side; keep them in sync.
  static const int _kMaxColorAttachments = 8;
  final List<bool> _colorBlendEnables = List<bool>.filled(
    _kMaxColorAttachments,
    false,
  );
  final List<ColorBlendEquation?> _colorBlendEquations =
      List<ColorBlendEquation?>.filled(_kMaxColorAttachments, null);
  bool _depthWriteEnable = false;
  CompareFunction _depthCompareOperation = CompareFunction.always;
  StencilConfig? _stencilFront;
  StencilConfig? _stencilBack;
  CullMode _cullMode = CullMode.none;
  WindingOrder _windingOrder = WindingOrder.clockwise;
  PrimitiveType _primitiveType = PrimitiveType.triangle;
  PolygonMode _polygonMode = PolygonMode.fill;

  /// Creates a new RenderPass.
  RenderPass._(
    GpuContext gpuContext,
    this._commandBuffer,
    RenderTarget renderTarget,
  ) {
    renderTarget._validateAttachments();
    assert(() {
      renderTarget._validate();
      return true;
    }());

    _initialize();
    String? error;
    for (final (index, color) in renderTarget.colorAttachments.indexed) {
      error = _setColorAttachment(
        gpuContext,
        index,
        color.loadAction.index,
        color.storeAction.index,
        color.clearValue.r,
        color.clearValue.g,
        color.clearValue.b,
        color.clearValue.a,
        color.texture,
        color.resolveTexture,
        color.mipLevel,
        color.slice,
      );
      if (error != null) {
        throw Exception(error);
      }
    }
    if (renderTarget.depthStencilAttachment != null) {
      final ds = renderTarget.depthStencilAttachment!;
      error = _setDepthStencilAttachment(
        ds.depthLoadAction.index,
        ds.depthStoreAction.index,
        ds.depthClearValue,
        ds.stencilLoadAction.index,
        ds.stencilStoreAction.index,
        ds.stencilClearValue,
        ds.texture,
        ds.mipLevel,
        ds.slice,
      );
      if (error != null) {
        throw Exception(error);
      }
    }
    _commandBuffer._endOpenPass('CommandBuffer.createRenderPass()');
    error = _begin(_commandBuffer);
    if (error != null) {
      throw Exception(error);
    }
    _commandBuffer._openPass = this;
  }

  @override
  void _markEnded(String endedBy) {
    _endedBy = endedBy;
  }

  /// Ends this pass. Nothing more can be recorded into it.
  ///
  /// A pass also ends when its [CommandBuffer] creates the next pass, records
  /// a copy, or is submitted, so calling this is optional. Calling it on a pass
  /// that has already ended does nothing.
  void end() {
    if (_endedBy != null) {
      return;
    }
    _commandBuffer._openPass = null;
    _endedBy = 'RenderPass.end()';
    final String? error = _end();
    if (error != null) {
      throw Exception(error);
    }
  }

  void _checkNotEnded() {
    final String? endedBy = _endedBy;
    if (endedBy != null) {
      throw StateError('This RenderPass was ended by $endedBy.');
    }
  }

  void bindPipeline(RenderPipeline pipeline) {
    _checkNotEnded();
    _bindPipeline(pipeline);
  }

  /// The fixed-function state currently set on this pass, for preparing the
  /// pipelines it is about to draw with [GpuContext.prepareRenderPipeline].
  ///
  /// A snapshot. Later calls to the setters do not change it.
  RenderPipelineState get pipelineState {
    int blendCount = 0;
    for (int i = 0; i < _kMaxColorAttachments; i++) {
      if (_colorBlendEnables[i] || _colorBlendEquations[i] != null) {
        blendCount = i + 1;
      }
    }
    final StencilConfig? stencilFront = _stencilFront;
    final StencilConfig? stencilBack = _stencilBack;
    return RenderPipelineState(
      colorBlend: List<ColorBlendState>.unmodifiable(<ColorBlendState>[
        for (int i = 0; i < blendCount; i++)
          ColorBlendState(
            enabled: _colorBlendEnables[i],
            equation: switch (_colorBlendEquations[i]) {
              null => null,
              final ColorBlendEquation equation => _copyColorBlendEquation(
                equation,
                ColorBlendEquation(),
              ),
            },
          ),
      ]),
      depthWriteEnable: _depthWriteEnable,
      depthCompareOperation: _depthCompareOperation,
      stencilFront: stencilFront == null
          ? null
          : _copyStencilConfig(stencilFront, StencilConfig()),
      stencilBack: stencilBack == null
          ? null
          : _copyStencilConfig(stencilBack, StencilConfig()),
      cullMode: _cullMode,
      windingOrder: _windingOrder,
      primitiveType: _primitiveType,
      polygonMode: _polygonMode,
    );
  }

  /// Whether a draw recorded now, with the bound pipeline and the state set
  /// on this pass, would find its backend pipeline built.
  ///
  /// Never waits. When the pipeline is not built this starts building it, as
  /// [GpuContext.prepareRenderPipeline] does, so asking again on a later
  /// frame eventually answers true. A renderer can draw something else with
  /// a pipeline that is ready until then. False when no pipeline is bound or
  /// when the build failed.
  bool get isBoundPipelineReady {
    _checkNotEnded();
    return _isBoundPipelineReady();
  }

  /// Binds [bufferView] as the vertex buffer at the given [slot].
  ///
  /// [slot] selects which vertex-buffer binding the data appears at,
  /// matching the corresponding `VertexBuffer` declared on the active
  /// pipeline's `VertexLayout`. The default of 0 matches the default
  /// layout declared by a shader bundle, which is what every single-buffer
  /// call site expects. To bind multiple structure-of-arrays vertex
  /// buffers, call this method once per slot.
  ///
  /// The number of vertices to draw is passed separately, to [draw].
  ///
  /// Sparse bindings are not supported. Every slot in `[0, highestBound]`
  /// must have been bound before [draw] or [drawIndexed] is called,
  /// otherwise they throw a [StateError] naming the unbound slots. Slots
  /// can be bound in any order.
  ///
  /// [slot] must be in `[0, 16)` (the current Flutter GPU limit for vertex
  /// buffer bindings). Some devices may also impose a lower limit on the
  /// total number of vertex attributes used by a single pipeline.
  void bindVertexBuffer(BufferView bufferView, {int slot = 0}) {
    _checkNotEnded();
    if (slot < 0 || slot >= _kMaxVertexBufferSlots) {
      throw RangeError.range(
        slot,
        0,
        _kMaxVertexBufferSlots - 1,
        'slot',
        'bindVertexBuffer slot must be in [0, $_kMaxVertexBufferSlots)',
      );
    }
    _checkBufferView(bufferView);
    _boundVertexSlotsMask |= 1 << slot;
    if (slot > _maxBoundVertexSlot) {
      _maxBoundVertexSlot = slot;
    }
    bufferView.buffer._bindAsVertexBuffer(
      this,
      bufferView.offsetInBytes,
      bufferView.lengthInBytes,
      slot,
    );
  }

  /// Binds [bufferView] as the index buffer.
  ///
  /// [indexType] is the width of each index. The number of indices to draw
  /// is passed separately, to [drawIndexed].
  void bindIndexBuffer(BufferView bufferView, IndexType indexType) {
    _checkNotEnded();
    _checkBufferView(bufferView);
    final int indexSize = switch (indexType) {
      IndexType.int16 => 2,
      IndexType.int32 => 4,
    };
    _boundIndexCount = bufferView.lengthInBytes ~/ indexSize;
    bufferView.buffer._bindAsIndexBuffer(
      this,
      bufferView.offsetInBytes,
      bufferView.lengthInBytes,
      indexType,
    );
  }

  void bindUniform(UniformSlot slot, BufferView bufferView) {
    _checkNotEnded();
    // The slot's index is resolved once and cached, so steady-state binds
    // pass an integer across the native boundary instead of the name.
    int uniformStructIndex = slot._resolvedStructIndex;
    if (uniformStructIndex < 0) {
      throw Exception(
        "Failed to bind uniform (no uniform struct named '${slot.uniformName}')",
      );
    }
    bool success = bufferView.buffer._bindAsUniform(
      this,
      slot.shader,
      uniformStructIndex,
      bufferView.offsetInBytes,
      bufferView.lengthInBytes,
    );
    if (!success) {
      throw Exception("Failed to bind uniform");
    }
  }

  void bindTexture(
    UniformSlot slot,
    Texture texture, {
    SamplerOptions? sampler,
  }) {
    _checkNotEnded();
    if (sampler == null) {
      sampler = SamplerOptions();
    }

    _validateBindableTexture(texture);
    sampler._validate();

    int uniformTextureIndex = slot._resolvedTextureIndex;
    if (uniformTextureIndex < 0) {
      throw Exception(
        "Failed to bind texture (no texture named '${slot.uniformName}')",
      );
    }
    bool success = _bindTextureIndexed(
      slot.shader,
      uniformTextureIndex,
      texture,
      sampler.minFilter.index,
      sampler.magFilter.index,
      sampler.mipFilter.index,
      sampler.widthAddressMode.index,
      sampler.heightAddressMode.index,
      sampler.maxAnisotropy,
    );
    if (!success) {
      throw Exception("Failed to bind texture");
    }
  }

  /// Binds every resource in [bindingSet] for subsequent draws, replacing
  /// whatever set was bound to [slot].
  ///
  /// This is O(1) regardless of how many resources the set holds, because the
  /// set already resolved them against shader reflection when it was created.
  ///
  /// Set bindings are applied before individual [bindUniform] and
  /// [bindTexture] calls, so an individual bind to the same shader binding
  /// overrides the set's. Where two bound sets declare the same binding, the
  /// higher slot wins. [clearBindings] empties every slot.
  ///
  /// [slot] must be in `[0, maxBindingSets)`.
  void bindSet(BindingSet bindingSet, {int slot = 0}) {
    _checkNotEnded();
    if (slot < 0 || slot >= maxBindingSets) {
      throw RangeError.range(
        slot,
        0,
        maxBindingSets - 1,
        'slot',
        'bindSet slot must be in [0, $maxBindingSets)',
      );
    }
    bindingSet._syncReloadEpoch();
    _bindSet(bindingSet, slot);
  }

  void clearBindings() {
    _checkNotEnded();
    _clearBindings();
    _boundVertexSlotsMask = 0;
    _maxBoundVertexSlot = -1;
    _boundIndexCount = -1;
  }

  void setColorBlendEnable(bool enable, {int colorAttachmentIndex = 0}) {
    _checkNotEnded();
    _setColorBlendEnable(colorAttachmentIndex, enable);
    if (colorAttachmentIndex < 0 ||
        colorAttachmentIndex >= _kMaxColorAttachments) {
      return;
    }
    _colorBlendEnables[colorAttachmentIndex] = enable;
  }

  void setColorBlendEquation(
    ColorBlendEquation equation, {
    int colorAttachmentIndex = 0,
  }) {
    _checkNotEnded();
    _setColorBlendEquation(
      colorAttachmentIndex,
      equation.colorBlendOperation.index,
      equation.sourceColorBlendFactor.index,
      equation.destinationColorBlendFactor.index,
      equation.alphaBlendOperation.index,
      equation.sourceAlphaBlendFactor.index,
      equation.destinationAlphaBlendFactor.index,
    );
    if (colorAttachmentIndex < 0 ||
        colorAttachmentIndex >= _kMaxColorAttachments) {
      return;
    }
    // Copied, since the caller can change its equation afterwards. The copy
    // is reused, so that setting an equation for every draw allocates nothing.
    _copyColorBlendEquation(
      equation,
      _colorBlendEquations[colorAttachmentIndex] ??= ColorBlendEquation(),
    );
  }

  static ColorBlendEquation _copyColorBlendEquation(
    ColorBlendEquation from,
    ColorBlendEquation to,
  ) {
    return to
      ..colorBlendOperation = from.colorBlendOperation
      ..sourceColorBlendFactor = from.sourceColorBlendFactor
      ..destinationColorBlendFactor = from.destinationColorBlendFactor
      ..alphaBlendOperation = from.alphaBlendOperation
      ..sourceAlphaBlendFactor = from.sourceAlphaBlendFactor
      ..destinationAlphaBlendFactor = from.destinationAlphaBlendFactor;
  }

  static StencilConfig _copyStencilConfig(
    StencilConfig from,
    StencilConfig to,
  ) {
    return to
      ..compareFunction = from.compareFunction
      ..stencilFailureOperation = from.stencilFailureOperation
      ..depthFailureOperation = from.depthFailureOperation
      ..depthStencilPassOperation = from.depthStencilPassOperation
      ..readMask = from.readMask
      ..writeMask = from.writeMask;
  }

  void setDepthWriteEnable(bool enable) {
    _checkNotEnded();
    _setDepthWriteEnable(enable);
    _depthWriteEnable = enable;
  }

  void setViewport(Viewport viewport) {
    _checkNotEnded();
    assert(() {
      viewport._validate();
      return true;
    }());
    _setViewport(
      viewport.x,
      viewport.y,
      viewport.width,
      viewport.height,
      viewport.depthRange.zNear,
      viewport.depthRange.zFar,
    );
  }

  void setDepthCompareOperation(CompareFunction compareFunction) {
    _checkNotEnded();
    _setDepthCompareOperation(compareFunction.index);
    _depthCompareOperation = compareFunction;
  }

  void setStencilReference(int referenceValue) {
    _checkNotEnded();
    if (referenceValue < 0 || referenceValue > 0xFFFFFFFF) {
      throw Exception(
        "The stencil reference value must be in the range [0, 2^32 - 1]",
      );
    }
    _setStencilReference(referenceValue);
  }

  void setStencilConfig(
    StencilConfig configuration, {
    StencilFace targetFace = StencilFace.both,
  }) {
    _checkNotEnded();
    if (configuration.readMask < 0 || configuration.readMask > 0xFFFFFFFF) {
      throw Exception("The stencil read mask must be in the range [0, 255]");
    }
    if (configuration.writeMask < 0 || configuration.writeMask > 0xFFFFFFFF) {
      throw Exception("The stencil write mask must be in the range [0, 255]");
    }
    _setStencilConfig(
      configuration.compareFunction.index,
      configuration.stencilFailureOperation.index,
      configuration.depthFailureOperation.index,
      configuration.depthStencilPassOperation.index,
      configuration.readMask,
      configuration.writeMask,
      targetFace.index,
    );
    // Copied, as blend equations are.
    if (targetFace != StencilFace.back) {
      _copyStencilConfig(configuration, _stencilFront ??= StencilConfig());
    }
    if (targetFace != StencilFace.front) {
      _copyStencilConfig(configuration, _stencilBack ??= StencilConfig());
    }
  }

  void setScissor(Scissor scissor) {
    _checkNotEnded();
    assert(() {
      scissor._validate();
      return true;
    }());
    _setScissor(scissor.x, scissor.y, scissor.width, scissor.height);
  }

  void setCullMode(CullMode cullMode) {
    _checkNotEnded();
    _setCullMode(cullMode.index);
    _cullMode = cullMode;
  }

  void setPolygonMode(PolygonMode polygonMode) {
    _checkNotEnded();
    _setPolygonMode(polygonMode.index);
    _polygonMode = polygonMode;
  }

  void setPrimitiveType(PrimitiveType primitiveType) {
    _checkNotEnded();
    _setPrimitiveType(primitiveType.index);
    _primitiveType = primitiveType;
  }

  void setWindingOrder(WindingOrder windingOrder) {
    _checkNotEnded();
    _setWindingOrder(windingOrder.index);
    _windingOrder = windingOrder;
  }

  /// Appends a non-indexed draw of [vertexCount] vertices.
  ///
  /// The vertices are read from the vertex buffers previously bound with
  /// [bindVertexBuffer]. Buffers whose [VertexBuffer.stepMode] is
  /// [VertexStepMode.vertex] advance once per vertex. Buffers whose
  /// [VertexBuffer.stepMode] is [VertexStepMode.instance] advance once per
  /// instance.
  ///
  /// Set [instanceCount] greater than 1 to repeat the same vertex range
  /// multiple times while reading a new element from each instance-rate vertex
  /// buffer for each instance. A [vertexCount] or [instanceCount] of 0 is
  /// valid and records no drawing work.
  ///
  /// If the bound pipeline does not use any instance-rate vertex buffers, each
  /// instance receives the same vertex buffer data. This is valid, but every
  /// instance will produce the same geometry unless the shader varies its output
  /// another way.
  ///
  /// Throws when the draw cannot be recorded. Whether the backend can build
  /// the pipeline for the current state is only known once the pass is
  /// encoded, so a draw whose pipeline fails to build is dropped and logged
  /// then, and later draws with that state throw here.
  void draw(int vertexCount, {int instanceCount = 1}) {
    _checkNotEnded();
    RangeError.checkNotNegative(vertexCount, 'vertexCount');
    RangeError.checkNotNegative(instanceCount, 'instanceCount');
    if (vertexCount == 0 || instanceCount == 0) {
      return;
    }
    _validateVertexBindings();
    if (!_draw(vertexCount, instanceCount)) {
      throw Exception("Failed to append draw");
    }
  }

  /// Appends an indexed draw of [indexCount] indices.
  ///
  /// Indices are read from the index buffer previously bound with
  /// [bindIndexBuffer]. Vertex data is read from the vertex buffers previously
  /// bound with [bindVertexBuffer]. Buffers whose [VertexBuffer.stepMode] is
  /// [VertexStepMode.vertex] advance once per vertex selected by the index
  /// buffer. Buffers whose [VertexBuffer.stepMode] is [VertexStepMode.instance]
  /// advance once per instance.
  ///
  /// Set [instanceCount] greater than 1 to repeat the same indexed geometry
  /// multiple times while reading a new element from each instance-rate vertex
  /// buffer for each instance. An [indexCount] or [instanceCount] of 0 is valid
  /// and records no drawing work.
  ///
  /// If the bound pipeline does not use any instance-rate vertex buffers, each
  /// instance receives the same vertex and index buffer data. This is valid, but
  /// every instance will produce the same geometry unless the shader varies its
  /// output another way.
  ///
  /// Failures are reported as for [draw].
  void drawIndexed(int indexCount, {int instanceCount = 1}) {
    _checkNotEnded();
    RangeError.checkNotNegative(indexCount, 'indexCount');
    RangeError.checkNotNegative(instanceCount, 'instanceCount');
    if (indexCount == 0 || instanceCount == 0) {
      return;
    }
    if (_boundIndexCount >= 0 && indexCount > _boundIndexCount) {
      throw RangeError.range(
        indexCount,
        0,
        _boundIndexCount,
        'indexCount',
        'drawIndexed reads past the end of the bound index buffer',
      );
    }
    _validateVertexBindings();
    if (!_drawIndexed(indexCount, instanceCount)) {
      throw Exception("Failed to append drawIndexed");
    }
  }

  /// Throws a [RangeError] when [view] does not lie within its buffer.
  static void _checkBufferView(BufferView view) {
    RangeError.checkNotNegative(view.offsetInBytes, 'offsetInBytes');
    RangeError.checkNotNegative(view.lengthInBytes, 'lengthInBytes');
    final int size = view.buffer.sizeInBytes;
    // Compared without adding, so a huge offset cannot wrap past the check.
    if (view.lengthInBytes > size - view.offsetInBytes) {
      throw RangeError(
        'BufferView (offsetInBytes: ${view.offsetInBytes}, lengthInBytes: '
        '${view.lengthInBytes}) ends past the end of its $size byte buffer',
      );
    }
  }

  /// Throws a [StateError] when the bound vertex buffer slots are sparse,
  /// naming the slots in `[0, highestBound]` that were left unbound.
  void _validateVertexBindings() {
    if (_maxBoundVertexSlot >= 0) {
      final int expectedMask = (1 << (_maxBoundVertexSlot + 1)) - 1;
      if (_boundVertexSlotsMask != expectedMask) {
        final List<int> missing = <int>[
          for (int i = 0; i <= _maxBoundVertexSlot; i++)
            if ((_boundVertexSlotsMask & (1 << i)) == 0) i,
        ];
        throw StateError(
          'draw called with sparse vertex buffer bindings: slot(s) '
          '${missing.join(', ')} were not bound but slot $_maxBoundVertexSlot '
          'was. Bind every slot in [0, $_maxBoundVertexSlot] before drawing.',
        );
      }
    }
  }

  /// Wrap with native counterpart.
  @Native<Void Function(Handle)>(
    symbol: 'InternalFlutterGpu_RenderPass_Initialize',
  )
  external void _initialize();

  @Native<
    Handle Function(
      Pointer<Void>,
      Pointer<Void>,
      Int,
      Int,
      Int,
      Float,
      Float,
      Float,
      Float,
      Pointer<Void>,
      Handle,
      Int,
      Int,
    )
  >(symbol: 'InternalFlutterGpu_RenderPass_SetColorAttachment')
  external String? _setColorAttachment(
    GpuContext context,
    int colorAttachmentIndex,
    int loadAction,
    int storeAction,
    double clearColorR,
    double clearColorG,
    double clearColorB,
    double clearColorA,
    Texture texture,
    Texture? resolveTexture,
    int mipLevel,
    int slice,
  );

  @Native<
    Handle Function(
      Pointer<Void>,
      Int,
      Int,
      Float,
      Int,
      Int,
      Int,
      Pointer<Void>,
      Int,
      Int,
    )
  >(symbol: 'InternalFlutterGpu_RenderPass_SetDepthStencilAttachment')
  external String? _setDepthStencilAttachment(
    int depthLoadAction,
    int depthStoreAction,
    double depthClearValue,
    int stencilLoadAction,
    int stencilStoreAction,
    int stencilClearValue,
    Texture texture,
    int mipLevel,
    int slice,
  );

  @Native<Handle Function(Pointer<Void>, Pointer<Void>)>(
    symbol: 'InternalFlutterGpu_RenderPass_Begin',
  )
  external String? _begin(CommandBuffer commandBuffer);

  @Native<Handle Function(Pointer<Void>)>(
    symbol: 'InternalFlutterGpu_RenderPass_End',
  )
  external String? _end();

  @Native<Void Function(Pointer<Void>, Pointer<Void>)>(
    symbol: 'InternalFlutterGpu_RenderPass_BindPipeline',
    isLeaf: true,
  )
  external void _bindPipeline(RenderPipeline pipeline);

  @Native<Void Function(Pointer<Void>, Pointer<Void>, Int, Int, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_BindVertexBufferDevice',
    isLeaf: true,
  )
  external void _bindVertexBufferDevice(
    DeviceBuffer buffer,
    int offsetInBytes,
    int lengthInBytes,
    int slot,
  );

  @Native<Void Function(Pointer<Void>, Pointer<Void>, Int, Int, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_BindIndexBufferDevice',
    isLeaf: true,
  )
  external void _bindIndexBufferDevice(
    DeviceBuffer buffer,
    int offsetInBytes,
    int lengthInBytes,
    int indexType,
  );

  @Native<
    Bool Function(Pointer<Void>, Pointer<Void>, Int, Pointer<Void>, Int, Int)
  >(
    symbol: 'InternalFlutterGpu_RenderPass_BindUniformDeviceIndexed',
    isLeaf: true,
  )
  external bool _bindUniformDeviceIndexed(
    Shader shader,
    int uniformStructIndex,
    DeviceBuffer buffer,
    int offsetInBytes,
    int lengthInBytes,
  );

  @Native<Void Function(Pointer<Void>, Int, Int, Int, Int, Float, Float)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetViewport',
    isLeaf: true,
  )
  external void _setViewport(
    int x,
    int y,
    int width,
    int height,
    double depthRangeZNear,
    double depthRangeZFar,
  );

  @Native<
    Bool Function(
      Pointer<Void>,
      Pointer<Void>,
      Int,
      Pointer<Void>,
      Int,
      Int,
      Int,
      Int,
      Int,
      Int,
    )
  >(symbol: 'InternalFlutterGpu_RenderPass_BindTextureIndexed', isLeaf: true)
  external bool _bindTextureIndexed(
    Shader shader,
    int uniformTextureIndex,
    Texture texture,
    int minFilter,
    int magFilter,
    int mipFilter,
    int widthAddressMode,
    int heightAddressMode,
    int maxAnisotropy,
  );

  @Native<Void Function(Pointer<Void>, Pointer<Void>, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_BindSet',
    isLeaf: true,
  )
  external void _bindSet(BindingSet bindingSet, int slot);

  @Native<Void Function(Pointer<Void>)>(
    symbol: 'InternalFlutterGpu_RenderPass_ClearBindings',
    isLeaf: true,
  )
  external void _clearBindings();

  @Native<Void Function(Pointer<Void>, Int, Bool)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetColorBlendEnable',
    isLeaf: true,
  )
  external void _setColorBlendEnable(int colorAttachmentIndex, bool enable);

  @Native<Void Function(Pointer<Void>, Int, Int, Int, Int, Int, Int, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetColorBlendEquation',
    isLeaf: true,
  )
  external void _setColorBlendEquation(
    int colorAttachmentIndex,
    int colorBlendOperation,
    int sourceColorBlendFactor,
    int destinationColorBlendFactor,
    int alphaBlendOperation,
    int sourceAlphaBlendFactor,
    int destinationAlphaBlendFactor,
  );

  @Native<Void Function(Pointer<Void>, Bool)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetDepthWriteEnable',
    isLeaf: true,
  )
  external void _setDepthWriteEnable(bool enable);

  @Native<Void Function(Pointer<Void>, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetDepthCompareOperation',
    isLeaf: true,
  )
  external void _setDepthCompareOperation(int compareOperation);

  @Native<Void Function(Pointer<Void>, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetStencilReference',
    isLeaf: true,
  )
  external void _setStencilReference(int referenceValue);

  @Native<Void Function(Pointer<Void>, Int, Int, Int, Int, Int, Int, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetStencilConfig',
    isLeaf: true,
  )
  external void _setStencilConfig(
    int compareFunction,
    int stencilFailureOperation,
    int depthFailureOperation,
    int depthStencilPassOperation,
    int readMask,
    int writeMask,
    int target_face,
  );

  @Native<Void Function(Pointer<Void>, Int, Int, Int, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetScissor',
    isLeaf: true,
  )
  external void _setScissor(int x, int y, int width, int height);

  @Native<Void Function(Pointer<Void>, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetCullMode',
    isLeaf: true,
  )
  external void _setCullMode(int cullMode);

  @Native<Void Function(Pointer<Void>, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetPrimitiveType',
    isLeaf: true,
  )
  external void _setPrimitiveType(int primitiveType);

  @Native<Void Function(Pointer<Void>, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetWindingOrder',
    isLeaf: true,
  )
  external void _setWindingOrder(int windingOrder);

  @Native<Void Function(Pointer<Void>, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_SetPolygonMode',
    isLeaf: true,
  )
  external void _setPolygonMode(int polygonMode);

  @Native<Bool Function(Pointer<Void>)>(
    symbol: 'InternalFlutterGpu_RenderPass_IsBoundPipelineReady',
    isLeaf: true,
  )
  external bool _isBoundPipelineReady();

  @Native<Bool Function(Pointer<Void>, Int, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_Draw',
    isLeaf: true,
  )
  external bool _draw(int vertexCount, int instanceCount);

  @Native<Bool Function(Pointer<Void>, Int, Int)>(
    symbol: 'InternalFlutterGpu_RenderPass_DrawIndexed',
    isLeaf: true,
  )
  external bool _drawIndexed(int indexCount, int instanceCount);
}
