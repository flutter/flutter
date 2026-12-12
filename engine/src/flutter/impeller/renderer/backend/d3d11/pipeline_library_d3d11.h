// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_LIBRARY_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_LIBRARY_D3D11_H_

#include <memory>

#include "impeller/base/backend_cast.h"
#include "impeller/renderer/pipeline_library.h"

namespace impeller {

class ContextD3D11;

//------------------------------------------------------------------------------
/// @brief      Creates and caches render pipelines.
///
///             TODO(gaaclarke): This is a placeholder that fails to create
///             any pipeline. Pipeline creation is implemented in a follow-up.
///
class PipelineLibraryD3D11 final
    : public PipelineLibrary,
      public BackendCast<PipelineLibraryD3D11, PipelineLibrary> {
 public:
  explicit PipelineLibraryD3D11(std::weak_ptr<ContextD3D11> context);

  // |PipelineLibrary|
  ~PipelineLibraryD3D11() override;

  // |PipelineLibrary|
  bool IsValid() const override;

  // |PipelineLibrary|
  PipelineFuture<PipelineDescriptor> GetPipeline(PipelineDescriptor descriptor,
                                                 bool async,
                                                 bool threadsafe) override;

  // |PipelineLibrary|
  PipelineFuture<ComputePipelineDescriptor> GetPipeline(
      ComputePipelineDescriptor descriptor,
      bool async) override;

  // |PipelineLibrary|
  bool HasPipeline(const PipelineDescriptor& descriptor) override;

  // |PipelineLibrary|
  void RemovePipelinesWithEntryPoint(
      std::shared_ptr<const ShaderFunction> function) override;

 private:
  std::weak_ptr<ContextD3D11> context_;

  PipelineLibraryD3D11(const PipelineLibraryD3D11&) = delete;

  PipelineLibraryD3D11& operator=(const PipelineLibraryD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_LIBRARY_D3D11_H_
