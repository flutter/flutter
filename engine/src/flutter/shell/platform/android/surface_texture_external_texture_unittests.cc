// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/surface_texture_external_texture.h"

#include <memory>

#include "flutter/display_list/image/dl_image.h"
#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "flutter/shell/platform/android/jni/mock_jni_env.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {
namespace {

using ::testing::_;
using ::testing::AnyNumber;
using ::testing::Return;

constexpr int64_t kTextureId = 1;
constexpr int kGlTextureId = 2;

// Only needs to be non-null.
class FakeDlImage : public DlImage {
 public:
  Type GetImageType() const override { return Type::kSkia; }
  bool isTextureBacked() const override { return false; }
  DlColorSpace GetColorSpace() const override { return DlColorSpace::kSRGB; }
  bool isOpaque() const override { return true; }
  bool isUIThreadSafe() const override { return true; }
  DlISize GetSize() const override { return DlISize(1, 1); }
  size_t GetApproximateByteSize() const override { return sizeof(*this); }
};

// Fakes the GPU work and counts draws.
class TestSurfaceTextureExternalTexture : public SurfaceTextureExternalTexture {
 public:
  explicit TestSurfaceTextureExternalTexture(
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade)
      : SurfaceTextureExternalTexture(kTextureId,
                                      fml::jni::ScopedJavaGlobalRef<jobject>(),
                                      jni_facade) {}

  int draw_count() const { return draw_count_; }
  void set_needs_reprocess(bool value) { needs_reprocess_ = value; }

 private:
  // |SurfaceTextureExternalTexture|
  void ProcessFrame(PaintContext& context, const SkRect& bounds) override {
    if (state_ == AttachmentState::kUninitialized) {
      Attach(kGlTextureId);
    }
    Update();
    dl_image_ = sk_make_sp<FakeDlImage>();
  }

  // |SurfaceTextureExternalTexture|
  void DrawFrame(PaintContext& context,
                 const SkRect& bounds,
                 const DlImageSampling sampling) const override {
    draw_count_++;
  }

  // |SurfaceTextureExternalTexture|
  bool NeedsReprocess(const PaintContext& context,
                      const SkRect& bounds) const override {
    return needs_reprocess_;
  }

  mutable int draw_count_ = 0;
  bool needs_reprocess_ = false;
};

class SurfaceTextureExternalTextureTest : public ::testing::Test {
 public:
  static void SetUpTestSuite() {
    // Creating JNI references requires a JavaVM.
    GetSharedMockJavaVM();
  }

 protected:
  SurfaceTextureExternalTextureTest()
      : jni_(std::make_shared<JNIMock>()),
        texture_(std::make_unique<TestSurfaceTextureExternalTexture>(jni_)) {
    AllowJniCalls();
  }

  void AllowJniCalls() {
    // Report a new frame by default. Tests override this to check the case
    // where there isn't one.
    EXPECT_CALL(*jni_, SurfaceTextureShouldUpdate(_))
        .Times(AnyNumber())
        .WillRepeatedly(Return(true));
    EXPECT_CALL(*jni_, SurfaceTextureAttachToGLContext(_, _))
        .Times(AnyNumber());
    EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(AnyNumber());
    EXPECT_CALL(*jni_, SurfaceTextureGetTransformMatrix(_)).Times(AnyNumber());
    EXPECT_CALL(*jni_, SurfaceTextureDetachFromGLContext(_)).Times(AnyNumber());
  }

  void VerifyAndResetJniCalls() {
    ::testing::Mock::VerifyAndClearExpectations(jni_.get());
    AllowJniCalls();
  }

  void Paint(bool freeze) {
    Texture::PaintContext context;
    // `Paint` is private in `SurfaceTextureExternalTexture`.
    Texture& texture = *texture_;
    texture.Paint(context, DlRect::MakeWH(1, 1), freeze,
                  DlImageSampling::kNearestNeighbor);
  }

  std::shared_ptr<JNIMock> jni_;
  std::unique_ptr<TestSurfaceTextureExternalTexture> texture_;
};

TEST_F(SurfaceTextureExternalTextureTest,
       FrozenProcessesFirstFrameWhenNoImageExists) {
  EXPECT_CALL(*jni_, SurfaceTextureAttachToGLContext(_, kGlTextureId)).Times(1);
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);

  Paint(/*freeze=*/true);
  EXPECT_EQ(texture_->draw_count(), 1);
}

TEST_F(SurfaceTextureExternalTextureTest,
       FrozenDoesNotProcessNewFramesOnceImageExists) {
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);

  Paint(/*freeze=*/true);
  Paint(/*freeze=*/true);
  Paint(/*freeze=*/true);
  EXPECT_EQ(texture_->draw_count(), 3);
}

TEST_F(SurfaceTextureExternalTextureTest, UnfrozenProcessesEveryNewFrame) {
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(3);

  Paint(/*freeze=*/false);
  Paint(/*freeze=*/false);
  Paint(/*freeze=*/false);
}

TEST_F(SurfaceTextureExternalTextureTest,
       UnfrozenDoesNotProcessFrameWithoutNewOne) {
  Paint(/*freeze=*/false);
  VerifyAndResetJniCalls();

  EXPECT_CALL(*jni_, SurfaceTextureShouldUpdate(_))
      .WillRepeatedly(Return(false));
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(0);
  Paint(/*freeze=*/false);
  Paint(/*freeze=*/false);
  EXPECT_EQ(texture_->draw_count(), 3);
}

TEST_F(SurfaceTextureExternalTextureTest,
       UnfrozenProcessesFirstFrameWithoutNewOne) {
  EXPECT_CALL(*jni_, SurfaceTextureShouldUpdate(_))
      .WillRepeatedly(Return(false));
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);

  Paint(/*freeze=*/false);
  EXPECT_EQ(texture_->draw_count(), 1);
}

TEST_F(SurfaceTextureExternalTextureTest,
       UnfrozenProcessesOneFrameAfterContextIsRecreatedWithoutNewOne) {
  Paint(/*freeze=*/false);
  Texture& texture = *texture_;
  texture.OnGrContextDestroyed();
  texture.OnGrContextCreated();
  VerifyAndResetJniCalls();

  EXPECT_CALL(*jni_, SurfaceTextureShouldUpdate(_))
      .WillRepeatedly(Return(false));
  EXPECT_CALL(*jni_, SurfaceTextureAttachToGLContext(_, kGlTextureId)).Times(1);
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);
  Paint(/*freeze=*/false);
  Paint(/*freeze=*/false);
}

TEST_F(SurfaceTextureExternalTextureTest,
       UnfrozenReprocessesFrameWithoutNewOneWhenNeeded) {
  Paint(/*freeze=*/false);
  VerifyAndResetJniCalls();

  EXPECT_CALL(*jni_, SurfaceTextureShouldUpdate(_))
      .WillRepeatedly(Return(false));
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);
  texture_->set_needs_reprocess(true);
  Paint(/*freeze=*/false);
}

TEST_F(SurfaceTextureExternalTextureTest,
       FrozenDoesNotReprocessFrameWhenNeeded) {
  Paint(/*freeze=*/true);
  VerifyAndResetJniCalls();

  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(0);
  texture_->set_needs_reprocess(true);
  Paint(/*freeze=*/true);
}

TEST_F(SurfaceTextureExternalTextureTest, UnfreezingResumesProcessingFrames) {
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);
  Paint(/*freeze=*/false);
  Paint(/*freeze=*/true);
  Paint(/*freeze=*/true);
  VerifyAndResetJniCalls();

  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);
  Paint(/*freeze=*/false);
}

TEST_F(SurfaceTextureExternalTextureTest,
       FrozenProcessesOneFrameAfterContextIsRecreated) {
  Paint(/*freeze=*/true);
  VerifyAndResetJniCalls();

  EXPECT_CALL(*jni_, SurfaceTextureDetachFromGLContext(_)).Times(1);
  Texture& texture = *texture_;
  texture.OnGrContextDestroyed();
  texture.OnGrContextCreated();
  VerifyAndResetJniCalls();

  EXPECT_CALL(*jni_, SurfaceTextureAttachToGLContext(_, kGlTextureId)).Times(1);
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);
  const int draw_count = texture_->draw_count();
  Paint(/*freeze=*/true);
  Paint(/*freeze=*/true);
  EXPECT_EQ(texture_->draw_count(), draw_count + 2);
}

TEST_F(SurfaceTextureExternalTextureTest,
       FrozenProcessesOneFrameWhenContextIsCreatedWithoutBeingDestroyed) {
  Paint(/*freeze=*/true);
  VerifyAndResetJniCalls();

  // Happens if the rasterizer can't make the old context current to destroy it.
  Texture& texture = *texture_;
  texture.OnGrContextCreated();

  EXPECT_CALL(*jni_, SurfaceTextureAttachToGLContext(_, kGlTextureId)).Times(1);
  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(1);
  const int draw_count = texture_->draw_count();
  Paint(/*freeze=*/true);
  Paint(/*freeze=*/true);
  EXPECT_EQ(texture_->draw_count(), draw_count + 2);
}

TEST_F(SurfaceTextureExternalTextureTest, DoesNotProcessFramesWhileDetached) {
  Texture& texture = *texture_;
  texture.OnGrContextDestroyed();

  EXPECT_CALL(*jni_, SurfaceTextureUpdateTexImage(_)).Times(0);
  Paint(/*freeze=*/false);
  Paint(/*freeze=*/true);
  EXPECT_EQ(texture_->draw_count(), 0);
}

}  // namespace
}  // namespace testing
}  // namespace flutter
