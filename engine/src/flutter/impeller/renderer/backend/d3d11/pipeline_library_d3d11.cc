// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/pipeline_library_d3d11.h"

#include <algorithm>
#include <atomic>
#include <cstring>
#include <thread>

#include "flutter/fml/container.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/promise.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d11/context_d3d11.h"
#include "impeller/renderer/backend/d3d11/pipeline_d3d11.h"

namespace impeller {

//------------------------------------------------------------------------------
// ConstantBufferPoolD3D11
//------------------------------------------------------------------------------

ConstantBufferPoolD3D11::ConstantBufferPoolD3D11() = default;

ConstantBufferPoolD3D11::~ConstantBufferPoolD3D11() = default;

ID3D11Buffer* ConstantBufferPoolD3D11::Upload(ID3D11Device* device,
                                              ID3D11DeviceContext* context,
                                              ShaderStage stage,
                                              UINT slot,
                                              const void* data,
                                              size_t data_size,
                                              size_t min_size) {
  size_t stage_index = 0u;
  switch (stage) {
    case ShaderStage::kVertex:
      stage_index = 0u;
      break;
    case ShaderStage::kFragment:
      stage_index = 1u;
      break;
    case ShaderStage::kCompute:
      stage_index = 2u;
      break;
    case ShaderStage::kUnknown:
      return nullptr;
  }
  if (device == nullptr || context == nullptr ||
      slot >= D3D11_COMMONSHADER_CONSTANT_BUFFER_API_SLOT_COUNT) {
    return nullptr;
  }

  constexpr size_t kMaxConstantBufferSize =
      D3D11_REQ_CONSTANT_BUFFER_ELEMENT_COUNT * 16u;
  size_t required = std::max(data_size, min_size);
  required = std::min(required, kMaxConstantBufferSize);
  // Constant buffer sizes must be a multiple of 16 bytes.
  required =
      std::max<size_t>((required + 15u) & ~static_cast<size_t>(15u), 16u);

  Entry& entry = entries_[stage_index][slot];
  if (!entry.buffer || entry.size < required) {
    size_t size = 256u;
    while (size < required) {
      size *= 2u;
    }
    size = std::min(size, kMaxConstantBufferSize);

    D3D11_BUFFER_DESC desc = {};
    desc.ByteWidth = static_cast<UINT>(size);
    desc.Usage = D3D11_USAGE_DYNAMIC;
    desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    Microsoft::WRL::ComPtr<ID3D11Buffer> buffer;
    HRESULT hr = device->CreateBuffer(&desc, nullptr, buffer.GetAddressOf());
    if (FAILED(hr)) {
      VALIDATION_LOG << "Could not create constant buffer of size " << size
                     << " (HRESULT 0x" << std::hex << static_cast<uint32_t>(hr)
                     << ").";
      return nullptr;
    }
    SetD3D11DebugName(buffer.Get(), "Impeller Uniform Buffer");
    entry.buffer = std::move(buffer);
    entry.size = size;
  }

  D3D11_MAPPED_SUBRESOURCE mapped = {};
  HRESULT hr =
      context->Map(entry.buffer.Get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped);
  if (FAILED(hr) || mapped.pData == nullptr) {
    VALIDATION_LOG << "Could not map constant buffer (HRESULT 0x" << std::hex
                   << static_cast<uint32_t>(hr) << ").";
    return nullptr;
  }
  const size_t copy_size = std::min(data_size, required);
  if (data != nullptr && copy_size > 0u) {
    std::memcpy(mapped.pData, data, copy_size);
  }
  if (copy_size < required) {
    std::memset(static_cast<uint8_t*>(mapped.pData) + copy_size, 0,
                required - copy_size);
  }
  context->Unmap(entry.buffer.Get(), 0);
  return entry.buffer.Get();
}

//------------------------------------------------------------------------------
// PipelineLibraryD3D11::PendingPipeline
//------------------------------------------------------------------------------

/// A pipeline whose creation may run either on a worker thread or eagerly on
/// a thread that is waiting for it, whichever claims it first.
class PipelineLibraryD3D11::PendingPipeline {
 public:
  PendingPipeline(PipelineDescriptor descriptor,
                  Microsoft::WRL::ComPtr<ID3D11Device> device,
                  std::weak_ptr<PipelineLibrary> library)
      : descriptor_(std::move(descriptor)),
        device_(std::move(device)),
        library_(std::move(library)),
        future_(promise_.get_future().share()) {}

  const std::shared_future<std::shared_ptr<Pipeline<PipelineDescriptor>>>&
  GetFuture() const {
    return future_;
  }

  void Run() {
    if (claimed_.exchange(true)) {
      return;
    }
    std::shared_ptr<Pipeline<PipelineDescriptor>> pipeline =
        PipelineD3D11::Create(device_.Get(), library_, descriptor_);
    promise_.set_value(pipeline);
  }

 private:
  const PipelineDescriptor descriptor_;
  const Microsoft::WRL::ComPtr<ID3D11Device> device_;
  const std::weak_ptr<PipelineLibrary> library_;
  // If the pipeline is never created (e.g. the worker loop is shut down), the
  // promise is fulfilled with nullptr when it is destroyed.
  NoExceptionPromise<std::shared_ptr<Pipeline<PipelineDescriptor>>> promise_;
  const std::shared_future<std::shared_ptr<Pipeline<PipelineDescriptor>>>
      future_;
  std::atomic_bool claimed_ = false;

  PendingPipeline(const PendingPipeline&) = delete;

  PendingPipeline& operator=(const PendingPipeline&) = delete;
};

//------------------------------------------------------------------------------
// PipelineLibraryD3D11
//------------------------------------------------------------------------------

PipelineLibraryD3D11::PipelineLibraryD3D11(std::weak_ptr<ContextD3D11> context)
    : context_(std::move(context)) {}

// |PipelineLibrary|
PipelineLibraryD3D11::~PipelineLibraryD3D11() {
  // Joins the worker threads. Workers never hold strong references to the
  // library, so this never runs on a worker thread.
  worker_task_runner_.reset();
  worker_loop_.reset();
}

// |PipelineLibrary|
bool PipelineLibraryD3D11::IsValid() const {
  return !context_.expired();
}

ID3D11Device* PipelineLibraryD3D11::GetDeviceLocked() {
  if (!device_) {
    if (std::shared_ptr<ContextD3D11> context = context_.lock()) {
      device_ = context->GetDevice();
    }
  }
  return device_.Get();
}

const std::shared_ptr<fml::ConcurrentTaskRunner>&
PipelineLibraryD3D11::GetWorkerTaskRunnerLocked() {
  if (!worker_task_runner_) {
    const size_t worker_count =
        std::clamp<size_t>(std::thread::hardware_concurrency() / 2u, 1u, 4u);
    worker_loop_ = fml::ConcurrentMessageLoop::Create(worker_count);
    worker_task_runner_ = worker_loop_->GetTaskRunner();
  }
  return worker_task_runner_;
}

// |PipelineLibrary|
PipelineFuture<PipelineDescriptor> PipelineLibraryD3D11::GetPipeline(
    PipelineDescriptor descriptor,
    bool async,
    bool threadsafe) {
  Lock lock(pipelines_mutex_);
  if (auto found = pipelines_.find(descriptor); found != pipelines_.end()) {
    return found->second;
  }

  ID3D11Device* device = GetDeviceLocked();
  if (device == nullptr) {
    VALIDATION_LOG << "The D3D11 context was collected or is not set up.";
    return {
        descriptor,
        RealizedFuture<std::shared_ptr<Pipeline<PipelineDescriptor>>>(nullptr)};
  }

  if (!descriptor.GetEntrypointForStage(ShaderStage::kVertex) ||
      !descriptor.GetEntrypointForStage(ShaderStage::kFragment)) {
    VALIDATION_LOG
        << "Could not find stage entrypoint functions in pipeline descriptor.";
    return {
        descriptor,
        RealizedFuture<std::shared_ptr<Pipeline<PipelineDescriptor>>>(nullptr)};
  }

  auto pending =
      std::make_shared<PendingPipeline>(descriptor, device, weak_from_this());
  auto pipeline_future = PipelineFuture<PipelineDescriptor>{
      descriptor, pending->GetFuture(), weak_from_this()};
  pipelines_[descriptor] = pipeline_future;

  if (!async) {
    pending->Run();
    return pipeline_future;
  }

  // Drop the bookkeeping for pipelines that have already been created.
  if (pending_pipelines_.size() > 64u) {
    fml::erase_if(pending_pipelines_,
                  [](auto item) { return item->second.expired(); });
  }
  pending_pipelines_[descriptor] = pending;
  GetWorkerTaskRunnerLocked()->PostTask(
      [pending = std::move(pending)]() { pending->Run(); });
  return pipeline_future;
}

// |PipelineLibrary|
PipelineFuture<ComputePipelineDescriptor> PipelineLibraryD3D11::GetPipeline(
    ComputePipelineDescriptor descriptor,
    bool async) {
  // Compute is not supported by the D3D11 backend yet.
  return {descriptor,
          RealizedFuture<std::shared_ptr<Pipeline<ComputePipelineDescriptor>>>(
              nullptr)};
}

// |PipelineLibrary|
bool PipelineLibraryD3D11::HasPipeline(const PipelineDescriptor& descriptor) {
  Lock lock(pipelines_mutex_);
  return pipelines_.find(descriptor) != pipelines_.end();
}

// |PipelineLibrary|
void PipelineLibraryD3D11::RemovePipelinesWithEntryPoint(
    std::shared_ptr<const ShaderFunction> function) {
  Lock lock(pipelines_mutex_);
  fml::erase_if(pipelines_, [&](auto item) {
    const std::shared_ptr<const ShaderFunction> entrypoint =
        item->first.GetEntrypointForStage(function->GetStage());
    return entrypoint && entrypoint->IsEqual(*function);
  });
}

// |PipelineLibrary|
void PipelineLibraryD3D11::PerformEagerly(
    const PipelineDescriptor& descriptor) {
  std::shared_ptr<PendingPipeline> pending;
  {
    Lock lock(pipelines_mutex_);
    auto found = pending_pipelines_.find(descriptor);
    if (found == pending_pipelines_.end()) {
      return;
    }
    pending = found->second.lock();
    pending_pipelines_.erase(found);
  }
  if (pending) {
    // Does nothing if a worker already started creating the pipeline. The
    // caller then waits on the future.
    pending->Run();
  }
}

ConstantBufferPoolD3D11& PipelineLibraryD3D11::GetConstantBufferPool() {
  return constant_buffer_pool_;
}

}  // namespace impeller
