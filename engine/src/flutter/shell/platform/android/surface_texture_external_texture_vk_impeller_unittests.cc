// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/surface_texture_external_texture_vk_impeller.h"

#include <limits>

#include "gtest/gtest.h"

namespace flutter {
namespace testing {

TEST(SurfaceTextureExternalTextureVKImpeller, ComputeTextureSizeAppliesScale) {
  const DlRect bounds = DlRect::MakeXYWH(10, 20, 100, 50);
  const DlMatrix matrix = DlMatrix::MakeScale({2.0f, 3.0f, 1.0f});

  EXPECT_EQ(SurfaceTextureExternalTextureVKImpeller::ComputeTextureSize(bounds,
                                                                        matrix),
            impeller::ISize(200, 150));
}

// Regression test for https://github.com/flutter/flutter/issues/197775.
//
// A texture laid out at exactly 505x892 physical pixels must keep that size
// under any fractional scroll offset. Previously, floating point error in the
// transformed bounds was truncated, so the size alternated between 891 and 892
// pixels and the intermediate texture was reallocated on every flip.
TEST(SurfaceTextureExternalTextureVKImpeller,
     ComputeTextureSizeIsStableUnderFractionalTranslation) {
  const float dpr = 2.625f;
  const DlRect bounds = DlRect::MakeWH(505.0f / dpr, 892.0f / dpr);

  for (int i = 0; i < 2000; i++) {
    const float scroll_offset = i * 0.37f;
    const DlMatrix matrix =
        DlMatrix::MakeScale({dpr, dpr, 1.0f})
            .Translate({0.0f, 100.0f - scroll_offset, 0.0f});

    ASSERT_EQ(SurfaceTextureExternalTextureVKImpeller::ComputeTextureSize(
                  bounds, matrix),
              impeller::ISize(505, 892))
        << "at scroll offset " << scroll_offset;
  }
}

TEST(SurfaceTextureExternalTextureVKImpeller,
     ComputeTextureSizeIsEmptyForNonFiniteBounds) {
  const DlRect bounds = DlRect::MakeWH(100, 50);
  const float nan = std::numeric_limits<float>::quiet_NaN();
  const float inf = std::numeric_limits<float>::infinity();

  EXPECT_EQ(SurfaceTextureExternalTextureVKImpeller::ComputeTextureSize(
                bounds, DlMatrix::MakeScale({nan, 1.0f, 1.0f})),
            impeller::ISize());
  EXPECT_EQ(SurfaceTextureExternalTextureVKImpeller::ComputeTextureSize(
                bounds, DlMatrix::MakeTranslation({inf, 0.0f, 0.0f})),
            impeller::ISize());
}

}  // namespace testing
}  // namespace flutter
