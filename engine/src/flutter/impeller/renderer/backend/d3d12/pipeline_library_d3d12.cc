// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/pipeline_library_d3d12.h"

#include "flutter/fml/container.h"
#include "impeller/base/promise.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/compute_pipeline_d3d12.h"
#include "impeller/renderer/backend/d3d12/pipeline_d3d12.h"
#include "impeller/renderer/backend/d3d12/root_signature_d3d12.h"
#include "impeller/renderer/backend/d3d12/shader_compiler_d3d12.h"

namespace impeller {

PipelineLibraryD3D12::PipelineLibraryD3D12(
    ComPtr<ID3D12Device> device,
    std::shared_ptr<ShaderCompilerD3D12> compiler,
    std::shared_ptr<RootSignatureCacheD3D12> root_signatures,
    std::shared_ptr<fml::ConcurrentTaskRunner> worker_task_runner)
    : device_(std::move(device)),
      compiler_(std::move(compiler)),
      root_signatures_(std::move(root_signatures)),
      worker_task_runner_(std::move(worker_task_runner)) {
  is_valid_ = device_ && compiler_ && root_signatures_ && worker_task_runner_;
}

PipelineLibraryD3D12::~PipelineLibraryD3D12() = default;

bool PipelineLibraryD3D12::IsValid() const {
  return is_valid_;
}

PipelineFuture<PipelineDescriptor> PipelineLibraryD3D12::GetPipeline(
    PipelineDescriptor descriptor,
    bool async,
    bool threadsafe) {
  Lock lock(pipelines_mutex_);
  if (auto found = pipelines_.find(descriptor); found != pipelines_.end()) {
    return found->second;
  }
  if (!IsValid()) {
    return {
        descriptor,
        RealizedFuture<std::shared_ptr<Pipeline<PipelineDescriptor>>>(nullptr)};
  }

  auto promise = std::make_shared<
      NoExceptionPromise<std::shared_ptr<Pipeline<PipelineDescriptor>>>>();
  auto pipeline_future = PipelineFuture<PipelineDescriptor>{
      descriptor, promise->get_future(), weak_from_this()};
  pipelines_[descriptor] = pipeline_future;

  auto weak_this = weak_from_this();
  auto generation_task = [descriptor, weak_this, promise]() {
    auto thiz = weak_this.lock();
    if (!thiz) {
      promise->set_value(nullptr);
      return;
    }
    auto& library = PipelineLibraryD3D12::Cast(*thiz);
    promise->set_value(
        PipelineD3D12::Create(descriptor, library.device_, *library.compiler_,
                              *library.root_signatures_, weak_this));
  };

  if (async) {
    worker_task_runner_->PostTask(generation_task);
  } else {
    generation_task();
  }
  return pipeline_future;
}

PipelineFuture<ComputePipelineDescriptor> PipelineLibraryD3D12::GetPipeline(
    ComputePipelineDescriptor descriptor,
    bool async) {
  Lock lock(pipelines_mutex_);
  if (auto found = compute_pipelines_.find(descriptor);
      found != compute_pipelines_.end()) {
    return found->second;
  }
  if (!IsValid()) {
    return {
        descriptor,
        RealizedFuture<std::shared_ptr<Pipeline<ComputePipelineDescriptor>>>(
            nullptr)};
  }
  auto promise = std::make_shared<NoExceptionPromise<
      std::shared_ptr<Pipeline<ComputePipelineDescriptor>>>>();
  auto pipeline_future = PipelineFuture<ComputePipelineDescriptor>{
      descriptor, promise->get_future(), weak_from_this()};
  compute_pipelines_[descriptor] = pipeline_future;

  auto weak_this = weak_from_this();
  auto generation_task = [descriptor, weak_this, promise]() {
    auto thiz = weak_this.lock();
    if (!thiz) {
      promise->set_value(nullptr);
      return;
    }
    auto& library = PipelineLibraryD3D12::Cast(*thiz);
    promise->set_value(ComputePipelineD3D12::Create(
        descriptor, library.device_, *library.compiler_,
        *library.root_signatures_, weak_this));
  };
  if (async) {
    worker_task_runner_->PostTask(generation_task);
  } else {
    generation_task();
  }
  return pipeline_future;
}

bool PipelineLibraryD3D12::HasPipeline(const PipelineDescriptor& descriptor) {
  Lock lock(pipelines_mutex_);
  return pipelines_.find(descriptor) != pipelines_.end();
}

void PipelineLibraryD3D12::RemovePipelinesWithEntryPoint(
    std::shared_ptr<const ShaderFunction> function) {
  Lock lock(pipelines_mutex_);
  fml::erase_if(pipelines_, [&](auto item) {
    const std::shared_ptr<const ShaderFunction> entrypoint =
        item->first.GetEntrypointForStage(function->GetStage());
    return entrypoint && entrypoint->IsEqual(*function);
  });
  fml::erase_if(compute_pipelines_, [&](auto item) {
    const std::shared_ptr<const ShaderFunction> entrypoint =
        item->first.GetStageEntrypoint();
    return entrypoint && entrypoint->IsEqual(*function);
  });
}

}  // namespace impeller
