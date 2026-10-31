// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/context_d3d12.h"

#include <algorithm>
#include <thread>

#include "flutter/fml/platform/win/wstring_conversion.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/allocator_d3d12.h"
#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/command_pool_d3d12.h"
#include "impeller/renderer/backend/d3d12/command_queue_d3d12.h"
#include "impeller/renderer/backend/d3d12/debug_d3d12.h"
#include "impeller/renderer/backend/d3d12/fence_waiter_d3d12.h"
#include "impeller/renderer/backend/d3d12/mipmap_generator_d3d12.h"
#include "impeller/renderer/backend/d3d12/pipeline_library_d3d12.h"
#include "impeller/renderer/backend/d3d12/root_signature_d3d12.h"
#include "impeller/renderer/backend/d3d12/sampler_library_d3d12.h"
#include "impeller/renderer/backend/d3d12/shader_compiler_d3d12.h"
#include "impeller/renderer/backend/d3d12/shader_library_d3d12.h"

namespace impeller {

// Capacities of the four descriptor heaps. Every live texture view and sampler
// occupies one slot, so these bound the number of live textures.
static constexpr uint32_t kRenderTargetViewCapacity = 4096u;
static constexpr uint32_t kDepthStencilViewCapacity = 1024u;
static constexpr uint32_t kShaderResourceViewCapacity = 1u << 16u;
static constexpr uint32_t kSamplerCapacity = 2048u;

class ContextD3D12::IdleWaiterD3D12 final : public IdleWaiter {
 public:
  explicit IdleWaiterD3D12(std::weak_ptr<const ContextD3D12> context)
      : context_(std::move(context)) {}

  void WaitIdle() const override {
    if (auto context = context_.lock()) {
      context->WaitIdle();
    }
  }

 private:
  std::weak_ptr<const ContextD3D12> context_;
};

static ComPtr<IDXGIAdapter1> PickAdapter(IDXGIFactory4* factory,
                                         bool use_warp) {
  ComPtr<IDXGIAdapter1> adapter;
  if (use_warp) {
    if (FAILED(factory->EnumWarpAdapter(IID_PPV_ARGS(&adapter)))) {
      VALIDATION_LOG << "Could not enumerate the WARP adapter.";
      return nullptr;
    }
    return adapter;
  }
  ComPtr<IDXGIFactory6> factory6;
  const bool has_preference =
      SUCCEEDED(factory->QueryInterface(IID_PPV_ARGS(&factory6)));
  for (UINT index = 0;; index++) {
    adapter.Reset();
    HRESULT result = E_FAIL;
    if (has_preference) {
      result = factory6->EnumAdapterByGpuPreference(
          index, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, IID_PPV_ARGS(&adapter));
    } else {
      result = factory->EnumAdapters1(index, &adapter);
    }
    if (result == DXGI_ERROR_NOT_FOUND || FAILED(result)) {
      break;
    }
    DXGI_ADAPTER_DESC1 desc = {};
    adapter->GetDesc1(&desc);
    if (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) {
      continue;
    }
    if (SUCCEEDED(::D3D12CreateDevice(adapter.Get(), D3D_FEATURE_LEVEL_11_0,
                                      __uuidof(ID3D12Device), nullptr))) {
      return adapter;
    }
  }
  return nullptr;
}

bool ContextD3D12::IsAvailable(bool use_warp) {
  ComPtr<IDXGIFactory4> factory;
  if (FAILED(::CreateDXGIFactory2(0, IID_PPV_ARGS(&factory)))) {
    return false;
  }
  return PickAdapter(factory.Get(), use_warp) != nullptr;
}

std::shared_ptr<ContextD3D12> ContextD3D12::Create(Settings settings) {
  auto context =
      std::shared_ptr<ContextD3D12>(new ContextD3D12(std::move(settings)));
  if (!context->Setup()) {
    return nullptr;
  }
  return context;
}

ContextD3D12::ContextD3D12(Settings settings)
    : Context(settings.flags), settings_(std::move(settings)) {}

ContextD3D12::~ContextD3D12() {
  if (is_valid_) {
    WaitIdle();
  }
  if (debug_) {
    debug_->DrainMessages();
  }
  if (worker_loop_) {
    worker_loop_->Terminate();
  }
}

bool ContextD3D12::Setup() {
  TRACE_EVENT0("impeller", "ContextD3D12::Setup");

  if (settings_.enable_validation) {
    DebugD3D12::EnableDebugLayer();
  }

  if (settings_.device) {
    device_ = settings_.device;
    queue_ = settings_.command_queue;
    if (!queue_) {
      VALIDATION_LOG << "An embedder device needs a command queue.";
      return false;
    }
  } else {
    const UINT factory_flags =
        settings_.enable_validation ? DXGI_CREATE_FACTORY_DEBUG : 0u;
    ComPtr<IDXGIFactory4> factory;
    if (HRESULT result =
            ::CreateDXGIFactory2(factory_flags, IID_PPV_ARGS(&factory));
        FAILED(result)) {
      VALIDATION_LOG << "Could not create DXGI factory: "
                     << HResultToString(result);
      return false;
    }
    auto adapter = PickAdapter(factory.Get(), settings_.use_warp);
    if (!adapter) {
      VALIDATION_LOG << "No adapter supports Direct3D 12 feature level 11_0.";
      return false;
    }
    DXGI_ADAPTER_DESC1 adapter_desc = {};
    adapter->GetDesc1(&adapter_desc);
    device_name_ = fml::WideStringToUtf8(adapter_desc.Description);

    if (HRESULT result = ::D3D12CreateDevice(
            adapter.Get(), D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&device_));
        FAILED(result)) {
      VALIDATION_LOG << "Could not create D3D12 device: "
                     << HResultToString(result);
      return false;
    }

    D3D12_COMMAND_QUEUE_DESC queue_desc = {};
    queue_desc.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    queue_desc.Priority = D3D12_COMMAND_QUEUE_PRIORITY_NORMAL;
    queue_desc.Flags = D3D12_COMMAND_QUEUE_FLAG_NONE;
    if (HRESULT result =
            device_->CreateCommandQueue(&queue_desc, IID_PPV_ARGS(&queue_));
        FAILED(result)) {
      VALIDATION_LOG << "Could not create command queue: "
                     << HResultToString(result);
      return false;
    }
    queue_->SetName(L"Impeller Direct Queue");
  }
  if (device_name_.empty()) {
    // An embedder supplied device still names its adapter through the LUID.
    ComPtr<IDXGIFactory4> factory;
    ComPtr<IDXGIAdapter1> adapter;
    DXGI_ADAPTER_DESC1 adapter_desc = {};
    if (SUCCEEDED(::CreateDXGIFactory2(0u, IID_PPV_ARGS(&factory))) &&
        SUCCEEDED(factory->EnumAdapterByLuid(device_->GetAdapterLuid(),
                                             IID_PPV_ARGS(&adapter))) &&
        SUCCEEDED(adapter->GetDesc1(&adapter_desc))) {
      device_name_ = fml::WideStringToUtf8(adapter_desc.Description);
    }
  }
  if (device_name_.empty()) {
    device_name_ = "Direct3D 12 Device";
  }

  if (settings_.enable_validation) {
    debug_ = DebugD3D12::Create(device_);
  }

  capabilities_d3d12_ = std::make_shared<CapabilitiesD3D12>(device_);
  if (!capabilities_d3d12_->IsValid()) {
    VALIDATION_LOG << "The device does not meet the backend requirements.";
    return false;
  }
  capabilities_ = capabilities_d3d12_;

  rtv_heap_ = std::make_unique<DescriptorHeapD3D12>(
      device_, D3D12_DESCRIPTOR_HEAP_TYPE_RTV, kRenderTargetViewCapacity, false,
      "Impeller RTV Heap");
  dsv_heap_ = std::make_unique<DescriptorHeapD3D12>(
      device_, D3D12_DESCRIPTOR_HEAP_TYPE_DSV, kDepthStencilViewCapacity, false,
      "Impeller DSV Heap");
  srv_heap_ = std::make_unique<DescriptorHeapD3D12>(
      device_, D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV,
      kShaderResourceViewCapacity, true, "Impeller SRV Heap");
  sampler_heap_ = std::make_unique<DescriptorHeapD3D12>(
      device_, D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER, kSamplerCapacity, true,
      "Impeller Sampler Heap");
  if (!rtv_heap_->IsValid() || !dsv_heap_->IsValid() || !srv_heap_->IsValid() ||
      !sampler_heap_->IsValid()) {
    return false;
  }

  fence_waiter_ = FenceWaiterD3D12::Create(device_);
  if (!fence_waiter_) {
    return false;
  }
  command_pool_ = std::make_shared<CommandPoolD3D12>(device_);

  const size_t worker_count =
      std::clamp<size_t>(std::thread::hardware_concurrency() / 2u, 1u, 4u);
  worker_loop_ = fml::ConcurrentMessageLoop::Create(worker_count);
  worker_task_runner_ = worker_loop_->GetTaskRunner();

  shader_compiler_ =
      ShaderCompilerD3D12::Create(std::move(settings_.cache_directory));
  if (!shader_compiler_) {
    return false;
  }
  root_signature_cache_ = std::make_shared<RootSignatureCacheD3D12>(device_);
  allocator_ = std::make_shared<AllocatorD3D12>(weak_from_this(), device_);

  shader_library_ =
      std::make_shared<ShaderLibraryD3D12>(settings_.shader_libraries_data);
  if (!shader_library_->IsValid()) {
    VALIDATION_LOG << "Could not create the shader library.";
    return false;
  }
  sampler_library_ = std::make_shared<SamplerLibraryD3D12>(
      device_, sampler_heap_.get(),
      capabilities_d3d12_->GetMaxSamplerAnisotropy());
  pipeline_library_ = std::make_shared<PipelineLibraryD3D12>(
      device_, shader_compiler_, root_signature_cache_, worker_task_runner_);
  if (!pipeline_library_->IsValid()) {
    return false;
  }
  mipmap_generator_ =
      std::make_shared<MipmapGeneratorD3D12>(device_, shader_compiler_);
  if (!mipmap_generator_->IsValid()) {
    return false;
  }
  command_queue_ = std::make_shared<CommandQueueD3D12>(weak_from_this());
  idle_waiter_ = std::make_shared<IdleWaiterD3D12>(weak_from_this());

  FML_LOG(INFO) << "Using the Impeller rendering backend (Direct3D 12 on "
                << device_name_ << ").";
  is_valid_ = true;
  return true;
}

Context::BackendType ContextD3D12::GetBackendType() const {
  return BackendType::kD3D12;
}

std::string ContextD3D12::DescribeGpuModel() const {
  return device_name_;
}

bool ContextD3D12::IsValid() const {
  return is_valid_;
}

const std::shared_ptr<const Capabilities>& ContextD3D12::GetCapabilities()
    const {
  return capabilities_;
}

bool ContextD3D12::UpdateOffscreenLayerPixelFormat(PixelFormat format) {
  capabilities_d3d12_->SetOffscreenFormat(format);
  return true;
}

std::shared_ptr<Allocator> ContextD3D12::GetResourceAllocator() const {
  return allocator_;
}

std::shared_ptr<ShaderLibrary> ContextD3D12::GetShaderLibrary() const {
  return shader_library_;
}

std::shared_ptr<SamplerLibrary> ContextD3D12::GetSamplerLibrary() const {
  return sampler_library_;
}

std::shared_ptr<PipelineLibrary> ContextD3D12::GetPipelineLibrary() const {
  return pipeline_library_;
}

std::shared_ptr<CommandBuffer> ContextD3D12::CreateCommandBuffer() const {
  return CommandBufferD3D12::Create(weak_from_this(), *this);
}

std::shared_ptr<CommandQueue> ContextD3D12::GetCommandQueue() const {
  return command_queue_;
}

void ContextD3D12::Shutdown() {
  if (!is_valid_) {
    return;
  }
  WaitIdle();
  if (debug_) {
    debug_->DrainMessages();
  }
  worker_loop_->Terminate();
  is_valid_ = false;
}

bool ContextD3D12::EnqueueCommandBuffer(
    std::shared_ptr<CommandBuffer> command_buffer) {
  if (!command_buffer) {
    return false;
  }
  // Each ExecuteCommandLists call costs a queue round trip, so a frame's
  // lists are collected here and submitted together when the frame flushes.
  Lock lock(pending_mutex_);
  pending_command_buffers_.push_back(std::move(command_buffer));
  return true;
}

std::vector<std::shared_ptr<CommandBuffer>>
ContextD3D12::TakePendingCommandBuffers() const {
  Lock lock(pending_mutex_);
  return std::move(pending_command_buffers_);
}

bool ContextD3D12::SubmitPendingCommandBuffers() const {
  auto pending = TakePendingCommandBuffers();
  if (pending.empty()) {
    return true;
  }
  return command_queue_->Submit(pending).ok();
}

bool ContextD3D12::FlushCommandBuffers() {
  return SubmitPendingCommandBuffers();
}

bool ContextD3D12::FinishQueue() {
  return SubmitPendingCommandBuffers();
}

std::shared_ptr<const IdleWaiter> ContextD3D12::GetIdleWaiter() const {
  return idle_waiter_;
}

std::shared_ptr<const GpuSubmissionTracker> ContextD3D12::GetSubmissionTracker()
    const {
  return submission_tracker_;
}

RuntimeStageBackend ContextD3D12::GetRuntimeStageBackend() const {
  return RuntimeStageBackend::kD3D12;
}

void ContextD3D12::InitializeCommonlyUsedShadersIfNeeded() const {
  // TODO(d3d12): warm the shader and pipeline caches here, the way the Vulkan
  // backend does, once the set of first frame pipelines is measured.
}

ID3D12Device* ContextD3D12::GetDevice() const {
  return device_.Get();
}

ID3D12CommandQueue* ContextD3D12::GetQueue() const {
  return queue_.Get();
}

const ComPtr<ID3D12Device>& ContextD3D12::GetDeviceHandle() const {
  return device_;
}

const std::shared_ptr<CapabilitiesD3D12>& ContextD3D12::GetCapabilitiesD3D12()
    const {
  return capabilities_d3d12_;
}

const std::shared_ptr<FenceWaiterD3D12>& ContextD3D12::GetFenceWaiter() const {
  return fence_waiter_;
}

const std::shared_ptr<CommandPoolD3D12>& ContextD3D12::GetCommandPool() const {
  return command_pool_;
}

const std::shared_ptr<ShaderCompilerD3D12>& ContextD3D12::GetShaderCompiler()
    const {
  return shader_compiler_;
}

const std::shared_ptr<RootSignatureCacheD3D12>&
ContextD3D12::GetRootSignatureCache() const {
  return root_signature_cache_;
}

const std::shared_ptr<MipmapGeneratorD3D12>& ContextD3D12::GetMipmapGenerator()
    const {
  return mipmap_generator_;
}

const std::shared_ptr<DebugD3D12>& ContextD3D12::GetDebug() const {
  return debug_;
}

const std::shared_ptr<GpuSubmissionTracker>&
ContextD3D12::GetMutableSubmissionTracker() const {
  return submission_tracker_;
}

const std::shared_ptr<fml::ConcurrentTaskRunner>&
ContextD3D12::GetWorkerTaskRunner() const {
  return worker_task_runner_;
}

DescriptorHeapD3D12& ContextD3D12::GetRenderTargetViewHeap() const {
  return *rtv_heap_;
}

DescriptorHeapD3D12& ContextD3D12::GetDepthStencilViewHeap() const {
  return *dsv_heap_;
}

DescriptorHeapD3D12& ContextD3D12::GetShaderResourceViewHeap() const {
  return *srv_heap_;
}

DescriptorHeapD3D12& ContextD3D12::GetSamplerHeap() const {
  return *sampler_heap_;
}

void ContextD3D12::SetDebugName(ID3D12Object* object,
                                std::string_view label) const {
#ifdef IMPELLER_DEBUG
  if (object && !label.empty()) {
    object->SetName(fml::Utf8ToWideString(std::string(label)).c_str());
  }
#endif  // IMPELLER_DEBUG
}

bool ContextD3D12::HasValidation() const {
  return !!debug_;
}

void ContextD3D12::WaitIdle() const {
  if (!fence_waiter_ || !queue_) {
    return;
  }
  SubmitPendingCommandBuffers();
  const uint64_t value = fence_waiter_->Signal(queue_.Get(), nullptr);
  fence_waiter_->WaitFor(value);
}

}  // namespace impeller
