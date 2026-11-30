// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <cstdint>
#include <cstdlib>
#include <memory>
#include <vector>

#include "flutter/display_list/dl_builder.h"
#include "flutter/display_list/dl_color.h"
#include "flutter/display_list/dl_paint.h"
#include "flutter/display_list/geometry/dl_path_builder.h"
#include "flutter/impeller/display_list/aiks_unittests.h"
#include "flutter/testing/testing.h"
#include "fml/synchronization/count_down_latch.h"
#include "gtest/gtest.h"
#include "impeller/core/device_buffer.h"
#include "impeller/core/device_buffer_descriptor.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/display_list/aiks_context.h"
#include "impeller/display_list/dl_dispatcher.h"
#include "impeller/entity/contents/uber_sdf_batch.h"
#include "impeller/renderer/command_buffer.h"
#include "impeller/renderer/command_queue.h"

namespace impeller {
namespace testing {

using namespace flutter;

namespace {

std::vector<uint8_t> ReadbackTexture(const std::shared_ptr<Context>& context,
                                     const std::shared_ptr<Texture>& texture) {
  DeviceBufferDescriptor desc;
  desc.size = texture->GetTextureDescriptor().GetByteSizeOfBaseMipLevel();
  desc.readback = true;
  desc.storage_mode = StorageMode::kHostVisible;
  auto device_buffer = context->GetResourceAllocator()->CreateBuffer(desc);
  auto cmd_buffer = context->CreateCommandBuffer();
  auto blit_pass = cmd_buffer->CreateBlitPass();
  blit_pass->AddCopy(texture, device_buffer);
  blit_pass->EncodeCommands();
  auto latch = std::make_shared<fml::CountDownLatch>(1u);
  context->GetCommandQueue()
      ->Submit({cmd_buffer},
               [latch](CommandBuffer::Status status) { latch->CountDown(); })
      .IgnoreError();
  latch->Wait();
  const uint8_t* data = device_buffer->OnGetContents();
  return std::vector<uint8_t>(data, data + desc.size);
}

/// Draws many UberSDF shapes of every type, filled and stroked, under various
/// transforms and opacities, interleaved with batch breakers (non-SDF draws,
/// gradients, clips, save layers and blend mode changes).
sk_sp<DisplayList> MakeSDFScene() {
  DisplayListBuilder builder;
  builder.DrawPaint(DlPaint().setColor(DlColor::RGBA(0.1, 0.1, 0.15, 1.0)));

  const DlColor colors[] = {
      DlColor::RGBA(0.9, 0.2, 0.2, 1.0), DlColor::RGBA(0.2, 0.8, 0.3, 0.7),
      DlColor::RGBA(0.2, 0.4, 0.9, 1.0), DlColor::RGBA(0.9, 0.8, 0.1, 0.5),
      DlColor::RGBA(0.8, 0.3, 0.9, 1.0)};
  const DlStrokeJoin joins[] = {DlStrokeJoin::kMiter, DlStrokeJoin::kBevel,
                                DlStrokeJoin::kRound};

  int i = 0;
  for (int row = 0; row < 8; row++) {
    for (int col = 0; col < 10; col++, i++) {
      DlPaint paint;
      paint.setColor(colors[i % 5]);
      if (i % 3 == 1) {
        paint.setDrawStyle(DlDrawStyle::kStroke);
        paint.setStrokeWidth(1.0f + (i % 4) * 2.5f);
        paint.setStrokeJoin(joins[i % 3]);
      }
      if (row == 5 && col % 4 == 0) {
        paint.setBlendMode(DlBlendMode::kScreen);
      }

      builder.Save();
      builder.Translate(20 + col * 60, 20 + row * 60);
      if (row % 2 == 1) {
        builder.Translate(25, 25);
        builder.Rotate(7.0f * col);
        builder.Translate(-25, -25);
      }
      if (row == 6) {
        builder.Scale(1.0f + col * 0.05f, 1.0f);
      }
      DlRect rect = DlRect::MakeXYWH(0, 0, 50, 40);
      switch (i % 5) {
        case 0:
          builder.DrawCircle(DlPoint(25, 25), 20, paint);
          break;
        case 1:
          builder.DrawRect(rect, paint);
          break;
        case 2:
          builder.DrawOval(rect, paint);
          break;
        case 3:
          builder.DrawRoundRect(DlRoundRect::MakeRectXY(rect, 8, 12), paint);
          break;
        case 4:
          builder.DrawRoundSuperellipse(
              DlRoundSuperellipse::MakeRectRadius(rect, 12), paint);
          break;
      }
      builder.Restore();

      // Batch breakers.
      if (i % 17 == 9) {
        DlPathBuilder path;
        path.MoveTo(DlPoint(col * 60 + 5, row * 60 + 5));
        path.LineTo(DlPoint(col * 60 + 45, row * 60 + 15));
        path.LineTo(DlPoint(col * 60 + 15, row * 60 + 45));
        path.Close();
        builder.DrawPath(path.TakePath(),
                         DlPaint().setColor(DlColor::RGBA(1, 1, 1, 0.6)));
      }
      if (i == 33) {
        builder.Save();
        builder.ClipRect(DlRect::MakeLTRB(100, 0, 400, 600));
      }
      if (i == 55) {
        builder.Restore();
      }
      if (i == 60) {
        DlPaint layer_paint;
        layer_paint.setColor(DlColor::RGBA(0, 0, 0, 0.5));
        builder.SaveLayer(std::nullopt, &layer_paint);
      }
      if (i == 70) {
        builder.Restore();
      }
    }
  }

  // Many overlapping translucent shapes in one long run.
  for (int k = 0; k < 40; k++) {
    builder.DrawCircle(DlPoint(80 + k * 12, 520 + (k % 5) * 6), 18,
                       DlPaint().setColor(DlColor::RGBA(0.2 + 0.02 * k, 0.5,
                                                        0.9 - 0.02 * k, 0.35)));
  }
  return builder.Build();
}

}  // namespace

TEST_P(AiksTest, SDFInstancingMatchesNonInstancedRendering) {
  if (!GetContext()->GetFlags().use_sdfs) {
    GTEST_SKIP() << "Requires SDF rendering.";
  }
  AiksContext renderer(GetContext(), nullptr);
  if (!renderer.GetContentContext().HasUberSDFInstancedPipeline()) {
    GTEST_SKIP() << "Instanced UberSDF pipeline unavailable on this backend.";
  }

  sk_sp<DisplayList> scene = MakeSDFScene();
  const ISize size(640, 600);

  UberSDFInstanceBatch::SetEnabledForTesting(false);
  auto reference = DisplayListToTexture(scene, size, renderer);
  UberSDFInstanceBatch::SetEnabledForTesting(true);
  auto instanced = DisplayListToTexture(scene, size, renderer);
  UberSDFInstanceBatch::SetEnabledForTesting(std::nullopt);
  ASSERT_TRUE(reference && instanced);

  std::vector<uint8_t> a = ReadbackTexture(GetContext(), reference);
  std::vector<uint8_t> b = ReadbackTexture(GetContext(), instanced);
  ASSERT_EQ(a.size(), b.size());

  size_t differing_bytes = 0;
  int max_diff = 0;
  for (size_t j = 0; j < a.size(); j++) {
    int diff = std::abs(static_cast<int>(a[j]) - static_cast<int>(b[j]));
    if (diff != 0) {
      differing_bytes++;
      max_diff = std::max(max_diff, diff);
    }
  }
  FML_LOG(IMPORTANT) << "SDF instancing: " << differing_bytes << " of "
                     << a.size() << " bytes differ, max diff " << max_diff;
  EXPECT_LE(max_diff, 2);
}

}  // namespace testing
}  // namespace impeller
