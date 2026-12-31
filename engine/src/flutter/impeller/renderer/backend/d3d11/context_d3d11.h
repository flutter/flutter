// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_CONTEXT_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_CONTEXT_D3D11_H_

#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "flutter/fml/mapping.h"
#include "impeller/base/backend_cast.h"
#include "impeller/core/runtime_types.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/capabilities.h"
#include "impeller/renderer/command_queue.h"
#include "impeller/renderer/context.h"

namespace impeller {

class AllocatorD3D11;
class SamplerLibraryD3D11;
class ShaderLibraryD3D11;
class PipelineLibraryD3D11;

//------------------------------------------------------------------------------
/// @brief      An Impeller context backed by a Direct3D 11 device.
///
///             All work is executed on the D3D11 immediate context. Render and
///             blit passes execute their commands when they are encoded, so
///             encode order is execution order. Command buffer submission
///             therefore completes immediately.
///
///             The immediate context is not thread safe. Any use of it must be
///             done while holding `GetDeviceContextMutex()`. The device itself
///             is free-threaded and resources may be created on any thread.
///
class ContextD3D11 final : public Context,
                           public BackendCast<ContextD3D11, Context>,
                           public std::enable_shared_from_this<ContextD3D11> {
 public:
  //----------------------------------------------------------------------------
  /// @brief      Creates a context with its own D3D11 device.
  ///
  ///             A hardware device (feature level 11_0 or above) is preferred
  ///             with a fallback to the WARP software rasterizer. In debug
  ///             builds the D3D11 debug layer is enabled if it is installed.
  ///
  /// @param[in]  flags             The context flags.
  /// @param[in]  shader_libraries  The shader archives (HLSL source).
  /// @param[in]  use_warp          Whether to force the use of WARP.
  ///
  /// @return     A valid context or nullptr.
  ///
  static std::shared_ptr<ContextD3D11> Create(
      const Flags& flags,
      const std::vector<std::shared_ptr<fml::Mapping>>& shader_libraries,
      bool use_warp = false);

  // |Context|
  ~ContextD3D11() override;

  // |Context|
  BackendType GetBackendType() const override;

  // |Context|
  std::string DescribeGpuModel() const override;

  // |Context|
  bool IsValid() const override;

  // |Context|
  const std::shared_ptr<const Capabilities>& GetCapabilities() const override;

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
  RuntimeStageBackend GetRuntimeStageBackend() const override;

  //----------------------------------------------------------------------------
  /// @return     The D3D11 device. Free-threaded.
  ///
  ID3D11Device* GetDevice() const;

  //----------------------------------------------------------------------------
  /// @return     The immediate device context. Only use it while holding the
  ///             mutex returned by `GetDeviceContextMutex()`.
  ///
  ID3D11DeviceContext* GetDeviceContext() const;

  //----------------------------------------------------------------------------
  /// @return     The mutex that guards the immediate device context.
  ///
  std::recursive_mutex& GetDeviceContextMutex() const;

  //----------------------------------------------------------------------------
  /// @return     The feature level of the device.
  ///
  D3D_FEATURE_LEVEL GetFeatureLevel() const;

  //----------------------------------------------------------------------------
  /// @return     Whether the device is the WARP software rasterizer.
  ///
  bool IsWARP() const;

  //----------------------------------------------------------------------------
  /// @brief      Logs (via FML_LOG) and clears all messages stored by the D3D11
  ///             debug layer since the last call. Does nothing if the debug
  ///             layer is not enabled.
  ///
  ///             Called automatically after command buffer submission and blit
  ///             pass encoding. Can be called anywhere to help debugging.
  ///
  void FlushDebugMessages() const;

  //----------------------------------------------------------------------------
  /// @brief      Shaders used by blit passes to perform scaled copies with a
  ///             fullscreen triangle draw.
  ///
  struct BlitShaders {
    Microsoft::WRL::ComPtr<ID3D11VertexShader> vertex_shader;
    Microsoft::WRL::ComPtr<ID3D11PixelShader> pixel_shader;
    Microsoft::WRL::ComPtr<ID3D11SamplerState> linear_sampler;
  };

  //----------------------------------------------------------------------------
  /// @return     The lazily compiled blit shaders, or nullptr on failure.
  ///
  const BlitShaders* GetBlitShaders() const;

 private:
  mutable std::mutex blit_shaders_mutex_;
  mutable std::unique_ptr<BlitShaders> blit_shaders_;
  mutable bool blit_shaders_failed_ = false;
  Microsoft::WRL::ComPtr<ID3D11Device> device_;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> device_context_;
  Microsoft::WRL::ComPtr<ID3D11InfoQueue> info_queue_;
  mutable std::recursive_mutex device_context_mutex_;
  D3D_FEATURE_LEVEL feature_level_ = D3D_FEATURE_LEVEL_11_0;
  bool is_warp_ = false;
  std::string device_description_;
  std::shared_ptr<ShaderLibraryD3D11> shader_library_;
  std::shared_ptr<PipelineLibraryD3D11> pipeline_library_;
  std::shared_ptr<SamplerLibraryD3D11> sampler_library_;
  std::shared_ptr<AllocatorD3D11> resource_allocator_;
  std::shared_ptr<const Capabilities> capabilities_;
  std::shared_ptr<CommandQueue> command_queue_;
  bool is_valid_ = false;

  ContextD3D11(const Flags& flags,
               Microsoft::WRL::ComPtr<ID3D11Device> device,
               Microsoft::WRL::ComPtr<ID3D11DeviceContext> device_context,
               bool is_warp);

  void Setup(
      const std::vector<std::shared_ptr<fml::Mapping>>& shader_libraries);

  // |Context|
  [[nodiscard]] bool FinishQueue() override;

  ContextD3D11(const ContextD3D11&) = delete;

  ContextD3D11& operator=(const ContextD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_CONTEXT_D3D11_H_
