// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <memory>

#include "flutter/shell/platform/windows/compositor_d3d12.h"
#include "flutter/shell/platform/windows/d3d12/manager.h"
#include "flutter/shell/platform/windows/flutter_windows_view.h"
#include "flutter/shell/platform/windows/testing/d3d12/mock_presenter.h"
#include "flutter/shell/platform/windows/testing/engine_modifier.h"
#include "flutter/shell/platform/windows/testing/flutter_windows_engine_builder.h"
#include "flutter/shell/platform/windows/testing/mock_window_binding_handler.h"
#include "flutter/shell/platform/windows/testing/view_modifier.h"
#include "flutter/shell/platform/windows/testing/windows_test.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

using ::testing::AnyNumber;
using ::testing::Return;

class CompositorD3D12Test : public WindowsTest {
 public:
  CompositorD3D12Test() = default;
  virtual ~CompositorD3D12Test() = default;

 protected:
  FlutterWindowsEngine* engine() { return engine_.get(); }
  FlutterWindowsView* view() { return view_.get(); }
  d3d12::MockPresenter* presenter() { return presenter_; }

  // The engine renders on the software adapter, which every machine has.
  void UseHeadlessEngine() {
    auto manager = flutter::d3d12::Manager::Create(
        flutter::d3d12::GpuPreference::NoPreference, /*use_warp=*/true,
        /*enable_debug_layer=*/false);
    ASSERT_NE(manager, nullptr);

    FlutterWindowsEngineBuilder builder{GetContext()};
    engine_ = builder.Build();
    EngineModifier modifier{engine_.get()};
    modifier.SetEGLManager(nullptr);
    modifier.SetD3D12Manager(std::move(manager));
  }

  void UseEngineWithView(bool add_presenter = true) {
    UseHeadlessEngine();

    auto window = std::make_unique<MockWindowBindingHandler>();
    EXPECT_CALL(*window.get(), SetView).Times(1);
    EXPECT_CALL(*window.get(), GetWindowHandle).WillRepeatedly(Return(nullptr));

    view_ = std::make_unique<FlutterWindowsView>(kImplicitViewId, engine_.get(),
                                                 std::move(window), false,
                                                 BoxConstraints());

    if (add_presenter) {
      auto presenter = std::make_unique<d3d12::MockPresenter>();
      presenter_ = presenter.get();

      ViewModifier modifier{view_.get()};
      modifier.SetPresenter(std::move(presenter));
    }
  }

 private:
  std::unique_ptr<FlutterWindowsEngine> engine_;
  std::unique_ptr<FlutterWindowsView> view_;
  d3d12::MockPresenter* presenter_ = nullptr;

  FML_DISALLOW_COPY_AND_ASSIGN(CompositorD3D12Test);
};

}  // namespace

TEST_F(CompositorD3D12Test, CreateBackingStore) {
  UseHeadlessEngine();

  auto compositor = CompositorD3D12{engine()};

  FlutterBackingStoreConfig config = {};
  config.size.width = 100;
  config.size.height = 50;
  FlutterBackingStore backing_store = {};

  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));
  EXPECT_EQ(backing_store.type, kFlutterBackingStoreTypeDirect3D12);
  EXPECT_EQ(backing_store.d3d12.struct_size, sizeof(FlutterD3D12BackingStore));
  EXPECT_EQ(backing_store.d3d12.texture.struct_size,
            sizeof(FlutterD3D12Texture));
  EXPECT_EQ(backing_store.d3d12.texture.format, DXGI_FORMAT_B8G8R8A8_UNORM);
  ASSERT_NE(backing_store.d3d12.texture.resource, nullptr);
  ASSERT_NE(backing_store.d3d12.texture.destruction_callback, nullptr);

  auto* resource =
      static_cast<ID3D12Resource*>(backing_store.d3d12.texture.resource);
  const D3D12_RESOURCE_DESC desc = resource->GetDesc();
  EXPECT_EQ(desc.Width, 100u);
  EXPECT_EQ(desc.Height, 50u);
  EXPECT_TRUE(desc.Flags & D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);

  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
  // The engine releases the texture once it is done with it.
  backing_store.d3d12.texture.destruction_callback(
      backing_store.d3d12.texture.user_data);
}

TEST_F(CompositorD3D12Test, CreateBackingStoreNeedsASize) {
  UseHeadlessEngine();

  auto compositor = CompositorD3D12{engine()};

  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_FALSE(compositor.CreateBackingStore(config, &backing_store));
}

TEST_F(CompositorD3D12Test, Present) {
  UseEngineWithView();

  auto compositor = CompositorD3D12{engine()};

  FlutterBackingStoreConfig config = {};
  config.size.width = 100;
  config.size.height = 50;
  FlutterBackingStore backing_store = {};
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));

  FlutterLayer layer = {};
  layer.type = kFlutterLayerContentTypeBackingStore;
  layer.backing_store = &backing_store;
  layer.size.width = 100;
  layer.size.height = 50;
  const FlutterLayer* layer_ptr = &layer;

  EXPECT_CALL(*presenter(), IsValid).WillRepeatedly(Return(true));
  EXPECT_CALL(*presenter(), Present(static_cast<ID3D12Resource*>(
                                backing_store.d3d12.texture.resource)))
      .WillOnce(Return(true));
  EXPECT_TRUE(compositor.Present(view(), &layer_ptr, 1));

  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
  backing_store.d3d12.texture.destruction_callback(
      backing_store.d3d12.texture.user_data);
}

TEST_F(CompositorD3D12Test, PresentEmpty) {
  UseEngineWithView();

  auto compositor = CompositorD3D12{engine()};

  EXPECT_CALL(*presenter(), IsValid).WillRepeatedly(Return(true));
  EXPECT_CALL(*presenter(), Clear).WillOnce(Return(true));
  EXPECT_TRUE(compositor.Present(view(), nullptr, 0));
}

TEST_F(CompositorD3D12Test, NoPresenterIgnored) {
  UseEngineWithView(/*add_presenter=*/false);

  auto compositor = CompositorD3D12{engine()};

  FlutterBackingStoreConfig config = {};
  config.size.width = 100;
  config.size.height = 50;
  FlutterBackingStore backing_store = {};
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));

  FlutterLayer layer = {};
  layer.type = kFlutterLayerContentTypeBackingStore;
  layer.backing_store = &backing_store;
  layer.size.width = 100;
  layer.size.height = 50;
  const FlutterLayer* layer_ptr = &layer;

  EXPECT_FALSE(compositor.Present(view(), &layer_ptr, 1));
  EXPECT_FALSE(compositor.Present(view(), nullptr, 0));

  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
  backing_store.d3d12.texture.destruction_callback(
      backing_store.d3d12.texture.user_data);
}

}  // namespace testing
}  // namespace flutter
