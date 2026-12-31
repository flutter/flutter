// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_CAPABILITIES_H_
#define FLUTTER_IMPELLER_RENDERER_CAPABILITIES_H_

#include <array>
#include <cstdint>
#include <memory>

#include "impeller/core/formats.h"
#include "impeller/core/shader_types.h"

namespace impeller {

/// The limits a device places on compute workgroups and dispatches.
struct ComputeLimits {
  /// The maximum number of invocations (threads) in one workgroup, across
  /// all three dimensions.
  ///
  /// A compute pipeline may support fewer invocations than this, for example
  /// on Metal when the shader uses many registers. Pipeline creation fails if
  /// the workgroup size exceeds the pipeline's limit.
  uint32_t max_workgroup_invocations = 0u;
  /// The maximum size of one workgroup along each dimension.
  std::array<uint32_t, 3> max_workgroup_size = {0u, 0u, 0u};
  /// The maximum number of workgroups in one dispatch along each dimension.
  std::array<uint32_t, 3> max_workgroup_count = {0u, 0u, 0u};
  /// The maximum total size in bytes of the shared (threadgroup) memory a
  /// workgroup can declare.
  size_t max_shared_memory_size = 0u;
};

class Capabilities {
 public:
  virtual ~Capabilities();

  /// @brief  Whether the context backend supports attaching offscreen MSAA
  ///         color/stencil textures.
  virtual bool SupportsOffscreenMSAA() const = 0;

  /// @brief  Whether the context backend supports multisampled rendering to
  ///         the on-screen surface without requiring an explicit resolve of
  ///         the MSAA color attachment.
  virtual bool SupportsImplicitResolvingMSAA() const = 0;

  /// @brief  Whether the context backend supports binding Shader Storage Buffer
  ///         Objects (SSBOs) to pipelines.
  virtual bool SupportsSSBO() const = 0;

  /// @brief  Whether the context backend supports blitting from one texture
  ///         region to another texture region (via the relevant
  ///         `BlitPass::AddCopy` overloads).
  virtual bool SupportsTextureToTextureBlits() const = 0;

  /// @brief  Whether the context backend is able to support pipelines with
  ///         shaders that read from the framebuffer (i.e. pixels that have been
  ///         written by previous draw calls in the current render pass).
  ///
  ///         Example of reading from the first color attachment in a GLSL
  ///         shader:
  ///         ```
  ///         uniform subpassInput subpass_input;
  ///
  ///         out vec4 frag_color;
  ///
  ///         void main() {
  ///           vec4 color = subpassLoad(subpass_input);
  ///           // Invert the colors drawn to the framebuffer.
  ///           frag_color = vec4(vec3(1) - color.rgb, color.a);
  ///         }
  ///         ```
  virtual bool SupportsFramebufferFetch() const = 0;

  /// @brief  Whether the context backend supports `ComputePass`.
  virtual bool SupportsCompute() const = 0;

  /// @brief  Whether the context backend supports configuring `ComputePass`
  ///         command subgroups.
  virtual bool SupportsComputeSubgroups() const = 0;

  /// @brief  Whether the context backend supports binding the current
  ///         `RenderPass` attachments. This is supported if the backend can
  ///         guarantee that attachment textures will not be mutated until the
  ///         render pass has fully completed.
  ///
  ///         This is possible because many mobile graphics cards track
  ///         `RenderPass` attachment state in intermediary tile memory prior to
  ///         Storing the pass in the heap allocated attachments on DRAM.
  ///         Metal's hazard tracking and Vulkan's barriers are granular enough
  ///         to allow for safely accessing attachment textures prior to storage
  ///         in the same `RenderPass`.
  virtual bool SupportsReadFromResolve() const = 0;

  /// @brief  Whether the context backend supports `SamplerAddressMode::Decal`.
  virtual bool SupportsDecalSamplerAddressMode() const = 0;

  /// @brief  Whether the context backend supports allocating
  ///         `StorageMode::kDeviceTransient` (aka "memoryless") textures, which
  ///         are temporary textures kept in tile memory for the duration of the
  ///         `RenderPass` it's attached to.
  ///
  ///         This feature is especially useful for MSAA and stencils.
  virtual bool SupportsDeviceTransientTextures() const = 0;

  /// @brief Whether the primitive type TriangleFan is supported by the backend.
  virtual bool SupportsTriangleFan() const = 0;

  /// @brief Whether primitive restart is supported.
  virtual bool SupportsPrimitiveRestart() const = 0;

  /// @brief Whether 32-bit values are supported in index buffers used to draw
  ///        primitives.
  virtual bool Supports32BitPrimitiveIndices() const = 0;

  /// @brief Whether a texture whose mip levels were uploaded by hand (rather
  ///        than produced by `BlitPass::GenerateMipmap`) samples with correct
  ///        per-level selection. True everywhere except OpenGL ES 2.0 without
  ///        GL_APPLE_texture_max_level, where the sampled mip range cannot be
  ///        bounded to the levels the texture declares.
  virtual bool SupportsManuallyMippedTextures() const = 0;

  /// @brief Whether 2D array textures (`TextureType::kTexture2DArray`) can be
  ///        allocated and sampled. True everywhere except OpenGL ES 2.0
  ///        contexts without an array-texture extension, where callers must
  ///        fall back to a texture atlas.
  virtual bool SupportsTextureArrays() const = 0;

  /// @brief Whether 3D textures (`TextureType::kTexture3D`) can be allocated,
  ///        uploaded one depth slice at a time, and sampled. They have one
  ///        mip level and cannot be render targets. False on OpenGL ES.
  virtual bool SupportsTexture3D() const = 0;

  /// @brief The largest width, height, or depth of a 3D texture, or 0 when
  ///        `SupportsTexture3D` is false. Vulkan only guarantees 256, so
  ///        check this before allocating a large volume.
  virtual uint32_t GetMaximumTexture3DSize() const = 0;

  /// @brief  Returns a supported `PixelFormat` for textures that store
  ///         4-channel colors (red/green/blue/alpha).
  virtual PixelFormat GetDefaultColorFormat() const = 0;

  /// @brief  Returns a supported `PixelFormat` for textures that store stencil
  ///         information. May include a depth channel if a stencil-only format
  ///         is not available.
  virtual PixelFormat GetDefaultStencilFormat() const = 0;

  /// @brief  Returns a supported `PixelFormat` for textures that store both a
  ///         stencil and depth component. This will never return a depth-only
  ///         or stencil-only texture.
  ///         Returns `PixelFormat::kUnknown` if no suitable depth+stencil
  ///         format was found.
  virtual PixelFormat GetDefaultDepthStencilFormat() const = 0;

  /// @brief Returns the default pixel format for the alpha bitmap glyph atlas.
  ///
  ///        Some backends may use Red channel while others use grey. This
  ///        should not have any impact
  virtual PixelFormat GetDefaultGlyphAtlasFormat() const = 0;

  /// @brief Return the maximum size of a render pass attachment.
  ///
  /// Note that this may be smaller than the maximum allocatable texture size.
  virtual ISize GetMaximumRenderPassAttachmentSize() const = 0;

  /// @brief Whether the XR formats are supported on this device.
  ///
  /// This is only ever true for iOS and macOS devices. We may need
  /// to revisit this API when approaching wide gamut rendering for
  /// Vulkan and GLES.
  virtual bool SupportsExtendedRangeFormats() const = 0;

  /// @brief Whether the given family of block-compressed texture formats is
  ///        supported by this device. Compressed formats are sample-only and
  ///        their support varies by hardware, so callers must check this before
  ///        allocating a compressed texture.
  virtual bool SupportsTextureCompression(
      CompressedTextureFamily family) const = 0;

  /// @brief Whether the sample-only 16-bit float color formats (`kR16Float`
  ///        and `kR16G16Float`) can be uploaded, sampled and linearly
  ///        filtered. They are unavailable on OpenGL ES 2.0, so callers must
  ///        check this before allocating. `kR16G16B16A16Float` is not covered;
  ///        it is supported everywhere and usable as a render target.
  virtual bool SupportsFloat16Formats() const = 0;

  /// @brief Whether a non-zero mip level of a texture can be attached as a
  ///        render target. Rendering into a cube map face or array layer is
  ///        always supported. Metal and Vulkan support this; the GLES backend
  ///        does not yet, so it returns false there.
  virtual bool SupportsFramebufferRenderMipmap() const = 0;

  /// @brief Whether the given vertex attribute format can be read by a
  ///        pipeline on this device. Only the GLES backend constrains the set,
  ///        since it targets an OpenGL ES 2.0 floor; callers that use anything
  ///        beyond 32-bit floats must check this before building a pipeline.
  virtual bool SupportsVertexFormat(VertexAttributeFormat format) const = 0;

  /// @brief The maximum anisotropy clamp supported by device samplers.
  ///
  ///        A value of 1 means anisotropic filtering is not supported.
  ///        Sampler descriptors with `max_anisotropy` greater than this value
  ///        are clamped to it.
  virtual uint32_t GetMaxSamplerAnisotropy() const = 0;

  /// @brief The minimum alignment of uniform value offsets in bytes.
  virtual size_t GetMinimumUniformAlignment() const = 0;

  /// @brief The minimum alignment of storage buffer value offsets in bytes.
  virtual size_t GetMinimumStorageBufferAlignment() const;

  /// @brief The limits the device places on compute workgroups and
  ///        dispatches. Every limit is zero if the backend does not support
  ///        compute.
  virtual ComputeLimits GetComputeLimits() const = 0;

  /// @brief Whether the host buffer should use separate device buffers
  /// for indexes from other data.
  virtual bool NeedsPartitionedHostBuffer() const = 0;

  /// @brief Whether gradients should be drawn from a gradient texture instead
  ///        of with the uniform gradient shaders, whose color stop arrays
  ///        some drivers read out of bounds.
  virtual bool NeedsTextureGradients() const = 0;

 protected:
  Capabilities();

  Capabilities(const Capabilities&) = delete;

  Capabilities& operator=(const Capabilities&) = delete;
};

class CapabilitiesBuilder {
 public:
  CapabilitiesBuilder();

  ~CapabilitiesBuilder();

  CapabilitiesBuilder& SetSupportsOffscreenMSAA(bool value);

  CapabilitiesBuilder& SetSupportsSSBO(bool value);

  CapabilitiesBuilder& SetSupportsTextureToTextureBlits(bool value);

  CapabilitiesBuilder& SetSupportsFramebufferFetch(bool value);

  CapabilitiesBuilder& SetSupportsCompute(bool value);

  CapabilitiesBuilder& SetSupportsComputeSubgroups(bool value);

  CapabilitiesBuilder& SetSupportsReadFromResolve(bool value);

  CapabilitiesBuilder& SetDefaultColorFormat(PixelFormat value);

  CapabilitiesBuilder& SetDefaultStencilFormat(PixelFormat value);

  CapabilitiesBuilder& SetDefaultDepthStencilFormat(PixelFormat value);

  CapabilitiesBuilder& SetSupportsDecalSamplerAddressMode(bool value);

  CapabilitiesBuilder& SetSupportsDeviceTransientTextures(bool value);

  CapabilitiesBuilder& SetSupportsExtendedRangeFormats(bool value);

  CapabilitiesBuilder& SetSupportsTextureCompression(
      CompressedTextureFamily family,
      bool value);

  CapabilitiesBuilder& SetSupportsFloat16Formats(bool value);

  CapabilitiesBuilder& SetDefaultGlyphAtlasFormat(PixelFormat value);

  CapabilitiesBuilder& SetSupportsTriangleFan(bool value);

  CapabilitiesBuilder& SetMaximumRenderPassAttachmentSize(ISize size);

  CapabilitiesBuilder& SetMaxSamplerAnisotropy(uint32_t value);

  CapabilitiesBuilder& SetMinimumUniformAlignment(size_t value);

  CapabilitiesBuilder& SetNeedsPartitionedHostBuffer(bool value);

  CapabilitiesBuilder& SetNeedsTextureGradients(bool value);

  CapabilitiesBuilder& SetComputeLimits(const ComputeLimits& value);

  std::unique_ptr<Capabilities> Build();

 private:
  bool supports_offscreen_msaa_ = false;
  bool supports_ssbo_ = false;
  bool supports_texture_to_texture_blits_ = false;
  bool supports_framebuffer_fetch_ = false;
  bool supports_compute_ = false;
  bool supports_compute_subgroups_ = false;
  bool supports_read_from_resolve_ = false;
  bool supports_decal_sampler_address_mode_ = false;
  bool supports_device_transient_textures_ = false;
  bool supports_triangle_fan_ = false;
  bool supports_extended_range_formats_ = false;
  bool needs_partitioned_host_buffer_ = false;
  bool needs_texture_gradients_ = false;
  bool supports_texture_compression_bc_ = false;
  bool supports_texture_compression_etc2_ = false;
  bool supports_texture_compression_astc_ = false;
  bool supports_texture_compression_astc_hdr_ = false;
  bool supports_float16_formats_ = false;
  std::optional<PixelFormat> default_color_format_ = std::nullopt;
  std::optional<PixelFormat> default_stencil_format_ = std::nullopt;
  std::optional<PixelFormat> default_depth_stencil_format_ = std::nullopt;
  std::optional<PixelFormat> default_glyph_atlas_format_ = std::nullopt;
  std::optional<ISize> default_maximum_render_pass_attachment_size_ =
      std::nullopt;
  uint32_t max_sampler_anisotropy_ = 1;
  size_t minimum_uniform_alignment_ = 256;
  ComputeLimits compute_limits_;

  CapabilitiesBuilder(const CapabilitiesBuilder&) = delete;

  CapabilitiesBuilder& operator=(const CapabilitiesBuilder&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_CAPABILITIES_H_
