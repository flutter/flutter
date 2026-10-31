// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/embedder/tests/embedder_test_backingstore_producer_d3d12.h"

#include <exception>
#include <utility>

#include "flutter/fml/logging.h"

namespace flutter::testing {

namespace {

struct UserData {
  fml::RefPtr<TestD3D12Context> context;
  Microsoft::WRL::ComPtr<ID3D12Resource> texture;
};

}  // namespace

EmbedderTestBackingStoreProducerD3D12::EmbedderTestBackingStoreProducerD3D12(
    sk_sp<GrDirectContext> context,
    RenderTargetType type,
    fml::RefPtr<TestD3D12Context> d3d12_context)
    : EmbedderTestBackingStoreProducer(std::move(context), type),
      d3d12_context_(std::move(d3d12_context)) {}

EmbedderTestBackingStoreProducerD3D12::
    ~EmbedderTestBackingStoreProducerD3D12() = default;

bool EmbedderTestBackingStoreProducerD3D12::Create(
    const FlutterBackingStoreConfig* config,
    FlutterBackingStore* backing_store_out) {
  const auto surface_size = DlISize(config->size.width, config->size.height);
  auto texture = d3d12_context_->CreateTexture(
      surface_size, DXGI_FORMAT_B8G8R8A8_UNORM, /*render_target=*/true);
  if (!texture) {
    FML_LOG(ERROR) << "Could not create a Direct3D 12 backing store texture.";
    return false;
  }

  auto user_data = new UserData{.context = d3d12_context_, .texture = texture};

  backing_store_out->type = kFlutterBackingStoreTypeDirect3D12;
  backing_store_out->user_data = user_data;
  backing_store_out->d3d12.struct_size = sizeof(FlutterD3D12BackingStore);
  backing_store_out->d3d12.texture.struct_size = sizeof(FlutterD3D12Texture);
  backing_store_out->d3d12.texture.texture_id = 0;
  backing_store_out->d3d12.texture.resource = texture.Get();
  backing_store_out->d3d12.texture.format = DXGI_FORMAT_B8G8R8A8_UNORM;
  backing_store_out->d3d12.texture.user_data = user_data;
  // The engine calls this once it has released its reference to the texture.
  backing_store_out->d3d12.texture.destruction_callback = [](void* user_data) {
    delete reinterpret_cast<UserData*>(user_data);
  };
  return true;
}

sk_sp<SkSurface> EmbedderTestBackingStoreProducerD3D12::GetSurface(
    const FlutterBackingStore* backing_store) const {
  FML_LOG(FATAL) << "Unimplemented.";
  std::terminate();
}

sk_sp<SkImage> EmbedderTestBackingStoreProducerD3D12::MakeImageSnapshot(
    const FlutterBackingStore* backing_store) const {
  auto* user_data = reinterpret_cast<UserData*>(backing_store->user_data);
  return user_data->context->ReadbackTexture(user_data->texture.Get());
}

}  // namespace flutter::testing
