// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/testing.h"  // IWYU pragma: keep
#include "gtest/gtest.h"
#include "impeller/renderer/backend/gles/proc_table_gles.h"
#include "impeller/renderer/backend/gles/test/mock_gles.h"

namespace impeller {
namespace testing {

TEST(CapabilitiesGLES, CanInitializeWithDefaults) {
  auto mock_gles = MockGLES::Init();

  auto capabilities = mock_gles->GetProcTable().GetCapabilities();

  EXPECT_FALSE(capabilities->SupportsOffscreenMSAA());
  EXPECT_FALSE(capabilities->SupportsSSBO());
  EXPECT_TRUE(capabilities->SupportsTextureToTextureBlits());
  EXPECT_FALSE(capabilities->SupportsFramebufferFetch());
  EXPECT_FALSE(capabilities->SupportsCompute());
  EXPECT_FALSE(capabilities->SupportsComputeSubgroups());
  EXPECT_FALSE(capabilities->SupportsReadFromResolve());
  EXPECT_FALSE(capabilities->SupportsDecalSamplerAddressMode());
  EXPECT_FALSE(capabilities->SupportsDeviceTransientTextures());
  EXPECT_FALSE(capabilities->NeedsTextureGradients());

  EXPECT_EQ(capabilities->GetDefaultColorFormat(),
            PixelFormat::kR8G8B8A8UNormInt);
  EXPECT_EQ(capabilities->GetDefaultStencilFormat(), PixelFormat::kS8UInt);
  EXPECT_EQ(capabilities->GetDefaultDepthStencilFormat(),
            PixelFormat::kD24UnormS8Uint);
}

TEST(CapabilitiesGLES, NeedsTextureGradientsOnSwiftShader) {
  // The Android emulator's software rendering, and SwiftShader on a device.
  for (const char* renderer :
       {"Android Emulator OpenGL ES Translator (Google SwiftShader)",
        "Google SwiftShader"}) {
    auto mock_gles = MockGLES::Init(std::nullopt, "OpenGL ES 3.0",
                                    kMockResolverGLES, renderer);
    auto capabilities = mock_gles->GetProcTable().GetCapabilities();
    EXPECT_TRUE(capabilities->NeedsTextureGradients()) << renderer;
  }
}

TEST(CapabilitiesGLES, NoTextureGradientsOnOtherRenderers) {
  auto mock_gles = MockGLES::Init(std::nullopt, "OpenGL ES 3.2",
                                  kMockResolverGLES, "Mali-G78");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_FALSE(capabilities->NeedsTextureGradients());
}

TEST(CapabilitiesGLES, NoTextureGradientsOnANGLEOverSwiftShaderVulkan) {
  auto mock_gles = MockGLES::Init(
      std::nullopt, "OpenGL ES 3.0 (OpenGL ES 3.0.0 (ANGLE 2.1.0))",
      kMockResolverGLES,
      "Android Emulator OpenGL ES Translator (ANGLE (Google, Vulkan 1.2.0 "
      "(SwiftShader Device (Subzero) (0x0000C0DE)), SwiftShader "
      "driver-5.0.0))");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_FALSE(capabilities->NeedsTextureGradients());
}

TEST(CapabilitiesGLES, SupportsDecalSamplerAddressMode) {
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",                 //
      "GL_EXT_texture_border_clamp",  //
  };
  auto mock_gles = MockGLES::Init(extensions);
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->SupportsDecalSamplerAddressMode());
}

TEST(CapabilitiesGLES, SupportsDecalSamplerAddressModeNotOES) {
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",                 //
      "GL_OES_texture_border_clamp",  //
  };
  auto mock_gles = MockGLES::Init(extensions);
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_FALSE(capabilities->SupportsDecalSamplerAddressMode());
}

TEST(CapabilitiesGLES, SupportsFramebufferFetch) {
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",                     //
      "GL_EXT_shader_framebuffer_fetch",  //
  };
  auto mock_gles = MockGLES::Init(extensions);
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->SupportsFramebufferFetch());
}

TEST(CapabilitiesGLES, SupportsMSAA) {
  auto const extensions = std::vector<const char*>{
      "GL_EXT_multisampled_render_to_texture",
  };
  auto mock_gles = MockGLES::Init(extensions);
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->SupportsImplicitResolvingMSAA());
  EXPECT_FALSE(capabilities->SupportsOffscreenMSAA());
}

TEST(CapabilitiesGLES, MaxSamplerAnisotropyUnsupportedByDefault) {
  auto mock_gles = MockGLES::Init();
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_EQ(capabilities->GetMaxSamplerAnisotropy(), 1u);
}

TEST(CapabilitiesGLES, MaxSamplerAnisotropyWithExtension) {
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",                       //
      "GL_EXT_texture_filter_anisotropic",  //
  };
  auto mock_gles = MockGLES::Init(extensions);
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  // The extension guarantees a maximum anisotropy of at least 2.
  EXPECT_GE(capabilities->GetMaxSamplerAnisotropy(), 2u);
}

TEST(CapabilitiesGLES, SupportsTextureArrayOnES3) {
  // 2D array textures are core on OpenGL ES 3.0, no extension needed.
  auto mock_gles = MockGLES::Init(std::nullopt, "OpenGL ES 3.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->SupportsTextureArrays());
}

TEST(CapabilitiesGLES, DoesNotSupportTextureArrayOnES2WithoutExtension) {
  auto const extensions = std::vector<const char*>{"GL_KHR_debug"};
  auto mock_gles = MockGLES::Init(extensions, "OpenGL ES 2.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_FALSE(capabilities->SupportsTextureArrays());
}

TEST(CapabilitiesGLES, SupportsTextureArrayViaNVExtensionOnES2) {
  // OpenGL ES 2.0 has no core array textures, but GL_NV_texture_array exposes
  // them through *NV-suffixed 3D texture entry points.
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",         //
      "GL_NV_texture_array",  //
  };
  auto mock_gles = MockGLES::Init(extensions, "OpenGL ES 2.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->SupportsTextureArrays());
}

TEST(CapabilitiesGLES, SupportsTextureArrayViaEXTExtension) {
  // GL_EXT_texture_array exposes the core-named 3D texture entry points below
  // GL 3.0 (desktop GL 2.x).
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",          //
      "GL_EXT_texture_array",  //
  };
  auto mock_gles = MockGLES::Init(extensions, "OpenGL ES 2.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->SupportsTextureArrays());
}

TEST(CapabilitiesGLES, VertexFormatsOnTheES2Floor) {
  // Normalized 8 and 16-bit attributes only need glVertexAttribPointer with a
  // normalized flag, which is core all the way down to OpenGL ES 2.0.
  auto const extensions = std::vector<const char*>{"GL_KHR_debug"};
  auto mock_gles = MockGLES::Init(extensions, "OpenGL ES 2.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();

  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kFloat32x4));
  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kUNorm8x4));
  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kSNorm8x2));
  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kUNorm16x4));
  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kSNorm16));

  // Everything above the floor needs a newer context or an extension.
  EXPECT_FALSE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kFloat16x2));
  EXPECT_FALSE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kUInt8x4));
  EXPECT_FALSE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kSInt32));
  EXPECT_FALSE(capabilities->SupportsVertexFormat(
      VertexAttributeFormat::kUNormR10G10B10A2));
  EXPECT_FALSE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kUNorm8x4BGRA));
  EXPECT_FALSE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kInvalid));
}

TEST(CapabilitiesGLES, VertexFormatsOnES3) {
  // Half-float, integer, and packed 2/10/10/10 attributes are all core on
  // OpenGL ES 3.0.
  auto mock_gles = MockGLES::Init(std::nullopt, "OpenGL ES 3.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();

  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kFloat16x2));
  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kUInt8x4));
  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kSInt32));
  EXPECT_TRUE(capabilities->SupportsVertexFormat(
      VertexAttributeFormat::kUNormR10G10B10A2));

  // The byte-swizzled format stays extension-gated on ES.
  EXPECT_FALSE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kUNorm8x4BGRA));
}

TEST(CapabilitiesGLES, VertexHalfFloatViaOESExtensionOnES2) {
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",              //
      "GL_OES_vertex_half_float",  //
  };
  auto mock_gles = MockGLES::Init(extensions, "OpenGL ES 2.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();

  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kFloat16x4));
  // The extension spells the same layout with a different enum value.
  EXPECT_EQ(capabilities->GetVertexFormatSupport().half_float_type,
            static_cast<GLenum>(GL_HALF_FLOAT_OES));
}

TEST(CapabilitiesGLES, VertexBgraOnDesktopGL) {
  // GL_BGRA as an attribute size is core on desktop GL 3.2 and has no OpenGL
  // ES counterpart at any version.
  auto mock_gles = MockGLES::Init(std::nullopt, "3.3");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();

  EXPECT_TRUE(
      capabilities->SupportsVertexFormat(VertexAttributeFormat::kUNorm8x4BGRA));
}

TEST(CapabilitiesGLES, Supports32BitIndicesOnES3WithoutExtension) {
  // GL_UNSIGNED_INT indices are core on OpenGL ES 3.0. WebGL2 reports ES 3.0
  // and does not list GL_OES_element_index_uint.
  auto const extensions = std::vector<const char*>{"GL_KHR_debug"};
  auto mock_gles = MockGLES::Init(
      extensions, "OpenGL ES 3.0 (WebGL 2.0 (OpenGL ES 3.0 Chromium))");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->Supports32BitPrimitiveIndices());
}

TEST(CapabilitiesGLES, DoesNotSupport32BitIndicesOnES2WithoutExtension) {
  // OpenGL ES 2.0 (and WebGL1) needs GL_OES_element_index_uint for 32-bit
  // indices.
  auto const extensions = std::vector<const char*>{"GL_KHR_debug"};
  auto mock_gles = MockGLES::Init(
      extensions, "OpenGL ES 2.0 (WebGL 1.0 (OpenGL ES 2.0 Chromium))");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_FALSE(capabilities->Supports32BitPrimitiveIndices());
}

TEST(CapabilitiesGLES, Supports32BitIndicesOnES2WithExtension) {
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",               //
      "GL_OES_element_index_uint",  //
  };
  auto mock_gles = MockGLES::Init(extensions, "OpenGL ES 2.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->Supports32BitPrimitiveIndices());
}

TEST(CapabilitiesGLES, Supports32BitIndicesOnDesktopGLWithoutExtension) {
  // GL_UNSIGNED_INT indices are core on desktop OpenGL.
  auto const extensions = std::vector<const char*>{"GL_KHR_debug"};
  auto mock_gles = MockGLES::Init(extensions, "3.3");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->Supports32BitPrimitiveIndices());
}

TEST(CapabilitiesGLES, SupportsFloat16FormatsOnES3) {
  auto mock_gles = MockGLES::Init(std::nullopt, "OpenGL ES 3.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_TRUE(capabilities->SupportsFloat16Formats());
}

TEST(CapabilitiesGLES, DoesNotSupportFloat16FormatsOnES2) {
  auto mock_gles = MockGLES::Init(std::nullopt, "OpenGL ES 2.0");
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_FALSE(capabilities->SupportsFloat16Formats());
}

TEST(CapabilitiesGLES, MaxShaderCompilerThreadsIsZeroWithoutExtension) {
  auto mock_gles = MockGLES::Init();
  auto capabilities = mock_gles->GetProcTable().GetCapabilities();
  EXPECT_EQ(capabilities->GetMaxShaderCompilerThreads(), 0);
}

TEST(CapabilitiesGLES, MaxShaderCompilerThreadsWithKHRExtension) {
  auto mock_gles_impl = std::make_unique<::testing::NiceMock<MockGLESImpl>>();
  ON_CALL(*mock_gles_impl,
          GetIntegerv(GL_MAX_SHADER_COMPILER_THREADS_KHR, ::testing::_))
      .WillByDefault(::testing::SetArgPointee<1>(3));
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",                    //
      "GL_KHR_parallel_shader_compile",  //
  };
  auto mock_gles = MockGLES::Init(std::move(mock_gles_impl), extensions);
  // The mock's own proc table is created before the impl is attached, so
  // create a new one that queries the impl.
  ProcTableGLES gl(kMockResolverGLES);
  const auto& capabilities = gl.GetCapabilities();
  EXPECT_EQ(capabilities->GetMaxShaderCompilerThreads(), 3);
}

TEST(CapabilitiesGLES, MaxShaderCompilerThreadsWithARBExtension) {
  auto mock_gles_impl = std::make_unique<::testing::NiceMock<MockGLESImpl>>();
  ON_CALL(*mock_gles_impl,
          GetIntegerv(GL_MAX_SHADER_COMPILER_THREADS_KHR, ::testing::_))
      .WillByDefault(::testing::SetArgPointee<1>(3));
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",                    //
      "GL_ARB_parallel_shader_compile",  //
  };
  auto mock_gles = MockGLES::Init(std::move(mock_gles_impl), extensions);
  // The mock's own proc table is created before the impl is attached, so
  // create a new one that queries the impl.
  ProcTableGLES gl(kMockResolverGLES);
  const auto& capabilities = gl.GetCapabilities();
  EXPECT_EQ(capabilities->GetMaxShaderCompilerThreads(), 3);
}

TEST(CapabilitiesGLES, MaxShaderCompilerThreadsReportsImplementationMaximum) {
  // The initial value of the limit, 0xFFFFFFFF, reads back as -1.
  auto mock_gles_impl = std::make_unique<::testing::NiceMock<MockGLESImpl>>();
  ON_CALL(*mock_gles_impl,
          GetIntegerv(GL_MAX_SHADER_COMPILER_THREADS_KHR, ::testing::_))
      .WillByDefault(::testing::SetArgPointee<1>(-1));
  auto const extensions = std::vector<const char*>{
      "GL_KHR_debug",                    //
      "GL_KHR_parallel_shader_compile",  //
  };
  auto mock_gles = MockGLES::Init(std::move(mock_gles_impl), extensions);
  // The mock's own proc table is created before the impl is attached, so
  // create a new one that queries the impl.
  ProcTableGLES gl(kMockResolverGLES);
  const auto& capabilities = gl.GetCapabilities();
  EXPECT_EQ(capabilities->GetMaxShaderCompilerThreads(), -1);
}

}  // namespace testing
}  // namespace impeller
