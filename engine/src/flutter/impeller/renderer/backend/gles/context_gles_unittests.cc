// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "flutter/fml/mapping.h"
#include "flutter/testing/testing.h"  // IWYU pragma: keep
#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include "impeller/renderer/backend/gles/context_gles.h"
#include "impeller/renderer/backend/gles/reactor_gles.h"
#include "impeller/renderer/backend/gles/test/mock_gles.h"

namespace impeller {
namespace testing {

namespace {

using ::testing::_;
using ::testing::ElementsAre;
using ::testing::IsEmpty;
using ::testing::NiceMock;
using ::testing::UnorderedElementsAre;

class TestWorker final : public ReactorGLES::Worker {
 public:
  bool CanReactorReactOnCurrentThreadNow(
      const ReactorGLES& reactor) const override {
    return true;
  }
};

std::shared_ptr<ContextGLES> CreateContext() {
  return ContextGLES::Create(Flags{},
                             std::make_unique<ProcTableGLES>(kMockResolverGLES),
                             std::vector<std::shared_ptr<fml::Mapping>>{},
                             /*enable_gpu_tracing=*/false);
}

}  // namespace

TEST(ContextGLESTest, ClearCachedTransientsDeletesReleasedHandlesAndFlushes) {
  auto mock_gles_impl = std::make_unique<NiceMock<MockGLESImpl>>();
  std::vector<std::string> calls;
  ON_CALL(*mock_gles_impl, DeleteTextures(_, _))
      .WillByDefault([&](GLsizei size, const GLuint* textures) {
        calls.push_back("delete");
      });
  ON_CALL(*mock_gles_impl, Flush()).WillByDefault([&]() {
    calls.push_back("flush");
  });
  std::shared_ptr<MockGLES> mock_gles =
      MockGLES::Init(std::move(mock_gles_impl));
  auto worker = std::make_shared<TestWorker>();
  auto context = CreateContext();
  ASSERT_TRUE(context);
  context->AddReactorWorker(worker);

  HandleGLES handle = context->GetReactor()->CreateHandle(HandleType::kTexture);
  context->GetReactor()->CollectHandle(handle);
  ASSERT_THAT(calls, IsEmpty());

  static_cast<Context&>(*context).ClearCachedTransients();

  EXPECT_THAT(calls, ElementsAre("delete", "flush"));
}

TEST(ContextGLESTest, ClearCachedTransientsLeavesHandlesOfOtherThreads) {
  auto mock_gles_impl = std::make_unique<NiceMock<MockGLESImpl>>();
  std::vector<std::string> deleted;
  ON_CALL(*mock_gles_impl, DeleteTextures(_, _))
      .WillByDefault([&](GLsizei size, const GLuint* textures) {
        deleted.push_back("texture");
      });
  ON_CALL(*mock_gles_impl, DeleteFramebuffers(_, _))
      .WillByDefault([&](GLsizei size, const GLuint* framebuffers) {
        deleted.push_back("framebuffer");
      });
  std::shared_ptr<MockGLES> mock_gles =
      MockGLES::Init(std::move(mock_gles_impl));
  auto worker = std::make_shared<TestWorker>();
  auto context = CreateContext();
  ASSERT_TRUE(context);
  context->AddReactorWorker(worker);

  Context& context_base = *context;
  auto reactor = context->GetReactor();
  HandleGLES texture = reactor->CreateHandle(HandleType::kTexture);
  HandleGLES framebuffer = reactor->CreateHandle(HandleType::kFrameBuffer);
  reactor->CollectHandle(texture);
  reactor->CollectHandle(framebuffer);

  std::thread thread([&] { context_base.ClearCachedTransients(); });
  thread.join();
  EXPECT_THAT(deleted, IsEmpty());

  context_base.ClearCachedTransients();
  EXPECT_THAT(deleted, UnorderedElementsAre("texture", "framebuffer"));
}

}  // namespace testing
}  // namespace impeller
