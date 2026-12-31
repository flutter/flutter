// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/testing.h"
#include "impeller/renderer/capabilities.h"

#include "gtest/gtest.h"

namespace impeller {
namespace testing {

#define CAPABILITY_TEST(name, default_value)                                 \
  TEST(CapabilitiesTest, name) {                                             \
    auto defaults = CapabilitiesBuilder().Build();                           \
    ASSERT_EQ(defaults->name(), default_value);                              \
    auto opposite = CapabilitiesBuilder().Set##name(!default_value).Build(); \
    ASSERT_EQ(opposite->name(), !default_value);                             \
  }

CAPABILITY_TEST(SupportsOffscreenMSAA, false);
CAPABILITY_TEST(SupportsSSBO, false);
CAPABILITY_TEST(SupportsTextureToTextureBlits, false);
CAPABILITY_TEST(SupportsFramebufferFetch, false);
CAPABILITY_TEST(SupportsCompute, false);
CAPABILITY_TEST(SupportsComputeSubgroups, false);
CAPABILITY_TEST(SupportsReadFromResolve, false);
CAPABILITY_TEST(SupportsDecalSamplerAddressMode, false);
CAPABILITY_TEST(SupportsDeviceTransientTextures, false);
CAPABILITY_TEST(SupportsTriangleFan, false);
CAPABILITY_TEST(SupportsExtendedRangeFormats, false);
CAPABILITY_TEST(NeedsPartitionedHostBuffer, false);
CAPABILITY_TEST(NeedsTextureGradients, false);

TEST(CapabilitiesTest, DefaultColorFormat) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_EQ(defaults->GetDefaultColorFormat(), PixelFormat::kUnknown);
  auto mutated = CapabilitiesBuilder()
                     .SetDefaultColorFormat(PixelFormat::kB10G10R10A10XR)
                     .Build();
  EXPECT_EQ(mutated->GetDefaultColorFormat(), PixelFormat::kB10G10R10A10XR);
}

TEST(CapabilitiesTest, DefaultStencilFormat) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_EQ(defaults->GetDefaultStencilFormat(), PixelFormat::kUnknown);
  auto mutated = CapabilitiesBuilder()
                     .SetDefaultStencilFormat(PixelFormat::kS8UInt)
                     .Build();
  EXPECT_EQ(mutated->GetDefaultStencilFormat(), PixelFormat::kS8UInt);
}

TEST(CapabilitiesTest, DefaultDepthStencilFormat) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_EQ(defaults->GetDefaultDepthStencilFormat(), PixelFormat::kUnknown);
  auto mutated = CapabilitiesBuilder()
                     .SetDefaultDepthStencilFormat(PixelFormat::kD32FloatS8UInt)
                     .Build();
  EXPECT_EQ(mutated->GetDefaultDepthStencilFormat(),
            PixelFormat::kD32FloatS8UInt);
}

TEST(CapabilitiesTest, DefaultGlyphAtlasFormat) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_EQ(defaults->GetDefaultGlyphAtlasFormat(), PixelFormat::kUnknown);
  auto mutated = CapabilitiesBuilder()
                     .SetDefaultGlyphAtlasFormat(PixelFormat::kA8UNormInt)
                     .Build();
  EXPECT_EQ(mutated->GetDefaultGlyphAtlasFormat(), PixelFormat::kA8UNormInt);
}

TEST(CapabilitiesTest, MaxRenderPassAttachmentSize) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_EQ(defaults->GetMaximumRenderPassAttachmentSize(), ISize(1, 1));
  auto mutated = CapabilitiesBuilder()
                     .SetMaximumRenderPassAttachmentSize({100, 100})
                     .Build();
  EXPECT_EQ(mutated->GetMaximumRenderPassAttachmentSize(), ISize(100, 100));
}

TEST(CapabilitiesTest, SupportsTextureCompression) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_FALSE(
      defaults->SupportsTextureCompression(CompressedTextureFamily::kBC));
  EXPECT_FALSE(
      defaults->SupportsTextureCompression(CompressedTextureFamily::kETC2));
  EXPECT_FALSE(
      defaults->SupportsTextureCompression(CompressedTextureFamily::kASTC));
  EXPECT_FALSE(
      defaults->SupportsTextureCompression(CompressedTextureFamily::kASTCHDR));

  // Each family is gated independently.
  auto mutated =
      CapabilitiesBuilder()
          .SetSupportsTextureCompression(CompressedTextureFamily::kETC2, true)
          .Build();
  EXPECT_FALSE(
      mutated->SupportsTextureCompression(CompressedTextureFamily::kBC));
  EXPECT_TRUE(
      mutated->SupportsTextureCompression(CompressedTextureFamily::kETC2));
  EXPECT_FALSE(
      mutated->SupportsTextureCompression(CompressedTextureFamily::kASTC));
  EXPECT_FALSE(
      mutated->SupportsTextureCompression(CompressedTextureFamily::kASTCHDR));

  // ASTC LDR and HDR are distinct families.
  auto astc_hdr = CapabilitiesBuilder()
                      .SetSupportsTextureCompression(
                          CompressedTextureFamily::kASTCHDR, true)
                      .Build();
  EXPECT_FALSE(
      astc_hdr->SupportsTextureCompression(CompressedTextureFamily::kASTC));
  EXPECT_TRUE(
      astc_hdr->SupportsTextureCompression(CompressedTextureFamily::kASTCHDR));
}

TEST(CapabilitiesTest, SupportsFloat16Formats) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_FALSE(defaults->SupportsFloat16Formats());

  auto mutated = CapabilitiesBuilder().SetSupportsFloat16Formats(true).Build();
  EXPECT_TRUE(mutated->SupportsFloat16Formats());
}

TEST(CapabilitiesTest, SupportsNorm16Sampling) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_FALSE(defaults->SupportsNorm16Sampling());
  EXPECT_FALSE(
      defaults->SupportsNorm16LinearFiltering(PixelFormat::kR16UNormInt));

  // Gated independently of the half-float formats.
  auto mutated = CapabilitiesBuilder().SetSupportsNorm16Sampling(true).Build();
  EXPECT_TRUE(mutated->SupportsNorm16Sampling());
  EXPECT_TRUE(
      mutated->SupportsNorm16LinearFiltering(PixelFormat::kR16UNormInt));
  EXPECT_FALSE(mutated->SupportsNorm16LinearFiltering(PixelFormat::kR16Float));
  EXPECT_FALSE(mutated->SupportsFloat16Formats());
}

TEST(CapabilitiesTest, MinUniformAlignment) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_EQ(defaults->GetMinimumUniformAlignment(), 256u);
  auto mutated = CapabilitiesBuilder().SetMinimumUniformAlignment(16).Build();
  EXPECT_EQ(mutated->GetMinimumUniformAlignment(), 16u);
}

TEST(CapabilitiesTest, MaxSamplerAnisotropy) {
  auto defaults = CapabilitiesBuilder().Build();
  EXPECT_EQ(defaults->GetMaxSamplerAnisotropy(), 1u);
  auto mutated = CapabilitiesBuilder().SetMaxSamplerAnisotropy(16).Build();
  EXPECT_EQ(mutated->GetMaxSamplerAnisotropy(), 16u);
}

}  // namespace testing
}  // namespace impeller
