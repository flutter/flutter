// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_TEXTURE_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_TEXTURE_D3D12_H_

#include <memory>
#include <vector>

#include "flutter/fml/closure.h"
#include "impeller/base/backend_cast.h"
#include "impeller/base/thread.h"
#include "impeller/core/texture.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/backend/d3d12/descriptor_heap_d3d12.h"

namespace impeller {

class Context;
class ContextD3D12;

/// The state a texture rests in between passes so any stage may sample it.
constexpr D3D12_RESOURCE_STATES kShaderReadStateD3D12 =
    D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE |
    D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;

class TextureD3D12 final : public Texture,
                           public BackendCast<TextureD3D12, Texture>,
                           public std::enable_shared_from_this<TextureD3D12> {
 public:
  /// Wraps a resource the backend allocated, or one owned elsewhere (a
  /// swapchain back buffer, an embedder backing store). `initial_state` is
  /// whatever state the resource is in when handed over.
  TextureD3D12(std::weak_ptr<Context> context,
               TextureDescriptor desc,
               ComPtr<ID3D12Resource> resource,
               D3D12_RESOURCE_STATES initial_state,
               bool is_wrapped = false);

  ~TextureD3D12() override;

  ID3D12Resource* GetResource() const;

  DXGI_FORMAT GetDXGIFormat() const;

  bool IsWrapped() const;

  /// Runs when this texture is destroyed, after the GPU is done with it. For
  /// a wrapped resource that is when its owner may release it.
  void SetDestructionCallback(fml::closure callback);

  /// Every subresource is kept in the same state outside of mipmap
  /// generation, which restores a uniform state before it finishes.
  D3D12_RESOURCE_STATES GetState() const;

  /// Records a transition of every subresource to `state` when needed.
  void TransitionTo(ID3D12GraphicsCommandList* list,
                    D3D12_RESOURCE_STATES state) const;

  /// Records a transition of one subresource from `from` to `to`. Callers that
  /// use this own the bookkeeping and must call `SetStateWithoutEncoding` with
  /// the uniform state they leave the texture in.
  void TransitionSubresource(ID3D12GraphicsCommandList* list,
                             uint32_t subresource,
                             D3D12_RESOURCE_STATES from,
                             D3D12_RESOURCE_STATES to) const;

  void SetStateWithoutEncoding(D3D12_RESOURCE_STATES state) const;

  uint32_t GetSubresourceIndex(uint32_t mip_level, uint32_t slice) const;

  uint32_t GetArraySize() const;

  /// A render target view of one mip level and slice, created on first use.
  D3D12_CPU_DESCRIPTOR_HANDLE GetRenderTargetView(uint32_t mip_level,
                                                  uint32_t slice) const;

  D3D12_CPU_DESCRIPTOR_HANDLE GetDepthStencilView(uint32_t mip_level,
                                                  uint32_t slice) const;

  /// The shader visible view a draw binds, covering every mip level.
  D3D12_GPU_DESCRIPTOR_HANDLE GetShaderResourceView() const;

  /// A shader visible view of a single mip level as a 2D array, for the
  /// mipmap generator.
  D3D12_GPU_DESCRIPTOR_HANDLE GetMipShaderResourceView(
      uint32_t mip_level) const;

  void SetMipmapGenerated();

  // |Texture|
  void SetLabel(std::string_view label) override;

  // |Texture|
  void SetLabel(std::string_view label, std::string_view trailing) override;

  // |Texture|
  bool IsValid() const override;

  // |Texture|
  ISize GetSize() const override;

 private:
  struct ViewKey {
    uint32_t mip_level = 0;
    uint32_t slice = 0;
    DescriptorSlotD3D12 slot;
  };

  std::weak_ptr<Context> context_;
  ComPtr<ID3D12Resource> resource_;
  DXGI_FORMAT format_ = DXGI_FORMAT_UNKNOWN;
  bool is_wrapped_ = false;
  fml::closure destruction_callback_;
  mutable D3D12_RESOURCE_STATES state_;
  mutable Mutex views_mutex_;
  mutable std::vector<ViewKey> rtvs_ IPLR_GUARDED_BY(views_mutex_);
  mutable std::vector<ViewKey> dsvs_ IPLR_GUARDED_BY(views_mutex_);
  mutable std::vector<ViewKey> mip_srvs_ IPLR_GUARDED_BY(views_mutex_);
  mutable DescriptorSlotD3D12 full_srv_ IPLR_GUARDED_BY(views_mutex_);

  std::shared_ptr<ContextD3D12> GetContext() const;

  DescriptorSlotD3D12 CreateShaderResourceView(const ContextD3D12& context,
                                               uint32_t most_detailed_mip,
                                               uint32_t mip_levels,
                                               bool as_array) const;

  // |Texture|
  bool OnSetContents(const uint8_t* contents,
                     size_t length,
                     size_t slice) override;

  // |Texture|
  bool OnSetContents(std::shared_ptr<const fml::Mapping> mapping,
                     size_t slice) override;

  TextureD3D12(const TextureD3D12&) = delete;
  TextureD3D12& operator=(const TextureD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_TEXTURE_D3D12_H_
