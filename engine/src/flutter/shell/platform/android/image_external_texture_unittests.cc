// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/image_external_texture.h"

#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "flutter/shell/platform/android/jni/mock_jni_env.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

class CountingImageExternalTexture : public ImageExternalTexture {
 public:
  CountingImageExternalTexture()
      : ImageExternalTexture(/*id=*/1,
                             fml::jni::ScopedJavaGlobalRef<jobject>(),
                             std::make_shared<JNIMock>(),
                             ImageLifecycle::kReset) {}

  int processed_frames = 0;

 private:
  void ProcessFrame(PaintContext& context, const SkRect& bounds) override {
    processed_frames++;
  }

  void Attach(PaintContext& context) override {
    state_ = AttachmentState::kAttached;
  }

  void Detach() override {}
};

void Paint(Texture& texture, uint64_t frame_id, bool freeze = false) {
  Texture::PaintContext context{.frame_id = frame_id};
  texture.Paint(context, DlRect::MakeWH(1, 1), freeze,
                DlImageSampling::kLinear);
}

}  // namespace

class ImageExternalTextureTest : public ::testing::Test {
 public:
  static void SetUpTestSuite() {
    // Creating JNI references requires a JavaVM.
    GetSharedMockJavaVM();
  }
};

TEST_F(ImageExternalTextureTest, ProcessesOneImagePerFrame) {
  CountingImageExternalTexture texture;

  Paint(texture, /*frame_id=*/1);
  Paint(texture, /*frame_id=*/1);
  EXPECT_EQ(texture.processed_frames, 1);

  Paint(texture, /*frame_id=*/2);
  EXPECT_EQ(texture.processed_frames, 2);
}

TEST_F(ImageExternalTextureTest, FrozenPaintDoesNotConsumeTheFrame) {
  CountingImageExternalTexture texture;

  Paint(texture, /*frame_id=*/1, /*freeze=*/true);
  EXPECT_EQ(texture.processed_frames, 0);

  Paint(texture, /*frame_id=*/1);
  EXPECT_EQ(texture.processed_frames, 1);
}

TEST_F(ImageExternalTextureTest, AlwaysProcessesOutsideOfAFrame) {
  CountingImageExternalTexture texture;

  Paint(texture, /*frame_id=*/0);
  Paint(texture, /*frame_id=*/0);
  EXPECT_EQ(texture.processed_frames, 2);
}

TEST_F(ImageExternalTextureTest, PaintOutsideOfAFrameDoesNotForgetTheFrame) {
  CountingImageExternalTexture texture;

  Paint(texture, /*frame_id=*/1);
  Paint(texture, /*frame_id=*/0);
  EXPECT_EQ(texture.processed_frames, 2);

  Paint(texture, /*frame_id=*/1);
  EXPECT_EQ(texture.processed_frames, 2);
}

}  // namespace testing
}  // namespace flutter
