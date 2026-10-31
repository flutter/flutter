// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/windows/compositor_d3d12.h"

#include <wrl/client.h>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/windows/d3d12/manager.h"
#include "flutter/shell/platform/windows/d3d12/presenter.h"
#include "flutter/shell/platform/windows/flutter_windows_engine.h"
#include "flutter/shell/platform/windows/flutter_windows_view.h"

namespace flutter {

namespace {

constexpr DXGI_FORMAT kBackingStoreFormat = DXGI_FORMAT_B8G8R8A8_UNORM;

struct BackingStore {
  Microsoft::WRL::ComPtr<ID3D12Resource> texture;
};

}  // namespace

CompositorD3D12::CompositorD3D12(FlutterWindowsEngine* engine)
    : engine_(engine) {}

bool CompositorD3D12::CreateBackingStore(
    const FlutterBackingStoreConfig& config,
    FlutterBackingStore* result) {
  d3d12::Manager* manager = engine_->d3d12_manager();
  if (!manager) {
    return false;
  }
  auto texture = manager->CreateTexture(static_cast<size_t>(config.size.width),
                                        static_cast<size_t>(config.size.height),
                                        kBackingStoreFormat,
                                        /*render_target=*/true);
  if (!texture) {
    return false;
  }
  texture->SetName(L"Flutter Backing Store");

  auto store = new BackingStore{.texture = texture};
  result->type = kFlutterBackingStoreTypeDirect3D12;
  result->d3d12.struct_size = sizeof(FlutterD3D12BackingStore);
  result->d3d12.texture.struct_size = sizeof(FlutterD3D12Texture);
  result->d3d12.texture.texture_id = 0;
  result->d3d12.texture.resource = texture.Get();
  result->d3d12.texture.format = kBackingStoreFormat;
  result->d3d12.texture.user_data = store;
  // The engine keeps its own reference while it renders into the texture and
  // calls this once the GPU is done with it, which may be after
  // CollectBackingStore.
  result->d3d12.texture.destruction_callback = [](void* user_data) {
    delete static_cast<BackingStore*>(user_data);
  };
  return true;
}

bool CompositorD3D12::CollectBackingStore(const FlutterBackingStore* store) {
  FML_DCHECK(store->type == kFlutterBackingStoreTypeDirect3D12);
  // The texture is released by the destruction callback, which the engine
  // fires once it has dropped its reference.
  return true;
}

bool CompositorD3D12::Present(FlutterWindowsView* view,
                              const FlutterLayer** layers,
                              size_t layers_count) {
  FML_DCHECK(view != nullptr);

  // Clear the view if there are no layers to present.
  if (layers_count == 0) {
    return Clear(view);
  }

  // TODO(d3d12): composite platform view layers, like the other compositors.
  // See: https://github.com/flutter/flutter/issues/31713
  FML_DCHECK(layers_count == 1);
  FML_DCHECK(layers[0]->offset.x == 0 && layers[0]->offset.y == 0);
  FML_DCHECK(layers[0]->type == kFlutterLayerContentTypeBackingStore);
  FML_DCHECK(layers[0]->backing_store->type ==
             kFlutterBackingStoreTypeDirect3D12);

  auto width = layers[0]->size.width;
  auto height = layers[0]->size.height;

  // Check if this frame can be presented. This resizes the presenter if a
  // resize is pending and |width| and |height| match the target size.
  if (!view->OnFrameGenerated(width, height)) {
    return false;
  }

  // |OnFrameGenerated| should return false if the presenter isn't valid.
  FML_DCHECK(view->presenter() != nullptr);
  FML_DCHECK(view->presenter()->IsValid());

  auto* source = static_cast<ID3D12Resource*>(
      layers[0]->backing_store->d3d12.texture.resource);
  if (!view->presenter()->Present(source)) {
    return false;
  }

  view->OnFramePresented();
  return true;
}

bool CompositorD3D12::Clear(FlutterWindowsView* view) {
  // Check if this frame can be presented. This resizes the presenter if needed.
  if (!view->OnEmptyFrameGenerated()) {
    return false;
  }

  // |OnEmptyFrameGenerated| should return false if the presenter isn't valid.
  FML_DCHECK(view->presenter() != nullptr);
  FML_DCHECK(view->presenter()->IsValid());

  if (!view->presenter()->Clear()) {
    return false;
  }

  view->OnFramePresented();
  return true;
}

}  // namespace flutter
