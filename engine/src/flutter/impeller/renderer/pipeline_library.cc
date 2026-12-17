// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/pipeline_library.h"

#include <chrono>
#include <unordered_map>
#include <utility>

#include "flutter/fml/logging.h"
#include "impeller/base/thread.h"
#include "impeller/renderer/pipeline_descriptor.h"

namespace impeller {

PipelineLibrary::PipelineLibrary() = default;

PipelineLibrary::~PipelineLibrary() = default;

PipelineFuture<PipelineDescriptor> PipelineLibrary::GetPipeline(
    std::optional<PipelineDescriptor> descriptor,
    bool async) {
  if (descriptor.has_value()) {
    return GetPipeline(descriptor.value(), async);
  }
  auto promise = std::make_shared<
      std::promise<std::shared_ptr<Pipeline<PipelineDescriptor>>>>();
  promise->set_value(nullptr);
  return {descriptor, promise->get_future()};
}

PipelineFuture<ComputePipelineDescriptor> PipelineLibrary::GetPipeline(
    std::optional<ComputePipelineDescriptor> descriptor,
    bool async) {
  if (descriptor.has_value()) {
    return GetPipeline(descriptor.value(), async);
  }
  auto promise = std::make_shared<
      std::promise<std::shared_ptr<Pipeline<ComputePipelineDescriptor>>>>();
  promise->set_value(nullptr);
  return {descriptor, promise->get_future()};
}

void PipelineLibrary::LogPipelineCreation(const PipelineDescriptor& p) {
#if FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG || \
    FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE
  WriterLock lock(pipeline_usage_mutex_);
  pipeline_usage_[p].eagerly_created = true;
#endif
}

void PipelineLibrary::LogPipelineUsage(const PipelineDescriptor& p, int count) {
#if FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG || \
    FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE
  WriterLock lock(pipeline_usage_mutex_);
  pipeline_usage_[p].count += count;
#endif
}

PipelineUsageMap PipelineLibrary::GetPipelineUsage() const {
  PipelineUsageMap usage;

#if FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG || \
    FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE
  ReaderLock lock(pipeline_usage_mutex_);
  usage = pipeline_usage_;
#endif
  return usage;
}

void PipelineLibrary::PerformEagerly(const PipelineDescriptor& descriptor) {}

namespace {

bool IsReady(
    const std::shared_future<std::shared_ptr<Pipeline<PipelineDescriptor>>>&
        future) {
  return future.wait_for(std::chrono::seconds(0)) == std::future_status::ready;
}

}  // namespace

void PipelineLibrary::AddPipelineCompletion(
    const PipelineFuture<PipelineDescriptor>& future,
    PipelineCompletion completion) {
  if (!completion) {
    return;
  }
  if (!future.IsValid()) {
    completion(nullptr);
    return;
  }
  if (!future.descriptor.has_value()) {
    // Only finished futures lack a descriptor, and nothing would complete an
    // unfinished one, so never wait on it.
    FML_DCHECK(IsReady(future.future));
    completion(IsReady(future.future) ? future.future.get() : nullptr);
    return;
  }
  {
    Lock lock(completions_mutex_);
    // Checked under the lock, so that a pipeline finishing on another thread
    // either is seen here or sees the completion in `DidCompletePipeline`.
    if (!IsReady(future.future)) {
      pending_completions_[future.descriptor.value()].push_back(
          {future.future, std::move(completion)});
      return;
    }
  }
  completion(future.future.get());
}

void PipelineLibrary::DidCompletePipeline(
    const PipelineDescriptor& descriptor) {
  std::vector<PendingCompletion> ready;
  {
    Lock lock(completions_mutex_);
    auto found = pending_completions_.find(descriptor);
    if (found == pending_completions_.end()) {
      return;
    }
    // A descriptor has more than one future if its pipeline was removed and
    // requested again while the first one was still building.
    std::vector<PendingCompletion>& pending = found->second;
    for (auto it = pending.begin(); it != pending.end();) {
      if (IsReady(it->future)) {
        ready.push_back(std::move(*it));
        it = pending.erase(it);
      } else {
        ++it;
      }
    }
    if (pending.empty()) {
      pending_completions_.erase(found);
    }
  }
  for (PendingCompletion& pending : ready) {
    pending.completion(pending.future.get());
  }
}

}  // namespace impeller
