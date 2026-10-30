// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_MIPMAP_GENERATOR_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_MIPMAP_GENERATOR_D3D12_H_

#include <memory>
#include <unordered_map>

#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

class CommandBufferD3D12;
class ShaderCompilerD3D12;
class TextureD3D12;

/// D3D12 has no mipmap generation, so each level is drawn from the one above
/// it with a linear sampler. The same draw resizes one texture into another.
/// Both work at feature level 11_0 for every renderable format.
class MipmapGeneratorD3D12 {
 public:
  MipmapGeneratorD3D12(ComPtr<ID3D12Device> device,
                       std::shared_ptr<ShaderCompilerD3D12> compiler);

  ~MipmapGeneratorD3D12();

  bool IsValid() const;

  bool GenerateMipmaps(CommandBufferD3D12& command_buffer,
                       TextureD3D12& texture);

  bool Blit(CommandBufferD3D12& command_buffer,
            TextureD3D12& source,
            TextureD3D12& destination);

 private:
  ComPtr<ID3D12Device> device_;
  ComPtr<ID3D12RootSignature> root_signature_;
  ComPtr<ID3DBlob> vertex_shader_;
  ComPtr<ID3DBlob> fragment_shader_;
  Mutex pipelines_mutex_;
  std::unordered_map<DXGI_FORMAT, ComPtr<ID3D12PipelineState>> pipelines_
      IPLR_GUARDED_BY(pipelines_mutex_);
  bool is_valid_ = false;

  ID3D12PipelineState* GetPipeline(DXGI_FORMAT format);

  bool Draw(ID3D12GraphicsCommandList* list,
            D3D12_GPU_DESCRIPTOR_HANDLE source_view,
            D3D12_CPU_DESCRIPTOR_HANDLE target_view,
            DXGI_FORMAT format,
            uint32_t width,
            uint32_t height,
            uint32_t slice);

  MipmapGeneratorD3D12(const MipmapGeneratorD3D12&) = delete;
  MipmapGeneratorD3D12& operator=(const MipmapGeneratorD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_MIPMAP_GENERATOR_D3D12_H_
