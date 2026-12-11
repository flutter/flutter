// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <fuchsia/sysmem2/cpp/fidl.h>
#include <fuchsia/ui/composition/cpp/fidl.h>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/fuchsia/flutter/software_surface.h"
#include "flutter/shell/platform/fuchsia/flutter/vulkan_surface.h"
#include "flutter/vulkan/vulkan_provider.h"
#include "gtest/gtest.h"
#include "third_party/skia/include/core/SkSize.h"
#include "third_party/skia/include/gpu/ganesh/GrDirectContext.h"
#include "third_party/skia/include/gpu/ganesh/mock/GrMockTypes.h"

namespace flutter_runner::testing {
namespace {

class FakeVulkanProvider : public vulkan::VulkanProvider {
 public:
  const vulkan::VulkanProcTable& vk() override { FML_UNREACHABLE(); }
  const vulkan::VulkanHandle<VkDevice>& vk_device() override {
    FML_UNREACHABLE();
  }
};

}  // namespace

TEST(VulkanSurfaceTest, UnboundFlatlandAllocatorReturnsInvalidSurface) {
  FakeVulkanProvider vulkan_provider;
  fuchsia::sysmem2::AllocatorSyncPtr sysmem_allocator;
  fuchsia::ui::composition::AllocatorPtr flatland_allocator;
  ASSERT_FALSE(flatland_allocator.is_bound());

  sk_sp<GrDirectContext> gr_context = GrDirectContext::MakeMock(nullptr);
  ASSERT_NE(gr_context, nullptr);

  VulkanSurface surface(vulkan_provider, sysmem_allocator, flatland_allocator,
                        gr_context, SkISize::Make(100, 100));
  EXPECT_FALSE(surface.IsValid());
  EXPECT_EQ(surface.GetSize(), SkISize::Make(0, 0));
  EXPECT_EQ(surface.GetSkiaSurface(), nullptr);
}

TEST(SoftwareSurfaceTest, UnboundFlatlandAllocatorReturnsInvalidSurface) {
  fuchsia::sysmem2::AllocatorSyncPtr sysmem_allocator;
  fuchsia::ui::composition::AllocatorPtr flatland_allocator;
  ASSERT_FALSE(flatland_allocator.is_bound());

  SoftwareSurface surface(sysmem_allocator, flatland_allocator,
                          SkISize::Make(100, 100));
  EXPECT_FALSE(surface.IsValid());
  EXPECT_EQ(surface.GetSize(), SkISize::Make(0, 0));
  EXPECT_EQ(surface.GetSkiaSurface(), nullptr);
}

}  // namespace flutter_runner::testing
