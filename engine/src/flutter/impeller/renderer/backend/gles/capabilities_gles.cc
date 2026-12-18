// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/gles/capabilities_gles.h"

#include <algorithm>
#include <charconv>
#include <string>

#include "impeller/base/strings.h"
#include "impeller/core/formats.h"
#include "impeller/renderer/backend/gles/proc_table_gles.h"

namespace impeller {

// https://registry.khronos.org/OpenGL/extensions/EXT/EXT_shader_framebuffer_fetch.txt
static const constexpr char* kFramebufferFetchExt =
    "GL_EXT_shader_framebuffer_fetch";

static const constexpr char* kTextureBorderClampExt =
    "GL_EXT_texture_border_clamp";
static const constexpr char* kNvidiaTextureBorderClampExt =
    "GL_NV_texture_border_clamp";

// https://www.khronos.org/registry/OpenGL/extensions/EXT/EXT_multisampled_render_to_texture.txt
static const constexpr char* kMultisampledRenderToTextureExt =
    "GL_EXT_multisampled_render_to_texture";

// https://registry.khronos.org/OpenGL/extensions/EXT/EXT_multisampled_render_to_texture2.txt
static const constexpr char* kMultisampledRenderToTexture2Ext =
    "GL_EXT_multisampled_render_to_texture2";

// https://registry.khronos.org/OpenGL/extensions/OES/OES_element_index_uint.txt
static const constexpr char* kElementIndexUintExt = "GL_OES_element_index_uint";

// The BC family spans three separate OpenGL ES extensions: S3TC (BC1-BC3),
// RGTC (BC5), and BPTC (BC7). All three are required to report kBC support.
// https://registry.khronos.org/OpenGL/extensions/EXT/EXT_texture_compression_s3tc.txt
static const constexpr char* kTextureCompressionS3TCExt =
    "GL_EXT_texture_compression_s3tc";
// https://registry.khronos.org/OpenGL/extensions/EXT/EXT_texture_compression_rgtc.txt
static const constexpr char* kTextureCompressionRGTCExt =
    "GL_EXT_texture_compression_rgtc";
// https://registry.khronos.org/OpenGL/extensions/EXT/EXT_texture_compression_bptc.txt
static const constexpr char* kTextureCompressionBPTCExt =
    "GL_EXT_texture_compression_bptc";

// https://registry.khronos.org/OpenGL/extensions/KHR/KHR_texture_compression_astc_hdr.txt
static const constexpr char* kTextureCompressionAstcLdrExt =
    "GL_KHR_texture_compression_astc_ldr";
// https://registry.khronos.org/OpenGL/extensions/OES/OES_texture_compression_astc.txt
static const constexpr char* kTextureCompressionAstcOesExt =
    "GL_OES_texture_compression_astc";
// https://registry.khronos.org/OpenGL/extensions/KHR/KHR_texture_compression_astc_hdr.txt
static const constexpr char* kTextureCompressionAstcHdrExt =
    "GL_KHR_texture_compression_astc_hdr";

// https://registry.khronos.org/OpenGL/extensions/APPLE/APPLE_texture_max_level.txt
static const constexpr char* kAppleTextureMaxLevelExt =
    "GL_APPLE_texture_max_level";

// https://registry.khronos.org/OpenGL/extensions/EXT/EXT_texture_filter_anisotropic.txt
static const constexpr char* kTextureFilterAnisotropicExt =
    "GL_EXT_texture_filter_anisotropic";

// https://registry.khronos.org/OpenGL/extensions/KHR/KHR_parallel_shader_compile.txt
static const constexpr char* kParallelShaderCompileKHRExt =
    "GL_KHR_parallel_shader_compile";
// https://registry.khronos.org/OpenGL/extensions/ARB/ARB_parallel_shader_compile.txt
static const constexpr char* kParallelShaderCompileARBExt =
    "GL_ARB_parallel_shader_compile";

static bool MaliDriverNeedsTextureUploadRebind(const std::string& version) {
  // Arm's version string includes a driver release, for example:
  // "OpenGL ES 3.2 v1.r18p0-01rel0...". If it is unavailable, retain the
  // workaround rather than assuming that the driver has been fixed.
  const auto marker = version.find(" v1.r");
  if (marker == std::string::npos) {
    return true;
  }
  const char* end = version.data() + version.size();
  unsigned int release = 0;
  const auto release_result =
      std::from_chars(version.data() + marker + 5, end, release);
  if (release_result.ec != std::errc{} || release_result.ptr == end ||
      *release_result.ptr != 'p') {
    return true;
  }
  unsigned int patch = 0;
  const auto patch_result = std::from_chars(release_result.ptr + 1, end, patch);
  if (patch_result.ec != std::errc{} ||
      (patch_result.ptr != end && *patch_result.ptr != '-')) {
    return true;
  }
  // Arm erratum EN_ID 1,792,661 affects Bifrost/Valhall r17p0-r23p0 and was
  // fixed in r24p0. OEM backports within that range cannot be detected.
  return release >= 17 && release < 24;
}

// https://registry.khronos.org/OpenGL/extensions/OES/OES_vertex_half_float.txt
static const constexpr char* kVertexHalfFloatOesExt =
    "GL_OES_vertex_half_float";
// https://registry.khronos.org/OpenGL/extensions/ARB/ARB_half_float_vertex.txt
static const constexpr char* kHalfFloatVertexArbExt =
    "GL_ARB_half_float_vertex";

// https://registry.khronos.org/OpenGL/extensions/ARB/ARB_vertex_type_2_10_10_10_rev.txt
static const constexpr char* kVertexType2101010RevArbExt =
    "GL_ARB_vertex_type_2_10_10_10_rev";

// Both are desktop GL extensions. There is no OpenGL ES equivalent.
// https://registry.khronos.org/OpenGL/extensions/ARB/ARB_vertex_array_bgra.txt
static const constexpr char* kVertexArrayBgraArbExt =
    "GL_ARB_vertex_array_bgra";
// https://registry.khronos.org/OpenGL/extensions/EXT/EXT_vertex_array_bgra.txt
static const constexpr char* kVertexArrayBgraExt = "GL_EXT_vertex_array_bgra";

CapabilitiesGLES::CapabilitiesGLES(const ProcTableGLES& gl) {
  {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS, &value);
    max_combined_texture_image_units = value;
  }

  {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_CUBE_MAP_TEXTURE_SIZE, &value);
    max_cube_map_texture_size = value;
  }

  auto const desc = gl.GetDescription();

  if (desc->IsES()) {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_FRAGMENT_UNIFORM_VECTORS, &value);
    max_fragment_uniform_vectors = value;
  }

  {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_RENDERBUFFER_SIZE, &value);
    max_renderbuffer_size = value;
  }

  {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_TEXTURE_IMAGE_UNITS, &value);
    max_texture_image_units = value;
  }

  {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_TEXTURE_SIZE, &value);
    max_texture_size = ISize{value, value};
  }

  if (desc->IsES()) {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_VARYING_VECTORS, &value);
    max_varying_vectors = value;
  }

  {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_VERTEX_ATTRIBS, &value);
    max_vertex_attribs = value;
  }

  {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_VERTEX_TEXTURE_IMAGE_UNITS, &value);
    max_vertex_texture_image_units = value;
  }

  if (desc->IsES()) {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_VERTEX_UNIFORM_VECTORS, &value);
    max_vertex_uniform_vectors = value;
  }

  {
    GLint values[2] = {};
    gl.GetIntegerv(GL_MAX_VIEWPORT_DIMS, values);
    max_viewport_dims = ISize{values[0], values[1]};
  }

  {
    GLint value = 0;
    gl.GetIntegerv(GL_NUM_COMPRESSED_TEXTURE_FORMATS, &value);
    num_compressed_texture_formats = value;
  }

  if (desc->IsES()) {
    GLint value = 0;
    gl.GetIntegerv(GL_NUM_SHADER_BINARY_FORMATS, &value);
    num_shader_binary_formats = value;
  }

  if (desc->IsES()) {
    default_glyph_atlas_format_ = PixelFormat::kA8UNormInt;
  } else {
    default_glyph_atlas_format_ = PixelFormat::kR8UNormInt;
  }

  if (desc->GetGlVersion().major_version >= 3) {
    supports_texture_to_texture_blits_ = true;
  }

  supports_framebuffer_fetch_ = desc->HasExtension(kFramebufferFetchExt);

  if (desc->HasExtension(kTextureBorderClampExt) ||
      desc->HasExtension(kNvidiaTextureBorderClampExt)) {
    supports_decal_sampler_address_mode_ = true;
  }

  if (desc->HasExtension(kElementIndexUintExt)) {
    supports_32bit_primitive_indices_ = true;
  }

  if (desc->HasExtension(kMultisampledRenderToTextureExt)) {
    supports_implicit_msaa_ = true;

    if (desc->HasExtension(kMultisampledRenderToTexture2Ext)) {
      // We hard-code 4x MSAA, so let's make sure it's supported.
      GLint value = 0;
      gl.GetIntegerv(GL_MAX_SAMPLES_EXT, &value);
      supports_offscreen_msaa_ = value >= 4;
    }
  } else if (desc->GetGlVersion().major_version >= 3 && desc->IsES()) {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_SAMPLES, &value);
    supports_offscreen_msaa_ = value >= 4;
  }
  is_es_ = desc->IsES();
  is_angle_ = desc->IsANGLE();
  needs_texture_upload_rebind_ =
      is_es_ && !is_angle_ &&
      (HasPrefix(desc->GetRenderer(), "Mali-G") ||
       HasPrefix(desc->GetRenderer(), "Immortalis-G")) &&
      MaliDriverNeedsTextureUploadRebind(desc->GetGlVersionString());
  // Mesa's svga driver (VMware) keeps separate host surfaces for a buffer when
  // it is used as both a uniform buffer and a vertex or index buffer, and
  // updates to one surface are not copied to the other. This results in stale
  // uniform data being used.
  // https://github.com/flutter/flutter/issues/192915
  needs_separate_uniform_buffers_ = HasPrefix(desc->GetRenderer(), "SVGA3D");
  // SwiftShader's OpenGL ES reads far outside the color stop arrays of the
  // uniform gradient shaders and crashes. ANGLE on SwiftShader's Vulkan is
  // not affected.
  // https://github.com/flutter/flutter/issues/197912
  needs_texture_gradients_ =
      !is_angle_ &&
      desc->GetRenderer().find("SwiftShader") != std::string::npos;

  // ETC2 and EAC are mandatory in OpenGL ES 3.0. BC and ASTC are gated behind
  // extensions and are not present on most mobile or desktop GLES. The whole BC
  // family requires S3TC, RGTC, and BPTC to all be present.
  supports_texture_compression_bc_ =
      desc->HasExtension(kTextureCompressionS3TCExt) &&
      desc->HasExtension(kTextureCompressionRGTCExt) &&
      desc->HasExtension(kTextureCompressionBPTCExt);
  // Either extension is sufficient: both expose the same LDR 2D ASTC internal
  // formats this backend uses. KHR is the common one; OES is a superset that
  // also adds HDR and 3D, which are not used here.
  supports_texture_compression_astc_ =
      desc->HasExtension(kTextureCompressionAstcLdrExt) ||
      desc->HasExtension(kTextureCompressionAstcOesExt);
  // HDR reuses the same internal formats as LDR, gated by a separate extension.
  // The OES extension is a superset that also covers HDR.
  supports_texture_compression_astc_hdr_ =
      desc->HasExtension(kTextureCompressionAstcHdrExt) ||
      desc->HasExtension(kTextureCompressionAstcOesExt);
  supports_texture_compression_etc2_ =
      desc->IsES() && desc->GetGlVersion().major_version >= 3;

  // GL_R16F and GL_RG16F (with GL_RED, GL_RG and GL_HALF_FLOAT) are core and
  // texture-filterable on desktop GL 3.0 and OpenGL ES 3.0.
  supports_float16_formats_ = desc->GetGlVersion().major_version >= 3;

  // GL_TEXTURE_MAX_LEVEL is core on desktop GL and ES 3.0+, and available on
  // ES 2.0 through GL_APPLE_texture_max_level.
  supports_texture_max_level_ = !desc->IsES() ||
                                desc->GetGlVersion().major_version >= 3 ||
                                desc->HasExtension(kAppleTextureMaxLevelExt);

  // 2D array textures (GL_TEXTURE_2D_ARRAY, sampled as sampler2DArray) need the
  // 3D texture upload entry points. These are core on desktop GL 3.0 and
  // OpenGL ES 3.0, and reachable below them via GL_EXT_texture_array (desktop
  // GL 2.x) or GL_NV_texture_array (OpenGL ES 2.0). Gate on the resolved procs
  // rather than the version so a context that advertises an extension but does
  // not actually provide the entry points is treated as unsupported, and so
  // ES 2.0 devices that do expose them are supported.
  supports_texture_array_ = gl.TexImage3D.IsAvailable() &&
                            gl.TexSubImage3D.IsAvailable() &&
                            gl.CompressedTexSubImage3D.IsAvailable();

  // Hardware instancing with instance-rate attributes needs the instanced draw
  // entry points and glVertexAttribDivisor. Without them RenderPassGLES
  // emulates instancing with one draw per instance, which is no faster than
  // separate draws, so report no support.
  const bool has_hardware_instancing =
      (gl.DrawArraysInstanced.IsAvailable() ||
       gl.DrawArraysInstancedEXT.IsAvailable()) &&
      (gl.DrawElementsInstanced.IsAvailable() ||
       gl.DrawElementsInstancedEXT.IsAvailable()) &&
      (gl.VertexAttribDivisor.IsAvailable() ||
       gl.VertexAttribDivisorEXT.IsAvailable());
  if (has_hardware_instancing && desc->IsES() &&
      desc->GetGlVersion().major_version >= 3) {
    max_instanced_vertex_attributes_ = max_vertex_attribs;
  }

  const bool supports_gl3 = desc->GetGlVersion().IsAtLeast(Version{3, 0, 0});

  // Half-float vertex attributes are core on GL/GLES 3.0. Below that they come
  // from GL_OES_vertex_half_float on ES and GL_ARB_half_float_vertex on
  // desktop GL, which describe the same layout under a different enum value.
  if (supports_gl3 ||
      (!desc->IsES() && desc->HasExtension(kHalfFloatVertexArbExt))) {
    vertex_format_support_.half_float_type = GL_HALF_FLOAT;
  } else if (desc->IsES() && desc->HasExtension(kVertexHalfFloatOesExt)) {
    vertex_format_support_.half_float_type = GL_HALF_FLOAT_OES;
  }

  // Integer vertex inputs are bound with glVertexAttribIPointer, which is core
  // on GL/GLES 3.0 and has no fallback below it (GLSL ES 1.00 has no integer
  // vertex inputs at all). Gate on the resolved proc rather than the version so
  // a context that reports 3.0 but does not provide the entry point is treated
  // as unsupported.
  vertex_format_support_.integer = gl.VertexAttribIPointer.IsAvailable();

  // The 2/10/10/10 packed vertex type is core on OpenGL ES 3.0 and desktop GL
  // 3.3. The OpenGL ES 2.0 GL_OES_vertex_type_10_10_10_2 extension is
  // deliberately not accepted here: it places the 2-bit component at the
  // opposite end of the word, so its data is not interchangeable with
  // GL_UNSIGNED_INT_2_10_10_10_REV.
  vertex_format_support_.packed_2_10_10_10 =
      (desc->IsES() && supports_gl3) ||
      (!desc->IsES() && desc->GetGlVersion().IsAtLeast(Version{3, 3, 0})) ||
      desc->HasExtension(kVertexType2101010RevArbExt);

  // Blue/green/red/alpha byte ordering is expressed by passing GL_BGRA as the
  // attribute size, which is core on desktop GL 3.2 and otherwise comes from
  // an extension. OpenGL ES has no equivalent at any version, so callers there
  // have to reorder the bytes or swizzle in the shader.
  vertex_format_support_.bgra =
      !desc->IsES() && (desc->GetGlVersion().IsAtLeast(Version{3, 2, 0}) ||
                        desc->HasExtension(kVertexArrayBgraArbExt) ||
                        desc->HasExtension(kVertexArrayBgraExt));

  // Anisotropic filtering is not part of any core GL or GLES version; it is
  // always gated on GL_EXT_texture_filter_anisotropic. The query and the
  // texture parameter are applied with core ES 2.0 entry points (GetFloatv
  // and TexParameterfv), so only the extension check is needed here.
  if (desc->HasExtension(kTextureFilterAnisotropicExt)) {
    GLfloat value = 1.0f;
    gl.GetFloatv(IMPELLER_GL_MAX_TEXTURE_MAX_ANISOTROPY, &value);
    // The extension guarantees a maximum of at least 2. The limit is a float
    // but is always an integer in practice, so floor it.
    max_sampler_anisotropy_ = static_cast<uint32_t>(std::max(value, 2.0f));
  }

  // The KHR and ARB parallel shader compile extensions share the same enum for
  // the maximum number of compiler threads.
  if (desc->HasExtension(kParallelShaderCompileKHRExt) ||
      desc->HasExtension(kParallelShaderCompileARBExt)) {
    GLint value = 0;
    gl.GetIntegerv(GL_MAX_SHADER_COMPILER_THREADS_KHR, &value);
    max_shader_compiler_threads_ = value;
  }
}

bool CapabilitiesGLES::NeedsTextureUploadRebind() const {
  return needs_texture_upload_rebind_;
}

bool CapabilitiesGLES::NeedsSeparateUniformBuffers() const {
  return needs_separate_uniform_buffers_;
}

bool CapabilitiesGLES::IsES() const {
  return is_es_;
}

int32_t CapabilitiesGLES::GetMaxShaderCompilerThreads() const {
  return max_shader_compiler_threads_;
}

bool CapabilitiesGLES::SupportsFramebufferRenderMipmap() const {
  // Rendering into a non-zero mip level is not yet supported on the GLES
  // backend. The texture storage path allocates levels with mutable, lazily
  // allocated glTexImage2D storage, which yields an incomplete framebuffer
  // when a non-base mip level is attached. Until that is reworked, do not
  // advertise the capability so callers fall back instead of failing to
  // create the framebuffer. Rendering into a cube map face is unaffected.
  return false;
}

bool CapabilitiesGLES::SupportsTextureMaxLevel() const {
  return supports_texture_max_level_;
}

size_t CapabilitiesGLES::GetMaxInstancedVertexAttributes() const {
  return max_instanced_vertex_attributes_;
}

bool CapabilitiesGLES::SupportsTextureArrays() const {
  return supports_texture_array_;
}

const VertexFormatSupportGLES& CapabilitiesGLES::GetVertexFormatSupport()
    const {
  return vertex_format_support_;
}

bool CapabilitiesGLES::SupportsVertexFormat(
    VertexAttributeFormat format) const {
  return ToVertexAttribGLES(format, vertex_format_support_).has_value();
}

size_t CapabilitiesGLES::GetMaxTextureUnits(ShaderStage stage) const {
  switch (stage) {
    case ShaderStage::kVertex:
      return max_vertex_texture_image_units;
    case ShaderStage::kFragment:
      return max_texture_image_units;
    case ShaderStage::kUnknown:
    case ShaderStage::kCompute:
      return 0u;
  }
  FML_UNREACHABLE();
}

bool CapabilitiesGLES::SupportsOffscreenMSAA() const {
  return supports_offscreen_msaa_;
}

bool CapabilitiesGLES::SupportsImplicitResolvingMSAA() const {
  return supports_implicit_msaa_;
}

bool CapabilitiesGLES::SupportsSSBO() const {
  return false;
}

bool CapabilitiesGLES::SupportsTextureToTextureBlits() const {
  return supports_texture_to_texture_blits_;
}

bool CapabilitiesGLES::SupportsFramebufferFetch() const {
  return supports_framebuffer_fetch_;
}

bool CapabilitiesGLES::SupportsCompute() const {
  return false;
}

bool CapabilitiesGLES::SupportsComputeSubgroups() const {
  return false;
}

bool CapabilitiesGLES::SupportsReadFromResolve() const {
  return false;
}

bool CapabilitiesGLES::SupportsDecalSamplerAddressMode() const {
  return supports_decal_sampler_address_mode_;
}

bool CapabilitiesGLES::SupportsDeviceTransientTextures() const {
  return false;
}

bool CapabilitiesGLES::SupportsTriangleFan() const {
  return true;
}

PixelFormat CapabilitiesGLES::GetDefaultColorFormat() const {
  return PixelFormat::kR8G8B8A8UNormInt;
}

PixelFormat CapabilitiesGLES::GetDefaultStencilFormat() const {
  return PixelFormat::kS8UInt;
}

PixelFormat CapabilitiesGLES::GetDefaultDepthStencilFormat() const {
  return PixelFormat::kD24UnormS8Uint;
}

bool CapabilitiesGLES::IsANGLE() const {
  return is_angle_;
}

bool CapabilitiesGLES::SupportsPrimitiveRestart() const {
  return false;
}

bool CapabilitiesGLES::Supports32BitPrimitiveIndices() const {
  return supports_32bit_primitive_indices_;
}

bool CapabilitiesGLES::SupportsManuallyMippedTextures() const {
  // Without GL_TEXTURE_MAX_LEVEL the sampled mip range cannot be bounded to
  // the levels the texture declares, so a hand-uploaded chain is mipmap
  // incomplete and samples as black.
  return supports_texture_max_level_;
}

bool CapabilitiesGLES::SupportsExtendedRangeFormats() const {
  return false;
}

bool CapabilitiesGLES::SupportsTextureCompression(
    CompressedTextureFamily family) const {
  switch (family) {
    case CompressedTextureFamily::kBC:
      return supports_texture_compression_bc_;
    case CompressedTextureFamily::kETC2:
      return supports_texture_compression_etc2_;
    case CompressedTextureFamily::kASTC:
      return supports_texture_compression_astc_;
    case CompressedTextureFamily::kASTCHDR:
      return supports_texture_compression_astc_hdr_;
  }
  return false;
}

bool CapabilitiesGLES::SupportsFloat16Formats() const {
  return supports_float16_formats_;
}

PixelFormat CapabilitiesGLES::GetDefaultGlyphAtlasFormat() const {
  return default_glyph_atlas_format_;
}

ISize CapabilitiesGLES::GetMaximumRenderPassAttachmentSize() const {
  return max_texture_size;
}

uint32_t CapabilitiesGLES::GetMaxSamplerAnisotropy() const {
  return max_sampler_anisotropy_;
}

size_t CapabilitiesGLES::GetMinimumUniformAlignment() const {
  return 256;
}

bool CapabilitiesGLES::NeedsPartitionedHostBuffer() const {
#ifdef FML_OS_EMSCRIPTEN
  // WebGL has special requirements here to keep indexes and other data
  // separate. See
  // https://registry.khronos.org/webgl/specs/latest/2.0/#BUFFER_OBJECT_BINDING
  return true;
#else
  return false;
#endif
}

bool CapabilitiesGLES::NeedsTextureGradients() const {
  return needs_texture_gradients_;
}

// The OpenGL ES backend does not support compute, so it reports no compute
// limits.
ComputeLimits CapabilitiesGLES::GetComputeLimits() const {
  return {};
}

}  // namespace impeller
