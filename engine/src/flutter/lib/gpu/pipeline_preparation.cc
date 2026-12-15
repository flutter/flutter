// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/pipeline_preparation.h"

#include <utility>

#include "flutter/fml/logging.h"

namespace flutter {
namespace gpu {

PipelinePreparation::PipelinePreparation() = default;

PipelinePreparation::~PipelinePreparation() = default;

std::string PipelinePreparation::GetError() const {
  std::scoped_lock lock(mutex_);
  return error_;
}

void PipelinePreparation::WhenComplete(fml::closure callback) {
  {
    std::scoped_lock lock(mutex_);
    if (GetStatus() == Status::kPending) {
      callbacks_.push_back(std::move(callback));
      return;
    }
  }
  callback();
}

bool PipelinePreparation::Complete(Status status, std::string error) {
  FML_DCHECK(status != Status::kPending);
  std::vector<fml::closure> callbacks;
  {
    std::scoped_lock lock(mutex_);
    if (GetStatus() != Status::kPending) {
      return false;
    }
    error_ = std::move(error);
    status_.store(status, std::memory_order_release);
    callbacks.swap(callbacks_);
  }
  for (const fml::closure& callback : callbacks) {
    callback();
  }
  return true;
}

}  // namespace gpu
}  // namespace flutter
