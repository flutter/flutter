// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_CONTEXT_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_CONTEXT_D3D12_H_

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "flutter/fml/concurrent_message_loop.h"
#include "flutter/fml/mapping.h"
#include "flutter/fml/unique_fd.h"
#include "impeller/base/backend_cast.h"
#include "impeller/base/thread.h"
#include "impeller/core/gpu_submission_tracker.h"
#include "impeller/core/idle_waiter.h"
#include "impeller/renderer/backend/d3d12/capabilities_d3d12.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/backend/d3d12/descriptor_heap_d3d12.h"
#include "impeller/renderer/capabilities.h"
#include "impeller/renderer/command_buffer.h"
#include "impeller/renderer/command_queue.h"
#include "impeller/renderer/context.h"

namespace impeller {

class AllocatorD3D12;
class CommandPoolD3D12;
class DebugD3D12;
class FenceWaiterD3D12;
class MipmapGeneratorD3D12;
class PipelineLibraryD3D12;
class RootSignatureCacheD3D12;
class SamplerLibraryD3D12;
class ShaderCompilerD3D12;
class ShaderLibraryD3D12;

class ContextD3D12 final : public Context,
                           public BackendCast<ContextD3D12, Context>,
                           public std::enable_shared_from_this<ContextD3D12> {
 public:
  struct Settings {
    std::vector<std::shared_ptr<fml::Mapping>> shader_libraries_data;
    fml::UniqueFD cache_directory;
    /// Render on the software adapter. Deterministic and present on every
    /// Windows install, so tests and CI use it.
    bool use_warp = false;
    /// Turn on the debug layer and report its messages as validation errors.
    bool enable_validation = false;
    bool enable_gpu_tracing = false;
    Flags flags;
    /// An embedder that already owns a device and direct queue passes them
    /// here and the context shares them instead of creating its own.
    ComPtr<ID3D12Device> device;
    ComPtr<ID3D12CommandQueue> command_queue;

    Settings() = default;
    Settings(Settings&&) = default;
    Settings& operator=(Settings&&) = default;
  };

  static std::shared_ptr<ContextD3D12> Create(Settings settings);

  /// Whether a device can be created at all, without keeping one.
  static bool IsAvailable(bool use_warp);

  ~ContextD3D12() override;

  // |Context|
  BackendType GetBackendType() const override;

  // |Context|
  std::string DescribeGpuModel() const override;

  // |Context|
  bool IsValid() const override;

  // |Context|
  const std::shared_ptr<const Capabilities>& GetCapabilities() const override;

  // |Context|
  bool UpdateOffscreenLayerPixelFormat(PixelFormat format) override;

  // |Context|
  std::shared_ptr<Allocator> GetResourceAllocator() const override;

  // |Context|
  std::shared_ptr<ShaderLibrary> GetShaderLibrary() const override;

  // |Context|
  std::shared_ptr<SamplerLibrary> GetSamplerLibrary() const override;

  // |Context|
  std::shared_ptr<PipelineLibrary> GetPipelineLibrary() const override;

  // |Context|
  std::shared_ptr<CommandBuffer> CreateCommandBuffer() const override;

  // |Context|
  std::shared_ptr<CommandQueue> GetCommandQueue() const override;

  // |Context|
  void Shutdown() override;

  // |Context|
  bool EnqueueCommandBuffer(
      std::shared_ptr<CommandBuffer> command_buffer) override;

  // |Context|
  bool FlushCommandBuffers() override;

  // |Context|
  std::shared_ptr<const IdleWaiter> GetIdleWaiter() const override;

  // |Context|
  std::shared_ptr<const GpuSubmissionTracker> GetSubmissionTracker()
      const override;

  // |Context|
  RuntimeStageBackend GetRuntimeStageBackend() const override;

  // |Context|
  void InitializeCommonlyUsedShadersIfNeeded() const override;

  ID3D12Device* GetDevice() const;

  ID3D12CommandQueue* GetQueue() const;

  const ComPtr<ID3D12Device>& GetDeviceHandle() const;

  const std::shared_ptr<CapabilitiesD3D12>& GetCapabilitiesD3D12() const;

  const std::shared_ptr<FenceWaiterD3D12>& GetFenceWaiter() const;

  const std::shared_ptr<CommandPoolD3D12>& GetCommandPool() const;

  const std::shared_ptr<ShaderCompilerD3D12>& GetShaderCompiler() const;

  const std::shared_ptr<RootSignatureCacheD3D12>& GetRootSignatureCache() const;

  const std::shared_ptr<MipmapGeneratorD3D12>& GetMipmapGenerator() const;

  const std::shared_ptr<DebugD3D12>& GetDebug() const;

  const std::shared_ptr<GpuSubmissionTracker>& GetMutableSubmissionTracker()
      const;

  const std::shared_ptr<fml::ConcurrentTaskRunner>& GetWorkerTaskRunner() const;

  DescriptorHeapD3D12& GetRenderTargetViewHeap() const;

  DescriptorHeapD3D12& GetDepthStencilViewHeap() const;

  /// The shader visible heap holding every texture view.
  DescriptorHeapD3D12& GetShaderResourceViewHeap() const;

  /// The shader visible heap holding every sampler.
  DescriptorHeapD3D12& GetSamplerHeap() const;

  void SetDebugName(ID3D12Object* object, std::string_view label) const;

  bool HasValidation() const;

  /// Submits every enqueued command buffer, then blocks until all submitted
  /// command lists have completed.
  void WaitIdle() const;

  /// Hands over the command buffers enqueued since the last flush, oldest
  /// first. The command queue takes them ahead of a direct submission so that
  /// work executes in the order it was recorded.
  std::vector<std::shared_ptr<CommandBuffer>> TakePendingCommandBuffers() const;

 private:
  class IdleWaiterD3D12;

  Settings settings_;
  ComPtr<ID3D12Device> device_;
  ComPtr<ID3D12CommandQueue> queue_;
  std::string device_name_;
  std::shared_ptr<DebugD3D12> debug_;
  std::shared_ptr<CapabilitiesD3D12> capabilities_d3d12_;
  std::shared_ptr<const Capabilities> capabilities_;
  std::unique_ptr<DescriptorHeapD3D12> rtv_heap_;
  std::unique_ptr<DescriptorHeapD3D12> dsv_heap_;
  std::unique_ptr<DescriptorHeapD3D12> srv_heap_;
  std::unique_ptr<DescriptorHeapD3D12> sampler_heap_;
  std::shared_ptr<FenceWaiterD3D12> fence_waiter_;
  std::shared_ptr<CommandPoolD3D12> command_pool_;
  std::shared_ptr<fml::ConcurrentMessageLoop> worker_loop_;
  std::shared_ptr<fml::ConcurrentTaskRunner> worker_task_runner_;
  std::shared_ptr<ShaderCompilerD3D12> shader_compiler_;
  std::shared_ptr<RootSignatureCacheD3D12> root_signature_cache_;
  std::shared_ptr<AllocatorD3D12> allocator_;
  std::shared_ptr<ShaderLibraryD3D12> shader_library_;
  std::shared_ptr<SamplerLibraryD3D12> sampler_library_;
  std::shared_ptr<PipelineLibraryD3D12> pipeline_library_;
  std::shared_ptr<MipmapGeneratorD3D12> mipmap_generator_;
  std::shared_ptr<CommandQueue> command_queue_;
  std::shared_ptr<GpuSubmissionTracker> submission_tracker_ =
      std::make_shared<GpuSubmissionTracker>();
  std::shared_ptr<const IdleWaiter> idle_waiter_;
  mutable Mutex pending_mutex_;
  mutable std::vector<std::shared_ptr<CommandBuffer>> pending_command_buffers_
      IPLR_GUARDED_BY(pending_mutex_);
  bool is_valid_ = false;

  explicit ContextD3D12(Settings settings);

  bool Setup();

  /// Submits the enqueued command buffers as one batch.
  bool SubmitPendingCommandBuffers() const;

  // |Context|
  bool FinishQueue() override;

  ContextD3D12(const ContextD3D12&) = delete;
  ContextD3D12& operator=(const ContextD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_CONTEXT_D3D12_H_
