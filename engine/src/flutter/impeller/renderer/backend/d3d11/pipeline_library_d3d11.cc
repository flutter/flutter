// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/pipeline_library_d3d11.h"

#include <utility>

#include "impeller/base/promise.h"
#include "impeller/base/validation.h"

namespace impeller {

PipelineLibraryD3D11::PipelineLibraryD3D11(std::weak_ptr<ContextD3D11> context)
    : context_(std::move(context)) {}

// |PipelineLibrary|
PipelineLibraryD3D11::~PipelineLibraryD3D11() = default;

// |PipelineLibrary|
bool PipelineLibraryD3D11::IsValid() const {
  return true;
}

// |PipelineLibrary|
PipelineFuture<PipelineDescriptor> PipelineLibraryD3D11::GetPipeline(
    PipelineDescriptor descriptor,
    bool async,
    bool threadsafe) {
  VALIDATION_LOG << "D3D11 render pipelines are not implemented yet.";
  return {descriptor,
          RealizedFuture<std::shared_ptr<Pipeline<PipelineDescriptor>>>(
              nullptr)};
}

// |PipelineLibrary|
PipelineFuture<ComputePipelineDescriptor> PipelineLibraryD3D11::GetPipeline(
    ComputePipelineDescriptor descriptor,
    bool async) {
  // Compute is not supported by the D3D11 backend.
  return {descriptor,
          RealizedFuture<std::shared_ptr<Pipeline<ComputePipelineDescriptor>>>(
              nullptr)};
}

// |PipelineLibrary|
bool PipelineLibraryD3D11::HasPipeline(const PipelineDescriptor& descriptor) {
  return false;
}

// |PipelineLibrary|
void PipelineLibraryD3D11::RemovePipelinesWithEntryPoint(
    std::shared_ptr<const ShaderFunction> function) {}

}  // namespace impeller
