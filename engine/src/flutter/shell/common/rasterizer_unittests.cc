// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#include "flow/surface_frame.h"
#include "flutter/shell/common/rasterizer.h"

#include <atomic>
#include <chrono>
#include <future>
#include <memory>
#include <optional>
#include <string_view>
#include <thread>
#include <utility>

#include "flutter/display_list/dl_builder.h"
#include "flutter/flow/frame_timings.h"
#include "flutter/fml/synchronization/count_down_latch.h"
#include "flutter/fml/time/time_point.h"
#include "flutter/shell/common/thread_host.h"
#include "flutter/testing/testing.h"

#include "third_party/skia/include/core/SkColorSpace.h"
#include "third_party/skia/include/core/SkSurface.h"
#include "third_party/skia/include/gpu/ganesh/GrTypes.h"
#include "third_party/skia/include/gpu/ganesh/SkSurfaceGanesh.h"

#include "gmock/gmock.h"
#if IMPELLER_SUPPORTS_RENDERING
#include "impeller/display_list/aiks_context.h"  // nogncheck
#include "impeller/renderer/testing/mocks.h"
#if IMPELLER_ENABLE_VULKAN
#include "impeller/entity/render_target_cache.h"                // nogncheck
#include "impeller/entity/vk/entity_shaders_vk.h"               // nogncheck
#include "impeller/entity/vk/framebuffer_blend_shaders_vk.h"    // nogncheck
#include "impeller/entity/vk/modern_shaders_vk.h"               // nogncheck
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"  // nogncheck
#include "impeller/renderer/blit_pass.h"
#include "impeller/renderer/command_buffer.h"
#include "impeller/renderer/command_queue.h"
#include "impeller/renderer/context.h"                // nogncheck
#include "impeller/renderer/vk/compute_shaders_vk.h"  // nogncheck
#endif                                                // IMPELLER_ENABLE_VULKAN
#endif  // IMPELLER_SUPPORTS_RENDERING

using testing::_;
using testing::ByMove;
using testing::NiceMock;
using testing::Return;
using testing::ReturnRef;

namespace flutter {
namespace {

constexpr float kDevicePixelRatio = 2.0f;
constexpr int64_t kImplicitViewId = 0;

std::vector<std::unique_ptr<LayerTreeTask>> SingleLayerTreeList(
    int64_t view_id,
    std::unique_ptr<LayerTree> layer_tree,
    float pixel_ratio) {
  std::vector<std::unique_ptr<LayerTreeTask>> tasks;
  tasks.push_back(std::make_unique<LayerTreeTask>(
      view_id, std::move(layer_tree), pixel_ratio));
  return tasks;
}

class MockDelegate : public Rasterizer::Delegate {
 public:
  MOCK_METHOD(void,
              OnFrameRasterized,
              (const FrameTiming& frame_timing),
              (override));
  MOCK_METHOD(fml::Milliseconds, GetFrameBudget, (), (override));
  MOCK_METHOD(fml::TimePoint, GetLatestFrameTargetTime, (), (const, override));
  MOCK_METHOD(const TaskRunners&, GetTaskRunners, (), (const, override));
  MOCK_METHOD(const fml::RefPtr<fml::RasterThreadMerger>,
              GetParentRasterThreadMerger,
              (),
              (const, override));
  MOCK_METHOD(std::shared_ptr<const fml::SyncSwitch>,
              GetIsGpuDisabledSyncSwitch,
              (),
              (const, override));
  MOCK_METHOD(const Settings&, GetSettings, (), (const, override));
  MOCK_METHOD(bool,
              ShouldDiscardLayerTree,
              (int64_t, const flutter::LayerTree&),
              (override));
};

class MockSurface : public Surface {
 public:
  MOCK_METHOD(bool, IsValid, (), (override));
  MOCK_METHOD(std::unique_ptr<SurfaceFrame>,
              AcquireFrame,
              (const DlISize& size),
              (override));
  MOCK_METHOD(DlMatrix, GetRootTransformation, (), (const, override));
  MOCK_METHOD(GrDirectContext*, GetContext, (), (override));
  MOCK_METHOD(std::unique_ptr<GLContextResult>,
              MakeRenderContextCurrent,
              (),
              (override));
  MOCK_METHOD(bool, ClearRenderContext, (), (override));
  MOCK_METHOD(bool, AllowsDrawingWhenGpuDisabled, (), (const, override));
  MOCK_METHOD(std::shared_ptr<impeller::AiksContext>,
              GetAiksContext,
              (),
              (const, override));
};

class MockExternalViewEmbedder : public ExternalViewEmbedder {
 public:
  MOCK_METHOD(DlCanvas*, GetRootCanvas, (), (override));
  MOCK_METHOD(void, CancelFrame, (), (override));
  MOCK_METHOD(
      void,
      BeginFrame,
      (GrDirectContext * context,
       const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger),
      (override));
  MOCK_METHOD(void,
              PrepareFlutterView,
              (DlISize frame_size, double device_pixel_ratio),
              (override));
  MOCK_METHOD(void,
              PrerollCompositeEmbeddedView,
              (int64_t view_id, std::unique_ptr<EmbeddedViewParams> params),
              (override));
  MOCK_METHOD(
      PostPrerollResult,
      PostPrerollAction,
      (const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger),
      (override));
  MOCK_METHOD(DlCanvas*, CompositeEmbeddedView, (int64_t view_id), (override));
  MOCK_METHOD(void,
              SubmitFlutterView,
              (int64_t flutter_view_id,
               GrDirectContext* context,
               const std::shared_ptr<impeller::AiksContext>& aiks_context,
               std::unique_ptr<SurfaceFrame> frame),
              (override));
  MOCK_METHOD(
      void,
      EndFrame,
      (bool should_resubmit_frame,
       const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger),
      (override));
  MOCK_METHOD(bool, SupportsDynamicThreadMerging, (), (override));
};

#if IMPELLER_SUPPORTS_RENDERING
class MockAiksContext : public impeller::AiksContext {
 public:
  MockAiksContext() : impeller::AiksContext(nullptr, nullptr) {}
  MOCK_METHOD(void, ClearRenderTargetCache, (), (const, override));
  MOCK_METHOD(void, ClearCachedTextures, (), (const, override));
};

class MockSnapshotSurfaceProducer : public SnapshotSurfaceProducer {
 public:
  MOCK_METHOD(std::unique_ptr<Surface>, CreateSnapshotSurface, (), (override));
};

#endif  // IMPELLER_SUPPORTS_RENDERING
}  // namespace

TEST(RasterizerTest, create) {
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  EXPECT_TRUE(rasterizer != nullptr);
}

TEST(RasterizerTest, isAiksContextInitialized) {
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  auto rasterizer = std::make_shared<Rasterizer>(delegate);

  EXPECT_TRUE(rasterizer != nullptr);
  std::shared_ptr<SnapshotController::Delegate> snapshot_delegate = rasterizer;

  EXPECT_FALSE(snapshot_delegate->IsAiksContextInitialized());
}

#if IMPELLER_SUPPORTS_RENDERING
TEST(RasterizerTest, GetAiksContextWithoutImpellerContextReturnsNull) {
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  Rasterizer rasterizer(delegate);

  auto& snapshot_delegate =
      static_cast<SnapshotController::Delegate&>(rasterizer);
  EXPECT_EQ(snapshot_delegate.GetAiksContext(), nullptr);
  EXPECT_EQ(snapshot_delegate.CreateHeadlessAiksContext(), nullptr);
}

TEST(RasterizerTest, NotifyLowMemoryWarningClearsImpellerCache) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  ON_CALL(delegate, GetTaskRunners()).WillByDefault(ReturnRef(task_runners));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();

  auto aiks_context = std::make_shared<NiceMock<MockAiksContext>>();
  EXPECT_CALL(*surface, GetAiksContext()).WillRepeatedly(Return(aiks_context));
  EXPECT_CALL(*surface, MakeRenderContextCurrent()).WillRepeatedly([] {
    return std::make_unique<GLContextDefaultResult>(true);
  });
  EXPECT_CALL(*aiks_context, ClearRenderTargetCache()).Times(1);
  EXPECT_CALL(*aiks_context, ClearCachedTextures()).Times(1);

  rasterizer->Setup(std::move(surface));
  rasterizer->NotifyLowMemoryWarning();
}

TEST(RasterizerTest, ClearRenderTargetCacheClearsImpellerCache) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  ON_CALL(delegate, GetTaskRunners()).WillByDefault(ReturnRef(task_runners));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();

  auto aiks_context = std::make_shared<NiceMock<MockAiksContext>>();
  EXPECT_CALL(*surface, GetAiksContext()).WillRepeatedly(Return(aiks_context));
  EXPECT_CALL(*surface, MakeRenderContextCurrent()).WillRepeatedly([] {
    return std::make_unique<GLContextDefaultResult>(true);
  });
  EXPECT_CALL(*aiks_context, ClearRenderTargetCache()).Times(1);
  EXPECT_CALL(*aiks_context, ClearCachedTextures()).Times(1);

  rasterizer->Setup(std::move(surface));
  rasterizer->ClearRenderTargetCache();
}

static void InstallSnapshotBackend(Rasterizer& rasterizer,
                                   std::shared_ptr<impeller::Context> context) {
  std::promise<std::shared_ptr<impeller::Context>> promise;
  promise.set_value(std::move(context));
  rasterizer.SetImpellerContext(
      std::make_shared<impeller::ImpellerContextFuture>(promise.get_future()));
}

TEST(RasterizerTest, SnapshotFailsWhenGLESSnapshotSurfaceCannotBeCreated) {
  NiceMock<MockDelegate> delegate;
  Settings settings;
  settings.enable_impeller = true;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  auto backend = std::make_shared<
      ::testing::StrictMock<impeller::testing::MockImpellerContext>>();
  EXPECT_CALL(*backend, GetBackendType())
      .WillRepeatedly(Return(impeller::Context::BackendType::kOpenGLES));
  Rasterizer rasterizer(delegate);
  InstallSnapshotBackend(rasterizer, backend);
  auto producer = std::make_unique<MockSnapshotSurfaceProducer>();
  EXPECT_CALL(*producer, CreateSnapshotSurface()).WillOnce(Return(nullptr));
  rasterizer.SetSnapshotSurfaceProducer(std::move(producer));
  auto& snapshots = static_cast<SnapshotDelegate&>(rasterizer);
  EXPECT_FALSE(snapshots.MakeImpellerSnapshotSync(
      [](impeller::AiksContext*) {
        ADD_FAILURE() << "Snapshot recording requires a current GLES context";
        return sk_sp<DisplayList>();
      },
      {8, 8}, SnapshotPixelFormat::kDontCare));
}

#if IMPELLER_ENABLE_VULKAN
// The stock Vulkan mock reports fixed buffer sizes and opaque memory handles.
// Snapshots write to mapped staging buffers, so provide CPU backing for those
// allocations while leaving queue, fence, and rendering calls to the mock.
class SnapshotVulkanMemory {
 public:
  static void Install(impeller::ContextVK::Settings& settings) {
    static const bool installed = [&] {
      mock_proc_ = settings.proc_address_callback;
      return true;
    }();
    FML_DCHECK(installed);
    settings.proc_address_callback = GetInstanceProc;
  }

 private:
  static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL
  GetInstanceProc(VkInstance instance, const char* name) {
    if (std::string_view(name) == "vkGetInstanceProcAddr") {
      return reinterpret_cast<PFN_vkVoidFunction>(GetInstanceProc);
    }
    if (std::string_view(name) == "vkGetDeviceProcAddr") {
      return reinterpret_cast<PFN_vkVoidFunction>(GetDeviceProc);
    }
    if (auto function = GetMemoryProc(name)) {
      return function;
    }
    return mock_proc_(instance, name);
  }

  static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL
  GetDeviceProc(VkDevice device, const char* name) {
    if (auto function = GetMemoryProc(name)) {
      return function;
    }
    const auto proc = reinterpret_cast<PFN_vkGetDeviceProcAddr>(
        mock_proc_(nullptr, "vkGetDeviceProcAddr"));
    return proc(device, name);
  }

  static PFN_vkVoidFunction GetMemoryProc(std::string_view name) {
    if (name == "vkCreateBuffer") {
      return reinterpret_cast<PFN_vkVoidFunction>(CreateBuffer);
    }
    if (name == "vkDestroyBuffer") {
      return reinterpret_cast<PFN_vkVoidFunction>(DestroyBuffer);
    }
    if (name == "vkGetBufferMemoryRequirements2" ||
        name == "vkGetBufferMemoryRequirements2KHR") {
      return reinterpret_cast<PFN_vkVoidFunction>(GetBufferMemoryRequirements);
    }
    if (name == "vkAllocateMemory") {
      return reinterpret_cast<PFN_vkVoidFunction>(AllocateMemory);
    }
    if (name == "vkFreeMemory") {
      return reinterpret_cast<PFN_vkVoidFunction>(FreeMemory);
    }
    if (name == "vkMapMemory") {
      return reinterpret_cast<PFN_vkVoidFunction>(MapMemory);
    }
    if (name == "vkUnmapMemory") {
      return reinterpret_cast<PFN_vkVoidFunction>(UnmapMemory);
    }
    if (name == "vkFlushMappedMemoryRanges" ||
        name == "vkInvalidateMappedMemoryRanges") {
      return reinterpret_cast<PFN_vkVoidFunction>(SyncMappedMemoryRanges);
    }
    return nullptr;
  }

  static VKAPI_ATTR VkResult VKAPI_CALL
  CreateBuffer(VkDevice,
               const VkBufferCreateInfo* info,
               const VkAllocationCallbacks*,
               VkBuffer* buffer) {
    *buffer = reinterpret_cast<VkBuffer>(new VkDeviceSize(info->size));
    return VK_SUCCESS;
  }

  static VKAPI_ATTR void VKAPI_CALL
  DestroyBuffer(VkDevice, VkBuffer buffer, const VkAllocationCallbacks*) {
    delete reinterpret_cast<VkDeviceSize*>(buffer);
  }

  static VKAPI_ATTR void VKAPI_CALL
  GetBufferMemoryRequirements(VkDevice,
                              const VkBufferMemoryRequirementsInfo2* info,
                              VkMemoryRequirements2* requirements) {
    requirements->memoryRequirements = {
        .size = *reinterpret_cast<const VkDeviceSize*>(info->buffer),
        .alignment = 16,
        .memoryTypeBits = 1,
    };
  }

  static VKAPI_ATTR VkResult VKAPI_CALL
  AllocateMemory(VkDevice,
                 const VkMemoryAllocateInfo* info,
                 const VkAllocationCallbacks*,
                 VkDeviceMemory* memory) {
    *memory =
        reinterpret_cast<VkDeviceMemory>(new uint8_t[info->allocationSize]);
    return VK_SUCCESS;
  }

  static VKAPI_ATTR void VKAPI_CALL FreeMemory(VkDevice,
                                               VkDeviceMemory memory,
                                               const VkAllocationCallbacks*) {
    delete[] reinterpret_cast<uint8_t*>(memory);
  }

  static VKAPI_ATTR VkResult VKAPI_CALL MapMemory(VkDevice,
                                                  VkDeviceMemory memory,
                                                  VkDeviceSize offset,
                                                  VkDeviceSize,
                                                  VkMemoryMapFlags,
                                                  void** data) {
    *data = reinterpret_cast<uint8_t*>(memory) + offset;
    return VK_SUCCESS;
  }

  static VKAPI_ATTR void VKAPI_CALL UnmapMemory(VkDevice, VkDeviceMemory) {}

  static VKAPI_ATTR VkResult VKAPI_CALL
  SyncMappedMemoryRanges(VkDevice, uint32_t, const VkMappedMemoryRange*) {
    return VK_SUCCESS;
  }

  static inline PFN_vkGetInstanceProcAddr mock_proc_ = nullptr;
};

static std::shared_ptr<impeller::ContextVK> MakeSnapshotVulkanBackend(
    impeller::testing::QueueSubmitCallback submit = {},
    impeller::testing::DeviceWaitIdleCallback wait_idle = {}) {
  return impeller::testing::MockVulkanContextBuilder()
      .SetPhysicalPropertiesCallback(
          [](VkPhysicalDevice, VkPhysicalDeviceProperties* properties) {
            properties->limits.maxFramebufferWidth = 4096;
            properties->limits.maxFramebufferHeight = 4096;
          })
      .SetSettingsCallback([](impeller::ContextVK::Settings& settings) {
        SnapshotVulkanMemory::Install(settings);
        settings.shader_libraries_data = {
            std::make_shared<fml::NonOwnedMapping>(
                impeller_entity_shaders_vk_data,
                impeller_entity_shaders_vk_length),
            std::make_shared<fml::NonOwnedMapping>(
                impeller_modern_shaders_vk_data,
                impeller_modern_shaders_vk_length),
            std::make_shared<fml::NonOwnedMapping>(
                impeller_framebuffer_blend_shaders_vk_data,
                impeller_framebuffer_blend_shaders_vk_length),
            std::make_shared<fml::NonOwnedMapping>(
                impeller_compute_shaders_vk_data,
                impeller_compute_shaders_vk_length),
        };
      })
      .SetQueueSubmitCallback(std::move(submit))
      .SetDeviceWaitIdleCallback(std::move(wait_idle))
      .Build();
}

TEST(RasterizerTest, HeadlessCacheRepeatedSnapshot) {
  using namespace impeller::testing;
  NiceMock<MockDelegate> delegate;
  Settings settings;
  settings.enable_impeller = true;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  std::atomic_size_t idle_count = 0;
  auto backend = MakeSnapshotVulkanBackend({}, [&](VkDevice) {
    ++idle_count;
    return VK_SUCCESS;
  });
  ASSERT_TRUE(backend);
  Rasterizer rasterizer(delegate);
  InstallSnapshotBackend(rasterizer, backend);
  auto& selection = static_cast<SnapshotController::Delegate&>(rasterizer);
  auto& snapshots = static_cast<SnapshotDelegate&>(rasterizer);
  auto cached = selection.CreateHeadlessAiksContext();
  ASSERT_TRUE(cached);
  auto& arena = cached->GetContentContext().GetTransientsDataBuffer();
  std::weak_ptr<impeller::AiksContext> cached_weak = cached;
  const size_t idle_before = idle_count.load();
  DisplayListBuilder builder;
  builder.DrawRect(DlRect::MakeLTRB(1, 1, 6, 6), DlPaint());
  auto list = builder.Build();
  for (int i = 0; i < 2; ++i) {
    const auto slot = arena.GetStateForTest().current_frame;
    auto texture = snapshots.MakeImpellerSnapshotSync(
        [&](impeller::AiksContext* used) {
          EXPECT_EQ(cached.get(), used);
          return list;
        },
        {8, 8}, SnapshotPixelFormat::kDontCare);
    ASSERT_TRUE(texture);
    EXPECT_EQ(arena.GetStateForTest().current_frame,
              (slot + 1) % impeller::kHostBufferArenaSize);
  }
  EXPECT_EQ(idle_count.load(), idle_before);
  cached.reset();
  rasterizer.Teardown();
  EXPECT_TRUE(cached_weak.expired());
  EXPECT_TRUE(selection.CreateHeadlessAiksContext());
  rasterizer.SetImpellerContext(nullptr);
  backend->Shutdown();
}

TEST(RasterizerTest, HeadlessCacheArenaWithPendingFence) {
  using namespace impeller::testing;
  NiceMock<MockDelegate> delegate;
  Settings settings;
  settings.enable_impeller = true;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  MockFence* pending = nullptr;
  bool hold_next_submission = false;
  auto backend = MakeSnapshotVulkanBackend(
      [&](VkQueue, uint32_t, const VkSubmitInfo*, VkFence fence) {
        if (std::exchange(hold_next_submission, false)) {
          pending = reinterpret_cast<MockFence*>(fence);
          pending->SetStatus(impeller::vk::Result::eNotReady);
        }
        return VK_SUCCESS;
      });
  ASSERT_TRUE(backend);
  fml::ScopedCleanupClosure shutdown([&] { backend->Shutdown(); });
  Rasterizer rasterizer(delegate);
  InstallSnapshotBackend(rasterizer, backend);
  auto cached = static_cast<SnapshotController::Delegate&>(rasterizer)
                    .CreateHeadlessAiksContext();
  ASSERT_TRUE(cached);
  auto& arena = cached->GetContentContext().GetTransientsDataBuffer();
  auto backing = arena.GetCurrentBufferForTest();
  auto& snapshots = static_cast<SnapshotDelegate&>(rasterizer);
  DisplayListBuilder builder;
  builder.DrawRect(DlRect::MakeLTRB(1, 1, 6, 6), DlPaint());
  auto list = builder.Build();
  auto take_snapshot = [&] {
    return snapshots.MakeImpellerSnapshotSync(
        [&](impeller::AiksContext*) { return list; }, DlISize{8, 8},
        SnapshotPixelFormat::kDontCare);
  };
  // Always allow the waiter to drain if an assertion ends the test early.
  fml::ScopedCleanupClosure release([&] {
    if (pending) {
      pending->SetStatus(impeller::vk::Result::eSuccess);
    }
  });
  hold_next_submission = true;
  for (size_t i = 0; i < 2 * impeller::kHostBufferArenaSize; ++i) {
    ASSERT_TRUE(take_snapshot());
    ASSERT_NE(pending, nullptr);
  }
  EXPECT_FALSE(backing.expired());
  // After two rotations the original slot has a new buffer, while the
  // unsignaled submission still keeps the original buffer alive.
  EXPECT_NE(backing.lock(), arena.GetCurrentBufferForTest().lock());
  pending->SetStatus(impeller::vk::Result::eSuccess);
  pending = nullptr;
  auto tracker = backend->GetSubmissionTracker();
  const auto id = tracker->LatestSubmission();
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::seconds(5);
  while (tracker->CompletedThrough() < id &&
         std::chrono::steady_clock::now() < deadline) {
    std::this_thread::yield();
  }
  ASSERT_EQ(tracker->CompletedThrough(), id);
  ASSERT_TRUE(take_snapshot());
  EXPECT_TRUE(backing.expired());
}

static void CheckHeadlessReplacement(bool keep_old_context) {
  using namespace impeller::testing;
  NiceMock<MockDelegate> delegate;
  Settings settings;
  settings.enable_impeller = true;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  MockFence* pending = nullptr;
  bool hold_next_submission = false;
  std::weak_ptr<const impeller::DeviceBuffer> backing;
  auto a = MakeSnapshotVulkanBackend(
      [&](VkQueue, uint32_t, const VkSubmitInfo*, VkFence fence) {
        if (std::exchange(hold_next_submission, false)) {
          pending = reinterpret_cast<MockFence*>(fence);
          pending->SetStatus(impeller::vk::Result::eNotReady);
        }
        return VK_SUCCESS;
      },
      [&](VkDevice) {
        if (pending) {
          EXPECT_FALSE(backing.expired()) << "Buffer released before its fence";
          auto* fence = std::exchange(pending, nullptr);
          fence->SetStatus(impeller::vk::Result::eSuccess);
        }
        return VK_SUCCESS;
      });
  auto b = MakeSnapshotVulkanBackend();
  ASSERT_TRUE(a && b);
  Rasterizer rasterizer(delegate);
  InstallSnapshotBackend(rasterizer, a);
  auto& selection = static_cast<SnapshotController::Delegate&>(rasterizer);
  auto old = selection.CreateHeadlessAiksContext();
  ASSERT_TRUE(old);
  auto& arena = old->GetContentContext().GetTransientsDataBuffer();
  auto source = arena.EmplaceUniform(1.f);
  backing = arena.GetCurrentBufferForTest();
  auto command = a->CreateCommandBuffer();
  ASSERT_TRUE(command);
  auto pass = command->CreateBlitPass();
  ASSERT_TRUE(pass);
  impeller::TextureDescriptor desc;
  desc.format = impeller::PixelFormat::kR8G8B8A8UNormInt;
  desc.size = {1, 1};
  auto target = a->GetResourceAllocator()->CreateTexture(desc);
  ASSERT_TRUE(target);
  ASSERT_TRUE(pass->AddCopy(std::move(source), target));
  ASSERT_TRUE(pass->EncodeCommands());
  pass.reset();
  auto done = std::make_shared<fml::ManualResetWaitableEvent>();
  hold_next_submission = true;
  ASSERT_TRUE(a->GetCommandQueue()
                  ->Submit({command},
                           [done](auto status) {
                             EXPECT_EQ(
                                 status,
                                 impeller::CommandBuffer::Status::kCompleted);
                             done->Signal();
                           })
                  .ok());
  ASSERT_NE(pending, nullptr);
  command.reset();
  auto replace_backend = [&] {
    InstallSnapshotBackend(rasterizer, b);
    auto& snapshots = static_cast<SnapshotDelegate&>(rasterizer);
    bool routed_to_b = false;
    snapshots.MakeImpellerSnapshotSync(
        [&](impeller::AiksContext* selected) {
          routed_to_b = selected && selected->GetContext() == b;
          return sk_sp<DisplayList>();
        },
        {8, 8}, SnapshotPixelFormat::kDontCare);
    EXPECT_TRUE(routed_to_b);
  };
  if (keep_old_context) {
    replace_backend();
    EXPECT_FALSE(backing.expired());
  } else {
    old.reset();
  }
  if (keep_old_context) {
    old.reset();
  } else {
    replace_backend();
  }
  ASSERT_FALSE(done->WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));
  EXPECT_TRUE(backing.expired());

  auto next = selection.CreateHeadlessAiksContext();
  ASSERT_TRUE(next);
  EXPECT_EQ(next->GetContext(), b);
  EXPECT_EQ(next, selection.CreateHeadlessAiksContext());
  next.reset();
  rasterizer.SetImpellerContext(nullptr);
  a->Shutdown();
  b->Shutdown();
}

TEST(RasterizerTest, HeadlessCacheReplaceWithPendingFence) {
  CheckHeadlessReplacement(false);
}

TEST(RasterizerTest, HeadlessCacheReplaceWithOutstandingOwner) {
  CheckHeadlessReplacement(true);
}

TEST(RasterizerTest,
     HeadlessSnapshotOwnsContextAcrossCacheEvictionBeforeSubmit) {
  using namespace impeller::testing;
  NiceMock<MockDelegate> delegate;
  Settings settings;
  settings.enable_impeller = true;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  auto backend = MakeSnapshotVulkanBackend();
  ASSERT_TRUE(backend);
  fml::ScopedCleanupClosure shutdown([&] { backend->Shutdown(); });
  Rasterizer rasterizer(delegate);
  InstallSnapshotBackend(rasterizer, backend);
  auto& selection = static_cast<SnapshotController::Delegate&>(rasterizer);
  std::weak_ptr<impeller::AiksContext> selected =
      selection.CreateHeadlessAiksContext();
  ASSERT_FALSE(selected.expired());

  auto command = backend->CreateCommandBuffer();
  ASSERT_TRUE(command);
  impeller::TextureDescriptor desc;
  desc.format = impeller::PixelFormat::kR8G8B8A8UNormInt;
  desc.size = {1, 1};
  auto target = backend->GetResourceAllocator()->CreateTexture(desc);
  ASSERT_TRUE(target);
  auto tracker = backend->GetSubmissionTracker();
  bool submitted = false;
  auto provider = [&](impeller::AiksContext* context) -> sk_sp<DisplayList> {
    auto& arena = context->GetContentContext().GetTransientsDataBuffer();
    auto source = arena.EmplaceUniform(1.f);
    auto backing = arena.GetCurrentBufferForTest();
    EXPECT_EQ(source.GetBuffer(), backing.lock().get());
    auto pass = command->CreateBlitPass();
    if (!pass || !pass->AddCopy(std::move(source), target) ||
        !pass->EncodeCommands()) {
      return nullptr;
    }
    pass.reset();
    const auto last = tracker->LatestSubmission();

    // Drop the cache's reference after recording, before the queue has a
    // submission to track. The snapshot itself must still own its context.
    rasterizer.SetImpellerContext(nullptr);
    EXPECT_EQ(tracker->LatestSubmission(), last);
    EXPECT_FALSE(selected.expired());
    EXPECT_FALSE(backing.expired());
    if (selected.expired() || backing.expired()) {
      return nullptr;
    }
    submitted = backend->GetCommandQueue()->Submit({command}).ok();
    EXPECT_GT(tracker->LatestSubmission(), last);
    DisplayListBuilder builder;
    builder.DrawRect(DlRect::MakeLTRB(1, 1, 6, 6), DlPaint());
    return builder.Build();
  };
  auto& snapshots = static_cast<SnapshotDelegate&>(rasterizer);
  EXPECT_TRUE(snapshots.MakeImpellerSnapshotSync(
      provider, {8, 8}, SnapshotPixelFormat::kDontCare));
  EXPECT_TRUE(submitted);
  EXPECT_TRUE(selected.expired());
  EXPECT_EQ(selection.CreateHeadlessAiksContext(), nullptr);
}

TEST(RasterizerTest, NotifyLowMemoryWarningClearsHeadlessVulkanCaches) {
  using namespace impeller::testing;
  NiceMock<MockDelegate> delegate;
  Settings settings;
  settings.enable_impeller = true;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  auto backend = MakeSnapshotVulkanBackend();
  ASSERT_TRUE(backend);
  fml::ScopedCleanupClosure shutdown([&] { backend->Shutdown(); });
  Rasterizer rasterizer(delegate);
  InstallSnapshotBackend(rasterizer, backend);
  auto& selection = static_cast<SnapshotController::Delegate&>(rasterizer);
  auto cached = selection.CreateHeadlessAiksContext();
  ASSERT_TRUE(cached);

  impeller::TextureDescriptor desc;
  desc.size = {4, 4};
  desc.format = impeller::PixelFormat::kR8G8B8A8UNormInt;
  auto texture = backend->GetResourceAllocator()->CreateTexture(desc);
  ASSERT_TRUE(texture);
  const auto* dummy_key = reinterpret_cast<const DlImage*>(0x1);
  cached->GetContentContext().SetTextureCachingEnabled(true);
  cached->GetContentContext().SetCachedTexture(dummy_key, texture);
  ASSERT_EQ(cached->GetContentContext().GetCachedTexture(dummy_key), texture);
  auto& rt_cache = *static_cast<impeller::RenderTargetCache*>(
      cached->GetContentContext().GetRenderTargetCache().get());
  rt_cache.Start();
  auto rt = rt_cache.CreateOffscreen(*backend, {8, 8}, /*mip_count=*/1);
  ASSERT_TRUE(rt.IsValid());
  rt_cache.End();
  ASSERT_GT(rt_cache.CachedTextureCount(), 0u);

  // No onscreen surface is attached; low-memory cleanup must still purge the
  // cached headless context's transient caches.
  rasterizer.NotifyLowMemoryWarning();
  EXPECT_EQ(cached->GetContentContext().GetCachedTexture(dummy_key), nullptr);
  EXPECT_EQ(rt_cache.CachedTextureCount(), 0u);
}

TEST(RasterizerTest,
     NotifyLowMemoryWarningClearsOnscreenAndHeadlessVulkanCaches) {
  using namespace impeller::testing;
  NiceMock<MockDelegate> delegate;
  Settings settings;
  settings.enable_impeller = true;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  auto backend = MakeSnapshotVulkanBackend();
  ASSERT_TRUE(backend);
  fml::ScopedCleanupClosure shutdown([&] { backend->Shutdown(); });
  Rasterizer rasterizer(delegate);
  InstallSnapshotBackend(rasterizer, backend);
  auto& selection = static_cast<SnapshotController::Delegate&>(rasterizer);
  auto headless = selection.CreateHeadlessAiksContext();
  ASSERT_TRUE(headless);

  auto onscreen = std::make_shared<impeller::AiksContext>(
      backend, impeller::TypographerContextSkia::Make());
  ASSERT_TRUE(onscreen->IsValid());
  ASSERT_NE(onscreen, headless);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  ON_CALL(*surface, GetAiksContext()).WillByDefault(Return(onscreen));
  ON_CALL(*surface, MakeRenderContextCurrent()).WillByDefault([] {
    return std::make_unique<GLContextDefaultResult>(true);
  });
  rasterizer.Setup(std::move(surface));
  ASSERT_EQ(selection.GetAiksContext(), onscreen);
  ASSERT_EQ(selection.CreateHeadlessAiksContext(), headless);

  const auto* dummy_key = reinterpret_cast<const DlImage*>(0x1);
  for (const auto& aiks : {onscreen, headless}) {
    auto& content = aiks->GetContentContext();
    impeller::TextureDescriptor desc;
    desc.size = {4, 4};
    desc.format = impeller::PixelFormat::kR8G8B8A8UNormInt;
    auto texture = backend->GetResourceAllocator()->CreateTexture(desc);
    ASSERT_TRUE(texture);
    content.SetTextureCachingEnabled(true);
    content.SetCachedTexture(dummy_key, texture);
    ASSERT_EQ(content.GetCachedTexture(dummy_key), texture);
    auto& targets = *static_cast<impeller::RenderTargetCache*>(
        content.GetRenderTargetCache().get());
    targets.Start();
    auto target = targets.CreateOffscreen(*backend, {8, 8}, /*mip_count=*/1);
    ASSERT_TRUE(target.IsValid());
    targets.End();
    ASSERT_GT(targets.CachedTextureCount(), 0u);
  }

  // Both contexts are still attached to the rasterizer when the warning
  // arrives.
  rasterizer.NotifyLowMemoryWarning();
  for (const auto& aiks : {onscreen, headless}) {
    SCOPED_TRACE(aiks == onscreen ? "onscreen" : "headless");
    auto& content = aiks->GetContentContext();
    EXPECT_EQ(content.GetCachedTexture(dummy_key), nullptr);
    auto& targets = *static_cast<impeller::RenderTargetCache*>(
        content.GetRenderTargetCache().get());
    EXPECT_EQ(targets.CachedTextureCount(), 0u);
  }
  EXPECT_EQ(selection.GetAiksContext(), onscreen);
  EXPECT_EQ(selection.CreateHeadlessAiksContext(), headless);
}

static void ExpectHeadlessVulkanSnapshot(
    std::unique_ptr<SnapshotSurfaceProducer> producer) {
  NiceMock<MockDelegate> delegate;
  Settings settings;
  settings.enable_impeller = true;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));

  auto vulkan_context = MakeSnapshotVulkanBackend();
  ASSERT_TRUE(vulkan_context);
  fml::ScopedCleanupClosure shutdown([&] { vulkan_context->Shutdown(); });
  ASSERT_EQ(vulkan_context->GetBackendType(),
            impeller::Context::BackendType::kVulkan);
  Rasterizer rasterizer(delegate);
  InstallSnapshotBackend(rasterizer, vulkan_context);

  rasterizer.SetSnapshotSurfaceProducer(std::move(producer));

  bool received_expected_context = false;
  auto& snapshot_delegate = static_cast<SnapshotDelegate&>(rasterizer);
  auto result = snapshot_delegate.MakeImpellerSnapshotSync(
      [&received_expected_context,
       vulkan_context](impeller::AiksContext* aiks_context) {
        received_expected_context =
            aiks_context != nullptr &&
            aiks_context->GetContext() == vulkan_context;
        DisplayListBuilder builder;
        builder.DrawRect(DlRect::MakeLTRB(0, 0, 1, 1), DlPaint());
        return builder.Build();
      },
      DlISize{1, 1}, SnapshotPixelFormat::kDontCare);

  ASSERT_TRUE(result);
  EXPECT_EQ(result->GetSize(), (impeller::ISize{1, 1}));
  EXPECT_TRUE(received_expected_context);
}

TEST(RasterizerTest, SnapshotUsesHeadlessVulkanContextWithoutProducer) {
  ExpectHeadlessVulkanSnapshot(nullptr);
}

TEST(RasterizerTest, SnapshotUsesHeadlessVulkanContextWhenProducerFails) {
  auto producer = std::make_unique<MockSnapshotSurfaceProducer>();
  EXPECT_CALL(*producer, CreateSnapshotSurface()).WillOnce(Return(nullptr));
  ExpectHeadlessVulkanSnapshot(std::move(producer));
}
#endif  // IMPELLER_ENABLE_VULKAN
#endif  // IMPELLER_SUPPORTS_RENDERING

static std::unique_ptr<FrameTimingsRecorder> CreateFinishedBuildRecorder(
    fml::TimePoint timestamp) {
  std::unique_ptr<FrameTimingsRecorder> recorder =
      std::make_unique<FrameTimingsRecorder>();
  recorder->RecordVsync(timestamp, timestamp);
  recorder->RecordBuildStart(timestamp);
  recorder->RecordBuildEnd(timestamp);
  return recorder;
}

static std::unique_ptr<FrameTimingsRecorder> CreateFinishedBuildRecorder() {
  return CreateFinishedBuildRecorder(fml::TimePoint::Now());
}

TEST(RasterizerTest, drawEmptyPipeline) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  ON_CALL(delegate, GetTaskRunners()).WillByDefault(ReturnRef(task_runners));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));
  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
    latch.Signal();
  });
  latch.Wait();
}

TEST(RasterizerTest,
     drawWithExternalViewEmbedderExternalViewEmbedderSubmitFrameCalled) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();

  std::shared_ptr<NiceMock<MockExternalViewEmbedder>> external_view_embedder =
      std::make_shared<NiceMock<MockExternalViewEmbedder>>();
  rasterizer->SetExternalViewEmbedder(external_view_embedder);

  SurfaceFrame::FramebufferInfo framebuffer_info;
  framebuffer_info.supports_readback = true;

  auto surface_frame = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillOnce(Return(true));
  EXPECT_CALL(*surface, AcquireFrame(DlISize()))
      .WillOnce(Return(ByMove(std::move(surface_frame))));
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  EXPECT_CALL(*external_view_embedder,
              BeginFrame(/*context=*/nullptr,
                         /*raster_thread_merger=*/
                         fml::RefPtr<fml::RasterThreadMerger>(nullptr)))
      .Times(1);
  EXPECT_CALL(*external_view_embedder, PrepareFlutterView(
                                           /*frame_size=*/DlISize(),
                                           /*device_pixel_ratio=*/2.0))
      .Times(1);
  EXPECT_CALL(*external_view_embedder,
              SubmitFlutterView(/*flutter_view_id=*/kImplicitViewId, _, _, _))
      .Times(1);
  EXPECT_CALL(
      *external_view_embedder,
      EndFrame(/*should_resubmit_frame=*/false,
               /*raster_thread_merger=*/fml::RefPtr<fml::RasterThreadMerger>(
                   nullptr)))
      .Times(1);

  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(/*root_layer=*/nullptr,
                                                  /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
    latch.Signal();
  });
  latch.Wait();
}

TEST(
    RasterizerTest,
    drawWithExternalViewEmbedderAndThreadMergerNotMergedExternalViewEmbedderSubmitFrameNotCalled) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  std::shared_ptr<NiceMock<MockExternalViewEmbedder>> external_view_embedder =
      std::make_shared<NiceMock<MockExternalViewEmbedder>>();
  rasterizer->SetExternalViewEmbedder(external_view_embedder);
  EXPECT_CALL(*external_view_embedder, SupportsDynamicThreadMerging)
      .WillRepeatedly(Return(true));
  SurfaceFrame::FramebufferInfo framebuffer_info;
  framebuffer_info.supports_readback = true;
  auto surface_frame = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillOnce(Return(true));
  EXPECT_CALL(*surface, AcquireFrame(DlISize()))
      .WillOnce(Return(ByMove(std::move(surface_frame))));
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  EXPECT_CALL(*external_view_embedder, BeginFrame(/*context=*/nullptr,
                                                  /*raster_thread_merger=*/_))
      .Times(1);
  EXPECT_CALL(*external_view_embedder, PrepareFlutterView(
                                           /*frame_size=*/DlISize(),
                                           /*device_pixel_ratio=*/2.0))
      .Times(1);
  EXPECT_CALL(*external_view_embedder,
              SubmitFlutterView(/*flutter_view_id=*/kImplicitViewId, _, _, _))
      .Times(0);
  EXPECT_CALL(*external_view_embedder, EndFrame(/*should_resubmit_frame=*/false,
                                                /*raster_thread_merger=*/_))
      .Times(1);

  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
    latch.Signal();
  });
  latch.Wait();
}

TEST(
    RasterizerTest,
    drawWithExternalViewEmbedderAndThreadsMergedExternalViewEmbedderSubmitFrameCalled) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  fml::MessageLoop::EnsureInitializedForCurrentThread();
  TaskRunners task_runners("test",
                           fml::MessageLoop::GetCurrent().GetTaskRunner(),
                           fml::MessageLoop::GetCurrent().GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());

  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_));

  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();

  std::shared_ptr<NiceMock<MockExternalViewEmbedder>> external_view_embedder =
      std::make_shared<NiceMock<MockExternalViewEmbedder>>();
  rasterizer->SetExternalViewEmbedder(external_view_embedder);

  SurfaceFrame::FramebufferInfo framebuffer_info;
  framebuffer_info.supports_readback = true;

  auto surface_frame = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillOnce(Return(true));
  EXPECT_CALL(*surface, AcquireFrame(DlISize()))
      .WillOnce(Return(ByMove(std::move(surface_frame))));
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));
  EXPECT_CALL(*external_view_embedder, SupportsDynamicThreadMerging)
      .WillRepeatedly(Return(true));

  EXPECT_CALL(*external_view_embedder, BeginFrame(/*context=*/nullptr,
                                                  /*raster_thread_merger=*/_))
      .Times(1);
  EXPECT_CALL(*external_view_embedder, PrepareFlutterView(
                                           /*frame_size=*/DlISize(),
                                           /*device_pixel_ratio=*/2.0))
      .Times(1);
  EXPECT_CALL(*external_view_embedder,
              SubmitFlutterView(/*flutter_view_id=*/kImplicitViewId, _, _, _))
      .Times(1);
  EXPECT_CALL(*external_view_embedder, EndFrame(/*should_resubmit_frame=*/false,
                                                /*raster_thread_merger=*/_))
      .Times(1);

  rasterizer->Setup(std::move(surface));

  auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
  auto layer_tree = std::make_unique<LayerTree>(/*root_layer=*/nullptr,
                                                /*frame_size=*/DlISize());
  auto layer_tree_item = std::make_unique<FrameItem>(
      SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                          kDevicePixelRatio),
      CreateFinishedBuildRecorder());
  PipelineProduceResult result =
      pipeline->Produce().Complete(std::move(layer_tree_item));
  EXPECT_TRUE(result.success);
  ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
  rasterizer->Draw(pipeline);
}

TEST(RasterizerTest,
     drawLastLayerTreeWithThreadsMergedExternalViewEmbedderAndEndFrameCalled) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  fml::MessageLoop::EnsureInitializedForCurrentThread();
  TaskRunners task_runners("test",
                           fml::MessageLoop::GetCurrent().GetTaskRunner(),
                           fml::MessageLoop::GetCurrent().GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());

  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_));

  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();

  std::shared_ptr<NiceMock<MockExternalViewEmbedder>> external_view_embedder =
      std::make_shared<NiceMock<MockExternalViewEmbedder>>();
  rasterizer->SetExternalViewEmbedder(external_view_embedder);

  SurfaceFrame::FramebufferInfo framebuffer_info;
  framebuffer_info.supports_readback = true;

  auto surface_frame1 = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  auto surface_frame2 = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled())
      .WillRepeatedly(Return(true));
  // Prepare two frames for Draw() and DrawLastLayerTrees().
  EXPECT_CALL(*surface, AcquireFrame(DlISize()))
      .WillOnce(Return(ByMove(std::move(surface_frame1))))
      .WillOnce(Return(ByMove(std::move(surface_frame2))));
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));
  EXPECT_CALL(*external_view_embedder, SupportsDynamicThreadMerging)
      .WillRepeatedly(Return(true));

  EXPECT_CALL(*external_view_embedder, BeginFrame(/*context=*/nullptr,
                                                  /*raster_thread_merger=*/_))
      .Times(2);
  EXPECT_CALL(*external_view_embedder, PrepareFlutterView(
                                           /*frame_size=*/DlISize(),
                                           /*device_pixel_ratio=*/2.0))
      .Times(2);
  EXPECT_CALL(*external_view_embedder,
              SubmitFlutterView(/*flutter_view_id=*/kImplicitViewId, _, _, _))
      .Times(2);
  EXPECT_CALL(*external_view_embedder, EndFrame(/*should_resubmit_frame=*/false,
                                                /*raster_thread_merger=*/_))
      .Times(2);

  rasterizer->Setup(std::move(surface));

  auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
  auto layer_tree = std::make_unique<LayerTree>(/*root_layer=*/nullptr,
                                                /*frame_size=*/DlISize());
  auto layer_tree_item = std::make_unique<FrameItem>(
      SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                          kDevicePixelRatio),
      CreateFinishedBuildRecorder());
  PipelineProduceResult result =
      pipeline->Produce().Complete(std::move(layer_tree_item));
  EXPECT_TRUE(result.success);

  // The Draw() will respectively call BeginFrame(), SubmitFlutterView() and
  // EndFrame() one time.
  ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
  rasterizer->Draw(pipeline);

  // The DrawLastLayerTrees() will respectively call BeginFrame(),
  // SubmitFlutterView() and EndFrame() one more time, totally 2 times.
  rasterizer->DrawLastLayerTrees(CreateFinishedBuildRecorder());
}

TEST(RasterizerTest, externalViewEmbedderDoesntEndFrameWhenNoSurfaceIsSet) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);

  std::shared_ptr<NiceMock<MockExternalViewEmbedder>> external_view_embedder =
      std::make_shared<NiceMock<MockExternalViewEmbedder>>();
  rasterizer->SetExternalViewEmbedder(external_view_embedder);

  EXPECT_CALL(
      *external_view_embedder,
      EndFrame(/*should_resubmit_frame=*/false,
               /*raster_thread_merger=*/fml::RefPtr<fml::RasterThreadMerger>(
                   nullptr)))
      .Times(0);

  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
    latch.Signal();
  });
  latch.Wait();
}

TEST(RasterizerTest, externalViewEmbedderDoesntEndFrameWhenNotUsedThisFrame) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  auto is_gpu_disabled_sync_switch =
      std::make_shared<const fml::SyncSwitch>(false);
  ON_CALL(delegate, GetIsGpuDisabledSyncSwitch())
      .WillByDefault(Return(is_gpu_disabled_sync_switch));

  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  std::shared_ptr<NiceMock<MockExternalViewEmbedder>> external_view_embedder =
      std::make_shared<NiceMock<MockExternalViewEmbedder>>();
  rasterizer->SetExternalViewEmbedder(external_view_embedder);
  rasterizer->Setup(std::move(surface));

  EXPECT_CALL(*external_view_embedder, BeginFrame(/*context=*/nullptr,
                                                  /*raster_thread_merger=*/_))
      .Times(0);
  EXPECT_CALL(*external_view_embedder, PrepareFlutterView(
                                           /*frame_size=*/DlISize(),
                                           /*device_pixel_ratio=*/2.0))
      .Times(0);
  EXPECT_CALL(
      *external_view_embedder,
      EndFrame(/*should_resubmit_frame=*/false,
               /*raster_thread_merger=*/fml::RefPtr<fml::RasterThreadMerger>(
                   nullptr)))
      .Times(0);

  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    // Always discard the layer tree.
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(true));
    DrawStatus status = rasterizer->Draw(pipeline);
    EXPECT_EQ(status, DrawStatus::kDone);
    EXPECT_EQ(rasterizer->GetLastDrawStatus(kImplicitViewId),
              DrawSurfaceStatus::kDiscarded);
    latch.Signal();
  });
  latch.Wait();
}

TEST(RasterizerTest, externalViewEmbedderDoesntEndFrameWhenPipelineIsEmpty) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));

  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  std::shared_ptr<NiceMock<MockExternalViewEmbedder>> external_view_embedder =
      std::make_shared<NiceMock<MockExternalViewEmbedder>>();
  rasterizer->SetExternalViewEmbedder(external_view_embedder);
  rasterizer->Setup(std::move(surface));

  EXPECT_CALL(
      *external_view_embedder,
      EndFrame(/*should_resubmit_frame=*/false,
               /*raster_thread_merger=*/fml::RefPtr<fml::RasterThreadMerger>(
                   nullptr)))
      .Times(0);

  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    DrawStatus status = rasterizer->Draw(pipeline);
    EXPECT_EQ(status, DrawStatus::kPipelineEmpty);
    latch.Signal();
  });
  latch.Wait();
}

TEST(RasterizerTest, drawMultipleViewsWithExternalViewEmbedder) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  std::shared_ptr<NiceMock<MockExternalViewEmbedder>> external_view_embedder =
      std::make_shared<NiceMock<MockExternalViewEmbedder>>();
  rasterizer->SetExternalViewEmbedder(external_view_embedder);
  EXPECT_CALL(*external_view_embedder, SupportsDynamicThreadMerging)
      .WillRepeatedly(Return(false));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillOnce(Return(true));
  EXPECT_CALL(*surface, AcquireFrame(DlISize())).Times(2);
  ON_CALL(*surface, AcquireFrame).WillByDefault([](const DlISize& size) {
    SurfaceFrame::FramebufferInfo framebuffer_info;
    framebuffer_info.supports_readback = true;
    return std::make_unique<SurfaceFrame>(
        /*surface=*/
        nullptr, framebuffer_info,
        /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
        /*submit_callback=*/[](const SurfaceFrame&) { return true; },
        /*frame_size=*/DlISize(800, 600));
  });
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  EXPECT_CALL(*external_view_embedder, BeginFrame(/*context=*/nullptr,
                                                  /*raster_thread_merger=*/_))
      .Times(1);
  EXPECT_CALL(*external_view_embedder,
              PrepareFlutterView(/*frame_size=*/DlISize(),
                                 /*device_pixel_ratio=*/1.5))
      .Times(1);
  EXPECT_CALL(*external_view_embedder,
              SubmitFlutterView(/*flutter_view_id=*/0, _, _, _))
      .Times(1);
  EXPECT_CALL(*external_view_embedder,
              PrepareFlutterView(/*frame_size=*/DlISize(),
                                 /*device_pixel_ratio=*/2.0))
      .Times(1);
  EXPECT_CALL(*external_view_embedder,
              SubmitFlutterView(/*flutter_view_id=*/1, _, _, _))
      .Times(1);
  EXPECT_CALL(*external_view_embedder, EndFrame(/*should_resubmit_frame=*/false,
                                                /*raster_thread_merger=*/_))
      .Times(1);

  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    std::vector<std::unique_ptr<LayerTreeTask>> tasks;
    tasks.push_back(std::make_unique<LayerTreeTask>(
        0, std::make_unique<LayerTree>(nullptr, DlISize()), 1.5));
    tasks.push_back(std::make_unique<LayerTreeTask>(
        1, std::make_unique<LayerTree>(nullptr, DlISize()), 2.0));
    auto layer_tree_item = std::make_unique<FrameItem>(
        std::move(tasks), CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
    latch.Signal();
  });
  latch.Wait();
}

TEST(RasterizerTest,
     drawWithGpuEnabledAndSurfaceAllowsDrawingWhenGpuDisabledDoesAcquireFrame) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_));

  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  auto is_gpu_disabled_sync_switch =
      std::make_shared<const fml::SyncSwitch>(false);

  SurfaceFrame::FramebufferInfo framebuffer_info;
  framebuffer_info.supports_readback = true;
  auto surface_frame = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, /*framebuffer_info=*/framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillOnce(Return(true));
  ON_CALL(delegate, GetIsGpuDisabledSyncSwitch())
      .WillByDefault(Return(is_gpu_disabled_sync_switch));
  EXPECT_CALL(delegate, GetIsGpuDisabledSyncSwitch()).Times(0);
  EXPECT_CALL(*surface, AcquireFrame(DlISize()))
      .WillOnce(Return(ByMove(std::move(surface_frame))));
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
    latch.Signal();
  });
  latch.Wait();
}

TEST(
    RasterizerTest,
    drawWithGpuDisabledAndSurfaceAllowsDrawingWhenGpuDisabledDoesAcquireFrame) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  auto is_gpu_disabled_sync_switch =
      std::make_shared<const fml::SyncSwitch>(true);

  SurfaceFrame::FramebufferInfo framebuffer_info;
  framebuffer_info.supports_readback = true;

  auto surface_frame = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, /*framebuffer_info=*/framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillOnce(Return(true));
  ON_CALL(delegate, GetIsGpuDisabledSyncSwitch())
      .WillByDefault(Return(is_gpu_disabled_sync_switch));
  EXPECT_CALL(delegate, GetIsGpuDisabledSyncSwitch()).Times(0);
  EXPECT_CALL(*surface, AcquireFrame(DlISize()))
      .WillOnce(Return(ByMove(std::move(surface_frame))));
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    DrawStatus status = rasterizer->Draw(pipeline);
    EXPECT_EQ(status, DrawStatus::kDone);
    latch.Signal();
  });
  latch.Wait();
}

TEST(
    RasterizerTest,
    drawWithGpuEnabledAndSurfaceDisallowsDrawingWhenGpuDisabledDoesAcquireFrame) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  auto is_gpu_disabled_sync_switch =
      std::make_shared<const fml::SyncSwitch>(false);

  SurfaceFrame::FramebufferInfo framebuffer_info;
  framebuffer_info.supports_readback = true;

  auto surface_frame = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, /*framebuffer_info=*/framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillOnce(Return(false));
  EXPECT_CALL(delegate, GetIsGpuDisabledSyncSwitch())
      .WillOnce(Return(is_gpu_disabled_sync_switch));
  EXPECT_CALL(*surface, AcquireFrame(DlISize()))
      .WillOnce(Return(ByMove(std::move(surface_frame))));
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    DrawStatus status = rasterizer->Draw(pipeline);
    EXPECT_EQ(status, DrawStatus::kDone);
    latch.Signal();
  });
  latch.Wait();
}

TEST(
    RasterizerTest,
    drawWithGpuDisabledAndSurfaceDisallowsDrawingWhenGpuDisabledDoesntAcquireFrame) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_)).Times(0);
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  auto is_gpu_disabled_sync_switch =
      std::make_shared<const fml::SyncSwitch>(true);

  SurfaceFrame::FramebufferInfo framebuffer_info;
  framebuffer_info.supports_readback = true;

  auto surface_frame = std::make_unique<SurfaceFrame>(
      /*surface=*/
      nullptr, /*framebuffer_info=*/framebuffer_info,
      /*encode_callback=*/[](const SurfaceFrame&, DlCanvas*) { return true; },
      /*submit_callback=*/[](const SurfaceFrame&) { return true; },
      /*frame_size=*/DlISize(800, 600));
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillOnce(Return(false));
  EXPECT_CALL(delegate, GetIsGpuDisabledSyncSwitch())
      .WillOnce(Return(is_gpu_disabled_sync_switch));
  EXPECT_CALL(*surface, AcquireFrame(DlISize())).Times(0);
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));

  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    DrawStatus status = rasterizer->Draw(pipeline);
    EXPECT_EQ(status, DrawStatus::kGpuUnavailable);
    latch.Signal();
  });
  latch.Wait();
}

TEST(
    RasterizerTest,
    FrameTimingRecorderShouldStartRecordingRasterTimeBeforeSurfaceAcquireFrame) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));
  EXPECT_CALL(delegate, OnFrameRasterized(_))
      .WillOnce([&](const FrameTiming& frame_timing) {
        fml::TimePoint now = fml::TimePoint::Now();
        fml::TimePoint raster_start =
            frame_timing.Get(FrameTiming::kRasterStart);
        EXPECT_TRUE(now - raster_start < fml::TimeDelta::FromSecondsF(1));
      });

  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  auto is_gpu_disabled_sync_switch =
      std::make_shared<const fml::SyncSwitch>(false);
  ON_CALL(delegate, GetIsGpuDisabledSyncSwitch())
      .WillByDefault(Return(is_gpu_disabled_sync_switch));
  ON_CALL(*surface, AcquireFrame(DlISize())).WillByDefault([] {
    return nullptr;
  });
  EXPECT_CALL(*surface, AcquireFrame(DlISize()));
  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillOnce(Return(ByMove(std::make_unique<GLContextDefaultResult>(true))));
  rasterizer->Setup(std::move(surface));
  fml::AutoResetWaitableEvent latch;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                            kDevicePixelRatio),
        CreateFinishedBuildRecorder());
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    DrawStatus status = rasterizer->Draw(pipeline);
    EXPECT_EQ(status, DrawStatus::kDone);
    EXPECT_EQ(rasterizer->GetLastDrawStatus(kImplicitViewId),
              DrawSurfaceStatus::kFailed);
    latch.Signal();
  });
  latch.Wait();
}

TEST(RasterizerTest,
     drawLayerTreeWithCorrectFrameTimingWhenPipelineIsMoreAvailable) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  ON_CALL(delegate, GetTaskRunners()).WillByDefault(ReturnRef(task_runners));

  fml::AutoResetWaitableEvent latch;
  std::unique_ptr<Rasterizer> rasterizer;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer = std::make_unique<Rasterizer>(delegate);
    latch.Signal();
  });
  latch.Wait();

  auto surface = std::make_unique<NiceMock<MockSurface>>();
  EXPECT_CALL(*surface, AllowsDrawingWhenGpuDisabled())
      .WillRepeatedly(Return(true));
  ON_CALL(*surface, AcquireFrame(DlISize())).WillByDefault([] {
    SurfaceFrame::FramebufferInfo framebuffer_info;
    framebuffer_info.supports_readback = true;
    return std::make_unique<SurfaceFrame>(
        /*surface=*/
        nullptr, framebuffer_info,
        /*encode_callback=*/
        [](const SurfaceFrame&, DlCanvas*) { return true; },
        /*submit_callback=*/[](const SurfaceFrame& frame) { return true; },
        /*frame_size=*/DlISize(800, 600));
  });
  ON_CALL(*surface, MakeRenderContextCurrent()).WillByDefault([] {
    return std::make_unique<GLContextDefaultResult>(true);
  });

  fml::CountDownLatch count_down_latch(2);
  auto first_timestamp = fml::TimePoint::Now();
  auto second_timestamp = first_timestamp + fml::TimeDelta::FromMilliseconds(8);
  std::vector<fml::TimePoint> timestamps = {first_timestamp, second_timestamp};
  int frame_rasterized_count = 0;
  EXPECT_CALL(delegate, OnFrameRasterized(_))
      .Times(2)
      .WillRepeatedly([&](const FrameTiming& frame_timing) {
        EXPECT_EQ(timestamps[frame_rasterized_count],
                  frame_timing.Get(FrameTiming::kVsyncStart));
        EXPECT_EQ(timestamps[frame_rasterized_count],
                  frame_timing.Get(FrameTiming::kBuildStart));
        EXPECT_EQ(timestamps[frame_rasterized_count],
                  frame_timing.Get(FrameTiming::kBuildFinish));
        frame_rasterized_count++;
        count_down_latch.CountDown();
      });

  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer->Setup(std::move(surface));
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    for (int i = 0; i < 2; i++) {
      auto layer_tree = std::make_unique<LayerTree>(
          /*root_layer=*/nullptr, /*frame_size=*/DlISize());
      auto layer_tree_item = std::make_unique<FrameItem>(
          SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                              kDevicePixelRatio),
          CreateFinishedBuildRecorder(timestamps[i]));
      PipelineProduceResult result =
          pipeline->Produce().Complete(std::move(layer_tree_item));
      EXPECT_TRUE(result.success);
      EXPECT_EQ(result.is_first_item, i == 0);
    }
    // Although we only call 'Rasterizer::Draw' once, it will be called twice
    // finally because there are two items in the pipeline.
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
  });
  count_down_latch.Wait();
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer.reset();
    latch.Signal();
  });
  latch.Wait();
}

TEST(RasterizerTest, TeardownFreesResourceCache) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());

  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));

  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  auto context = GrDirectContext::MakeMock(nullptr);
  context->setResourceCacheLimit(0);

  EXPECT_CALL(*surface, MakeRenderContextCurrent())
      .WillRepeatedly([]() -> std::unique_ptr<GLContextResult> {
        return std::make_unique<GLContextDefaultResult>(true);
      });
  EXPECT_CALL(*surface, GetContext()).WillRepeatedly(Return(context.get()));

  rasterizer->Setup(std::move(surface));
  EXPECT_EQ(context->getResourceCacheLimit(), 0ul);

  rasterizer->SetResourceCacheMaxBytes(10000000, false);
  EXPECT_EQ(context->getResourceCacheLimit(), 10000000ul);
  EXPECT_EQ(context->getResourceCachePurgeableBytes(), 0ul);

  int count = 0;
  size_t bytes = 0;
  context->getResourceCacheUsage(&count, &bytes);
  EXPECT_EQ(bytes, 0ul);

  auto image_info =
      SkImageInfo::MakeN32Premul(500, 500, SkColorSpace::MakeSRGB());
  auto sk_surface = SkSurfaces::RenderTarget(context.get(),
                                             skgpu::Budgeted::kYes, image_info);
  EXPECT_TRUE(sk_surface);

  SkPaint paint;
  sk_surface->getCanvas()->drawPaint(paint);
  context->flushAndSubmit(GrSyncCpu::kYes);

  EXPECT_EQ(context->getResourceCachePurgeableBytes(), 0ul);

  sk_surface.reset();

  context->getResourceCacheUsage(&count, &bytes);
  EXPECT_GT(bytes, 0ul);
  EXPECT_GT(context->getResourceCachePurgeableBytes(), 0ul);

  rasterizer->Teardown();
  EXPECT_EQ(context->getResourceCachePurgeableBytes(), 0ul);
}

TEST(RasterizerTest, TeardownClearsRenderContext) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());
  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  ON_CALL(delegate, GetTaskRunners()).WillByDefault(ReturnRef(task_runners));
  auto rasterizer = std::make_unique<Rasterizer>(delegate);
  auto surface = std::make_unique<NiceMock<MockSurface>>();
  bool render_context_is_current = false;
  EXPECT_CALL(*surface, MakeRenderContextCurrent()).WillRepeatedly([&]() {
    render_context_is_current = true;
    return std::make_unique<GLContextDefaultResult>(true);
  });
  EXPECT_CALL(*surface, ClearRenderContext()).WillRepeatedly([&]() {
    render_context_is_current = false;
    return true;
  });

  rasterizer->Setup(std::move(surface));
  EXPECT_TRUE(render_context_is_current);

  rasterizer->Teardown();
  EXPECT_FALSE(render_context_is_current);
}

TEST(RasterizerTest, TeardownNoSurface) {
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform |
                             ThreadHost::Type::kRaster | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());

  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  EXPECT_CALL(delegate, GetTaskRunners())
      .WillRepeatedly(ReturnRef(task_runners));

  auto rasterizer = std::make_unique<Rasterizer>(delegate);

  EXPECT_TRUE(rasterizer);
  rasterizer->Teardown();
}

TEST(RasterizerTest, presentationTimeSetWhenVsyncTargetInFuture) {
  GTEST_SKIP() << "eglPresentationTime is disabled due to "
                  "https://github.com/flutter/flutter/issues/112503";
#if false
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform | ThreadHost::Type::kRaster |
                             ThreadHost::Type::kIo | ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());

  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  ON_CALL(delegate, GetTaskRunners()).WillByDefault(ReturnRef(task_runners));

  fml::AutoResetWaitableEvent latch;
  std::unique_ptr<Rasterizer> rasterizer;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer = std::make_unique<Rasterizer>(delegate);
    latch.Signal();
  });
  latch.Wait();

  const auto millis_16 = fml::TimeDelta::FromMilliseconds(16);
  const auto first_timestamp = fml::TimePoint::Now() + millis_16;
  auto second_timestamp = first_timestamp + millis_16;
  std::vector<fml::TimePoint> timestamps = {first_timestamp, second_timestamp};

  int frames_submitted = 0;
  fml::CountDownLatch submit_latch(2);
  auto surface = std::make_unique<MockSurface>();
  ON_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillByDefault(Return(true));
  ON_CALL(*surface, AcquireFrame(DlISize()))
      .WillByDefault([&] {
        SurfaceFrame::FramebufferInfo framebuffer_info;
        framebuffer_info.supports_readback = true;
        return std::make_unique<SurfaceFrame>(
            /*surface=*/nullptr, framebuffer_info,
            /*submit_callback=*/
            [&](const SurfaceFrame& frame, DlCanvas*) {
              const auto pres_time = *frame.submit_info().presentation_time;
              const auto diff = pres_time - first_timestamp;
              int num_frames_submitted = frames_submitted++;
              EXPECT_EQ(diff.ToMilliseconds(),
                        num_frames_submitted * millis_16.ToMilliseconds());
              submit_latch.CountDown();
              return true;
            },
            /*frame_size=*/DlISize(800, 600));
      });

  ON_CALL(*surface, MakeRenderContextCurrent())
      .WillByDefault(
          [] { return std::make_unique<GLContextDefaultResult>(true); });

  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer->Setup(std::move(surface));
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    for (int i = 0; i < 2; i++) {
      auto layer_tree = std::make_unique<LayerTree>(
          /*root_layer=*/nullptr, /*frame_size=*/DlISize());
      auto layer_tree_item = std::make_unique<FrameItem>(
          SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                             kDevicePixelRatio),
          CreateFinishedBuildRecorder(timestamps[i]));
      PipelineProduceResult result =
          pipeline->Produce().Complete(std::move(layer_tree_item));
      EXPECT_TRUE(result.success);
      EXPECT_EQ(result.is_first_item, i == 0);
    }
    // Although we only call 'Rasterizer::Draw' once, it will be called twice
    // finally because there are two items in the pipeline.
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
  });

  submit_latch.Wait();
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer.reset();
    latch.Signal();
  });
  latch.Wait();
#endif  // false
}

TEST(RasterizerTest, presentationTimeNotSetWhenVsyncTargetInPast) {
  GTEST_SKIP() << "eglPresentationTime is disabled due to "
                  "https://github.com/flutter/flutter/issues/112503";
#if false
  std::string test_name =
      ::testing::UnitTest::GetInstance()->current_test_info()->name();
  ThreadHost thread_host("io.flutter.test." + test_name + ".",
                         ThreadHost::Type::kPlatform | ThreadHost::Type::kRaster |
                             ThreadHost::Type::kIo | ThreadHost::Type::kUi);
  TaskRunners task_runners("test", thread_host.platform_thread->GetTaskRunner(),
                           thread_host.raster_thread->GetTaskRunner(),
                           thread_host.ui_thread->GetTaskRunner(),
                           thread_host.io_thread->GetTaskRunner());

  NiceMock<MockDelegate> delegate;
  Settings settings;
  ON_CALL(delegate, GetSettings()).WillByDefault(ReturnRef(settings));
  ON_CALL(delegate, GetTaskRunners()).WillByDefault(ReturnRef(task_runners));

  fml::AutoResetWaitableEvent latch;
  std::unique_ptr<Rasterizer> rasterizer;
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer = std::make_unique<Rasterizer>(delegate);
    latch.Signal();
  });
  latch.Wait();

  const auto millis_16 = fml::TimeDelta::FromMilliseconds(16);
  const auto first_timestamp = fml::TimePoint::Now() - millis_16;

  fml::CountDownLatch submit_latch(1);
  auto surface = std::make_unique<MockSurface>();
  ON_CALL(*surface, AllowsDrawingWhenGpuDisabled()).WillByDefault(Return(true));
  ON_CALL(*surface, AcquireFrame(DlISize()))
      .WillByDefault([&] {
        SurfaceFrame::FramebufferInfo framebuffer_info;
        framebuffer_info.supports_readback = true;
        return std::make_unique<SurfaceFrame>(
            /*surface=*/nullptr, framebuffer_info,
            /*submit_callback=*/
            [&](const SurfaceFrame& frame, DlCanvas*) {
              const std::optional<fml::TimePoint> pres_time =
                  frame.submit_info().presentation_time;
              EXPECT_EQ(pres_time, std::nullopt);
              submit_latch.CountDown();
              return true;
            },
            /*frame_size=*/DlISize(800, 600));
      });

  ON_CALL(*surface, MakeRenderContextCurrent())
      .WillByDefault(
          [] { return std::make_unique<GLContextDefaultResult>(true); });

  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer->Setup(std::move(surface));
    auto pipeline = std::make_shared<FramePipeline>(/*depth=*/10);
    auto layer_tree = std::make_unique<LayerTree>(
        /*root_layer=*/nullptr, /*frame_size=*/DlISize());
    auto layer_tree_item = std::make_unique<FrameItem>(
        SingleLayerTreeList(kImplicitViewId, std::move(layer_tree),
                           kDevicePixelRatio),
        CreateFinishedBuildRecorder(first_timestamp));
    PipelineProduceResult result =
        pipeline->Produce().Complete(std::move(layer_tree_item));
    EXPECT_TRUE(result.success);
    EXPECT_EQ(result.is_first_item, true);
    ON_CALL(delegate, ShouldDiscardLayerTree).WillByDefault(Return(false));
    rasterizer->Draw(pipeline);
  });

  submit_latch.Wait();
  thread_host.raster_thread->GetTaskRunner()->PostTask([&] {
    rasterizer.reset();
    latch.Signal();
  });
  latch.Wait();
#endif  // false
}

}  // namespace flutter
