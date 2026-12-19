// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_LIBRARY_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_LIBRARY_D3D11_H_

#include <array>
#include <memory>
#include <unordered_map>

#include "flutter/fml/concurrent_message_loop.h"
#include "impeller/base/backend_cast.h"
#include "impeller/base/thread.h"
#include "impeller/core/shader_types.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/pipeline_library.h"

namespace impeller {

class ContextD3D11;

//------------------------------------------------------------------------------
/// @brief      A set of dynamic constant buffers, one per shader stage and
///             constant buffer slot, that uniform data is streamed into before
///             each draw (with D3D11_MAP_WRITE_DISCARD).
///
///             Not thread safe. Must only be used while holding the device
///             context mutex.
///
class ConstantBufferPoolD3D11 {
 public:
  ConstantBufferPoolD3D11();

  ~ConstantBufferPoolD3D11();

  //----------------------------------------------------------------------------
  /// @brief      Uploads uniform data to the constant buffer of a stage and
  ///             slot.
  ///
  /// @param[in]  device       The device, used to (re)create the buffer.
  /// @param[in]  context      The immediate device context.
  /// @param[in]  stage        The shader stage.
  /// @param[in]  slot         The constant buffer slot.
  /// @param[in]  data         The uniform data.
  /// @param[in]  data_size    The size of the uniform data in bytes.
  /// @param[in]  min_size     The size of the constant buffer declared by the
  ///                          shader. The buffer is zero padded to it.
  ///
  /// @return     The constant buffer, or nullptr on failure.
  ///
  ID3D11Buffer* Upload(ID3D11Device* device,
                       ID3D11DeviceContext* context,
                       ShaderStage stage,
                       UINT slot,
                       const void* data,
                       size_t data_size,
                       size_t min_size);

 private:
  struct Entry {
    Microsoft::WRL::ComPtr<ID3D11Buffer> buffer;
    size_t size = 0u;
  };
  static constexpr size_t kStageCount = 3u;
  std::array<
      std::array<Entry, D3D11_COMMONSHADER_CONSTANT_BUFFER_API_SLOT_COUNT>,
      kStageCount>
      entries_;

  ConstantBufferPoolD3D11(const ConstantBufferPoolD3D11&) = delete;

  ConstantBufferPoolD3D11& operator=(const ConstantBufferPoolD3D11&) = delete;
};

//------------------------------------------------------------------------------
/// @brief      Creates and caches render pipelines.
///
///             Pipelines are created asynchronously on worker threads owned by
///             the library (D3DCompile and the device are thread safe).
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

  // |PipelineLibrary|
  void PerformEagerly(const PipelineDescriptor& descriptor) override;

  //----------------------------------------------------------------------------
  /// @return     The constant buffers used by render passes to upload uniform
  ///             data. Must only be used while holding the device context
  ///             mutex.
  ///
  ConstantBufferPoolD3D11& GetConstantBufferPool();

 private:
  class PendingPipeline;

  using PendingPipelineMap =
      std::unordered_map<PipelineDescriptor,
                         std::weak_ptr<PendingPipeline>,
                         ComparableHash<PipelineDescriptor>,
                         ComparableEqual<PipelineDescriptor>>;

  std::weak_ptr<ContextD3D11> context_;
  Mutex pipelines_mutex_;
  Microsoft::WRL::ComPtr<ID3D11Device> device_
      IPLR_GUARDED_BY(pipelines_mutex_);
  PipelineMap pipelines_ IPLR_GUARDED_BY(pipelines_mutex_);
  PendingPipelineMap pending_pipelines_ IPLR_GUARDED_BY(pipelines_mutex_);
  std::shared_ptr<fml::ConcurrentMessageLoop> worker_loop_
      IPLR_GUARDED_BY(pipelines_mutex_);
  std::shared_ptr<fml::ConcurrentTaskRunner> worker_task_runner_
      IPLR_GUARDED_BY(pipelines_mutex_);
  ConstantBufferPoolD3D11 constant_buffer_pool_;

  ID3D11Device* GetDeviceLocked() IPLR_REQUIRES(pipelines_mutex_);

  const std::shared_ptr<fml::ConcurrentTaskRunner>& GetWorkerTaskRunnerLocked()
      IPLR_REQUIRES(pipelines_mutex_);

  PipelineLibraryD3D11(const PipelineLibraryD3D11&) = delete;

  PipelineLibraryD3D11& operator=(const PipelineLibraryD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_PIPELINE_LIBRARY_D3D11_H_
