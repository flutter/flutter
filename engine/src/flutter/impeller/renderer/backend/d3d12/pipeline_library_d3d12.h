// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_PIPELINE_LIBRARY_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_PIPELINE_LIBRARY_D3D12_H_

#include <memory>

#include "flutter/fml/concurrent_message_loop.h"
#include "impeller/base/backend_cast.h"
#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/pipeline.h"
#include "impeller/renderer/pipeline_library.h"

namespace impeller {

class RootSignatureCacheD3D12;
class ShaderCompilerD3D12;

/// Pipeline state objects are built on the worker loop from bytecode the shader
/// compiler caches. The driver's own compile of that bytecode is not cached
/// across runs.
/// TODO(d3d12): persist pipeline state through ID3D12PipelineLibrary under the
/// context's cache directory, keyed by adapter LUID and driver version so a
/// driver update invalidates it.
class PipelineLibraryD3D12 final
    : public PipelineLibrary,
      public BackendCast<PipelineLibraryD3D12, PipelineLibrary> {
 public:
  PipelineLibraryD3D12(
      ComPtr<ID3D12Device> device,
      std::shared_ptr<ShaderCompilerD3D12> compiler,
      std::shared_ptr<RootSignatureCacheD3D12> root_signatures,
      std::shared_ptr<fml::ConcurrentTaskRunner> worker_task_runner);

  ~PipelineLibraryD3D12() override;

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
  ComPtr<ID3D12Device> device_;
  std::shared_ptr<ShaderCompilerD3D12> compiler_;
  std::shared_ptr<RootSignatureCacheD3D12> root_signatures_;
  std::shared_ptr<fml::ConcurrentTaskRunner> worker_task_runner_;
  Mutex pipelines_mutex_;
  PipelineMap pipelines_ IPLR_GUARDED_BY(pipelines_mutex_);
  ComputePipelineMap compute_pipelines_ IPLR_GUARDED_BY(pipelines_mutex_);
  bool is_valid_ = false;

  PipelineLibraryD3D12(const PipelineLibraryD3D12&) = delete;
  PipelineLibraryD3D12& operator=(const PipelineLibraryD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_PIPELINE_LIBRARY_D3D12_H_
