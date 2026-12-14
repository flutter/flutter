// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <algorithm>
#include <memory>
#include <string>
#include <vector>

#include "flutter/testing/testing.h"  // IWYU pragma: keep
#include "gtest/gtest.h"
#include "impeller/core/formats.h"
#include "impeller/renderer/backend/vulkan/surface_context_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/transients_cache_vk.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"

namespace impeller {
namespace testing {

namespace {

TextureDescriptor DescriptorFor(
    ISize size,
    PixelFormat format = PixelFormat::kR8G8B8A8UNormInt) {
  TextureDescriptor desc;
  desc.format = format;
  desc.size = size;
  desc.storage_mode = StorageMode::kDevicePrivate;
  desc.usage = TextureUsage::kRenderTarget;
  return desc;
}

}  // namespace

TEST(TransientsCacheVKTest, SameSizeAndFormatShareOneSet) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);

  auto a =
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  auto b =
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  ASSERT_NE(a, nullptr);
  EXPECT_EQ(a, b);
  EXPECT_EQ(cache.GetEntryCountForTesting(), 1u);

  // The textures are made once, by whichever render target asks first.
  EXPECT_EQ(a->GetMSAATexture(), b->GetMSAATexture());
  EXPECT_EQ(a->GetDepthStencilTexture(), b->GetDepthStencilTexture());
}

TEST(TransientsCacheVKTest, KeysOnSizeFormatAndMSAA) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);

  auto base =
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  EXPECT_NE(
      cache.GetTransients(DescriptorFor({200, 100}), TransientsMSAA::kEnabled),
      base);
  EXPECT_NE(cache.GetTransients(
                DescriptorFor({100, 100}, PixelFormat::kB8G8R8A8UNormInt),
                TransientsMSAA::kEnabled),
            base);
  auto no_msaa =
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kDisabled);
  EXPECT_NE(no_msaa, base);
  EXPECT_FALSE(no_msaa->IsMSAAEnabled());
  EXPECT_EQ(cache.GetEntryCountForTesting(), 4u);
}

TEST(TransientsCacheVKTest, IgnoresDescriptorFieldsTheSetDoesNotDependOn) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);

  auto desc = DescriptorFor({100, 100});
  auto a = cache.GetTransients(desc, TransientsMSAA::kEnabled);
  desc.compression_type = CompressionType::kLossy;
  desc.mip_count = 2u;
  EXPECT_EQ(cache.GetTransients(desc, TransientsMSAA::kEnabled), a);
}

TEST(TransientsCacheVKTest, EvictsTheLeastRecentlyRequestedSet) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);

  std::weak_ptr<SwapchainTransientsVK> first =
      cache.GetTransients(DescriptorFor({1, 1}), TransientsMSAA::kEnabled);
  std::weak_ptr<SwapchainTransientsVK> second =
      cache.GetTransients(DescriptorFor({2, 2}), TransientsMSAA::kEnabled);
  for (int i = 3; i <= static_cast<int>(TransientsCacheVK::kMaxEntries); i++) {
    cache.GetTransients(DescriptorFor({i, i}), TransientsMSAA::kEnabled);
  }
  // Touch the first so the second is now the oldest.
  cache.GetTransients(DescriptorFor({1, 1}), TransientsMSAA::kEnabled);
  EXPECT_EQ(cache.GetEntryCountForTesting(), TransientsCacheVK::kMaxEntries);

  cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  EXPECT_EQ(cache.GetEntryCountForTesting(), TransientsCacheVK::kMaxEntries);
  EXPECT_FALSE(first.expired());
  EXPECT_TRUE(second.expired());
}

TEST(TransientsCacheVKTest, DropsASetNothingHasRequestedForAWhile) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);

  // The size a resize left behind, and one a render target still holds.
  std::weak_ptr<SwapchainTransientsVK> stale =
      cache.GetTransients(DescriptorFor({1, 1}), TransientsMSAA::kEnabled);
  auto held =
      cache.GetTransients(DescriptorFor({2, 2}), TransientsMSAA::kEnabled);

  auto busy =
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  for (uint64_t i = 2; i < TransientsCacheVK::kMaxIdleRequests; i++) {
    EXPECT_EQ(cache.GetTransients(DescriptorFor({100, 100}),
                                  TransientsMSAA::kEnabled),
              busy);
  }
  // `stale` is exactly at the limit, `held` one request short of it.
  EXPECT_EQ(cache.GetEntryCountForTesting(), 3u);
  EXPECT_FALSE(stale.expired());

  EXPECT_EQ(
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled),
      busy);
  EXPECT_EQ(cache.GetEntryCountForTesting(), 2u);
  EXPECT_TRUE(stale.expired());

  EXPECT_EQ(
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled),
      busy);
  EXPECT_EQ(cache.GetEntryCountForTesting(), 1u);
  // Dropped from the cache, but its holder keeps it.
  EXPECT_NE(held->GetMSAATexture(), nullptr);
  EXPECT_NE(
      cache.GetTransients(DescriptorFor({2, 2}), TransientsMSAA::kEnabled),
      held);
}

TEST(TransientsCacheVKTest, SetsRequestedInTurnAreNeverIdle) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);

  const int sizes = static_cast<int>(TransientsCacheVK::kMaxEntries);
  std::vector<std::shared_ptr<SwapchainTransientsVK>> first;
  for (int i = 1; i <= sizes; i++) {
    first.push_back(
        cache.GetTransients(DescriptorFor({i, i}), TransientsMSAA::kEnabled));
  }
  for (uint64_t frame = 0; frame < TransientsCacheVK::kMaxIdleRequests;
       frame++) {
    for (int i = 1; i <= sizes; i++) {
      EXPECT_EQ(
          cache.GetTransients(DescriptorFor({i, i}), TransientsMSAA::kEnabled),
          first[i - 1]);
    }
  }
  EXPECT_EQ(cache.GetEntryCountForTesting(), TransientsCacheVK::kMaxEntries);
}

TEST(TransientsCacheVKTest, ClearKeepsSetsInUseAlive) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);

  auto held =
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  std::weak_ptr<SwapchainTransientsVK> idle =
      cache.GetTransients(DescriptorFor({200, 200}), TransientsMSAA::kEnabled);
  auto msaa = held->GetMSAATexture();

  cache.Clear();
  EXPECT_EQ(cache.GetEntryCountForTesting(), 0u);
  EXPECT_TRUE(idle.expired());
  EXPECT_EQ(held->GetMSAATexture(), msaa);

  // The next request makes a new set rather than reviving the old one.
  EXPECT_NE(
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled),
      held);
}

TEST(TransientsCacheVKTest, ContextSharesTheCacheAndClearsIt) {
  auto const context = MockVulkanContextBuilder().Build();

  auto a = context->GetSwapchainTransients(DescriptorFor({100, 100}),
                                           TransientsMSAA::kEnabled);
  ASSERT_NE(a, nullptr);
  EXPECT_EQ(context->GetSwapchainTransients(DescriptorFor({100, 100}),
                                            TransientsMSAA::kEnabled),
            a);

  std::weak_ptr<SwapchainTransientsVK> weak = a;
  a.reset();
  context->ClearCachedTransients();
  EXPECT_TRUE(weak.expired());
}

TEST(TransientsCacheVKTest, RefusesAnEmptySize) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);
  EXPECT_EQ(
      cache.GetTransients(DescriptorFor({0, 100}), TransientsMSAA::kEnabled),
      nullptr);
  EXPECT_EQ(cache.GetEntryCountForTesting(), 0u);
}

TEST(TransientsCacheVKTest, KeepsASetRequestedOnTheIdleBoundary) {
  auto const context = MockVulkanContextBuilder().Build();
  TransientsCacheVK cache(context);
  auto const a =
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  // Other requests, up to the point where `a` would be pruned as idle.
  for (uint64_t i = 0; i < TransientsCacheVK::kMaxIdleRequests; ++i) {
    cache.GetTransients(DescriptorFor({200, 200}), TransientsMSAA::kEnabled);
  }
  EXPECT_EQ(
      cache.GetTransients(DescriptorFor({100, 100}), TransientsMSAA::kEnabled),
      a);
}

TEST(TransientsCacheVKTest, SurfaceContextForwardsClearToItsParent) {
  auto const context = MockVulkanContextBuilder().Build();
  auto const surface_context = context->CreateSurfaceContext();
  ASSERT_NE(surface_context, nullptr);
  std::weak_ptr<SwapchainTransientsVK> weak = context->GetSwapchainTransients(
      DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  ASSERT_FALSE(weak.expired());
  surface_context->ClearCachedTransients();
  EXPECT_TRUE(weak.expired());
}

TEST(TransientsCacheVKTest, SwapchainTeardownClearsTheParentsCache) {
  auto const context = MockVulkanContextBuilder().Build();
  auto const surface_context = context->CreateSurfaceContext();
  ASSERT_NE(surface_context, nullptr);
  std::weak_ptr<SwapchainTransientsVK> weak = context->GetSwapchainTransients(
      DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  ASSERT_FALSE(weak.expired());
  surface_context->TeardownSwapchain();
  EXPECT_TRUE(weak.expired());
}

TEST(TransientsCacheVKTest, ShutdownReleasesTheCache) {
  auto const context = MockVulkanContextBuilder().Build();
  std::weak_ptr<SwapchainTransientsVK> weak = context->GetSwapchainTransients(
      DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
  ASSERT_FALSE(weak.expired());
  context->Shutdown();
  EXPECT_TRUE(weak.expired());
  EXPECT_EQ(context->GetSwapchainTransients(DescriptorFor({100, 100}),
                                            TransientsMSAA::kEnabled),
            nullptr);
}

TEST(TransientsCacheVKTest, DestroyingTheContextFreesTheCachedSets) {
  std::shared_ptr<std::vector<std::string>> functions;
  {
    auto const context = MockVulkanContextBuilder().Build();
    functions = GetMockVulkanFunctions(context->GetDevice());
    auto const transients = context->GetSwapchainTransients(
        DescriptorFor({100, 100}), TransientsMSAA::kEnabled);
    ASSERT_NE(transients, nullptr);
    ASSERT_NE(transients->GetMSAATexture(), nullptr);
    ASSERT_NE(transients->GetDepthStencilTexture(), nullptr);
    // No `Shutdown`, as on the embedder path. Destroying the context alone
    // must free the cached set; the images hold the device, so one left
    // behind would also keep the device from being destroyed.
  }
  auto const device_destroyed =
      std::find(functions->begin(), functions->end(), "vkDestroyDevice");
  ASSERT_NE(device_destroyed, functions->end());
  auto const created =
      std::count(functions->begin(), functions->end(), "vkCreateImage");
  EXPECT_GE(created, 2);
  EXPECT_EQ(std::count(functions->begin(), device_destroyed, "vkDestroyImage"),
            created);
}

}  // namespace testing
}  // namespace impeller
