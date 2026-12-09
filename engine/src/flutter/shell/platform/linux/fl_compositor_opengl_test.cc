// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <thread>
#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "gtest/gtest.h"

#include "flutter/common/constants.h"
#include "flutter/fml/logging.h"
#include "flutter/shell/platform/linux/fl_compositor_opengl.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_framebuffer.h"
#include "flutter/shell/platform/linux/fl_opengl_manager.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_dart_project.h"
#include "flutter/shell/platform/linux/testing/mock_epoxy.h"
#include "flutter/shell/platform/linux/testing/mock_gtk.h"
#include "flutter/shell/platform/linux/testing/mock_renderable.h"

#include <epoxy/egl.h>

class FlCompositorOpenGLTest : public flutter::testing::LinuxTest {
 protected:
  void SetUp() override {
    opengl_manager = fl_opengl_manager_new();
    renderable = fl_mock_renderable_new();
    fl_engine_set_implicit_view(engine, FL_RENDERABLE(renderable));
  }

  ~FlCompositorOpenGLTest() {
    g_clear_object(&compositor);
    g_clear_object(&renderable);
    g_clear_object(&opengl_manager);
  }

  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  FlOpenGLManager* opengl_manager = nullptr;
  FlMockRenderable* renderable = nullptr;
  FlCompositorOpenGL* compositor = nullptr;
};

// The compositor is created on the platform thread when a view is realized.
// The render context belongs to the raster thread, which doesn't have it
// current while presenting to a subsurface, so making it current here would
// take it away and leave the engine unable to render.
TEST_F(FlCompositorOpenGLTest, NewDoesNotUseRenderContext) {
  compositor = fl_compositor_opengl_new(opengl_manager);

  EGLContext context = epoxy.egl_current_context;
  EXPECT_NE(context, EGL_NO_CONTEXT);
  EXPECT_NE(context, fl_opengl_manager_get_context(opengl_manager));
}

// The layers replace the target contents, so a frame with nothing to
// rasterize (which has no layers) clears the previous frame.
TEST_F(FlCompositorOpenGLTest, CompositeNoLayers) {
  compositor = fl_compositor_opengl_new(opengl_manager);

  EXPECT_CALL(epoxy, glClear(GL_COLOR_BUFFER_BIT));

  fl_compositor_opengl_composite_layers(compositor, nullptr, 0, nullptr);
}

TEST_F(FlCompositorOpenGLTest, Composite) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;
  compositor = fl_compositor_opengl_new(opengl_manager);
  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};
  // Composite the layers from a thread, as is done on the raster thread.
  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1, nullptr);
  }).join();
}

TEST_F(FlCompositorOpenGLTest, RestoresGLState) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  // OpenGL 3.0
  ON_CALL(epoxy, glGetString(GL_VENDOR))
      .WillByDefault(
          ::testing::Return(reinterpret_cast<const GLubyte*>("Intel")));
  ON_CALL(epoxy, epoxy_is_desktop_gl).WillByDefault(::testing::Return(true));
  ON_CALL(epoxy, epoxy_gl_version).WillByDefault(::testing::Return(30));

  compositor = fl_compositor_opengl_new(opengl_manager);

  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  constexpr GLuint kFakeTextureName = 123;
  glBindTexture(GL_TEXTURE_2D, kFakeTextureName);
  glDisable(GL_BLEND);
  glEnable(GL_SCISSOR_TEST);

  // Composite the layers.
  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1, nullptr);
  }).join();

  GLuint texture_2d_binding;
  glGetIntegerv(GL_TEXTURE_BINDING_2D,
                reinterpret_cast<GLint*>(&texture_2d_binding));
  EXPECT_EQ(texture_2d_binding, kFakeTextureName);
  EXPECT_EQ(glIsEnabled(GL_BLEND), GL_FALSE);
  EXPECT_EQ(glIsEnabled(GL_SCISSOR_TEST), GL_TRUE);
}

TEST_F(FlCompositorOpenGLTest, BlitFramebuffer) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  // OpenGL 3.0
  ON_CALL(epoxy, glGetString(GL_VENDOR))
      .WillByDefault(
          ::testing::Return(reinterpret_cast<const GLubyte*>("Intel")));
  ON_CALL(epoxy, epoxy_is_desktop_gl).WillByDefault(::testing::Return(true));
  EXPECT_CALL(epoxy, epoxy_gl_version).WillRepeatedly(::testing::Return(30));

  EXPECT_CALL(epoxy, glBlitFramebuffer);

  compositor = fl_compositor_opengl_new(opengl_manager);

  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1, nullptr);
  }).join();
}

TEST_F(FlCompositorOpenGLTest, BlitFramebufferOffset) {
  constexpr size_t width = 100;
  constexpr size_t height = 50;

  // OpenGL 3.0
  ON_CALL(epoxy, glGetString(GL_VENDOR))
      .WillByDefault(
          ::testing::Return(reinterpret_cast<const GLubyte*>("Intel")));
  ON_CALL(epoxy, epoxy_is_desktop_gl).WillByDefault(::testing::Return(true));
  EXPECT_CALL(epoxy, epoxy_gl_version).WillRepeatedly(::testing::Return(30));

  // The whole source framebuffer is copied, positioned at the layer offset
  // with the y axis flipped to the OpenGL bottom-left origin.
  EXPECT_CALL(epoxy, glBlitFramebuffer(0, 0, 100, 50, 10, -20, 110, 30,
                                       GL_COLOR_BUFFER_BIT, GL_NEAREST));

  compositor = fl_compositor_opengl_new(opengl_manager);

  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {10, 20},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1, nullptr);
  }).join();
}

TEST_F(FlCompositorOpenGLTest, BlitFramebufferExtension) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  // OpenGL 2.0 with GL_EXT_framebuffer_blit extension
  ON_CALL(epoxy, glGetString(GL_VENDOR))
      .WillByDefault(
          ::testing::Return(reinterpret_cast<const GLubyte*>("Intel")));
  ON_CALL(epoxy, epoxy_is_desktop_gl).WillByDefault(::testing::Return(true));
  EXPECT_CALL(epoxy, epoxy_gl_version).WillRepeatedly(::testing::Return(20));
  EXPECT_CALL(epoxy, epoxy_has_gl_extension(::testing::_))
      .WillRepeatedly(::testing::Return(false));
  EXPECT_CALL(epoxy, epoxy_has_gl_extension(
                         ::testing::StrEq("GL_EXT_framebuffer_blit")))
      .WillRepeatedly(::testing::Return(true));

  EXPECT_CALL(epoxy, glBlitFramebuffer);

  compositor = fl_compositor_opengl_new(opengl_manager);

  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1, nullptr);
  }).join();
}

TEST_F(FlCompositorOpenGLTest, NoBlitFramebuffer) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  // OpenGL 2.0
  ON_CALL(epoxy, glGetString(GL_VENDOR))
      .WillByDefault(
          ::testing::Return(reinterpret_cast<const GLubyte*>("Intel")));
  ON_CALL(epoxy, epoxy_is_desktop_gl).WillByDefault(::testing::Return(true));
  EXPECT_CALL(epoxy, epoxy_gl_version).WillRepeatedly(::testing::Return(20));

  EXPECT_CALL(epoxy, glBlitFramebuffer).Times(0);

  compositor = fl_compositor_opengl_new(opengl_manager);

  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1, nullptr);
  }).join();
}

TEST_F(FlCompositorOpenGLTest, BlitFramebufferNvidia) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  // OpenGL 3.0, but on NVIDIA driver so temporarily disabled due to
  // https://github.com/flutter/flutter/issues/152099
  ON_CALL(epoxy, glGetString(GL_VENDOR))
      .WillByDefault(
          ::testing::Return(reinterpret_cast<const GLubyte*>("NVIDIA")));
  ON_CALL(epoxy, epoxy_is_desktop_gl).WillByDefault(::testing::Return(true));
  EXPECT_CALL(epoxy, epoxy_gl_version).WillRepeatedly(::testing::Return(30));

  EXPECT_CALL(epoxy, glBlitFramebuffer).Times(0);

  compositor = fl_compositor_opengl_new(opengl_manager);

  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1, nullptr);
  }).join();
}

// The frame must be composited into the format the engine rendered the layers
// with. Deriving it from anything else (e.g. an extension check) produces an
// empty frame, which showed up as a black window in the subsurface renderer.
TEST_F(FlCompositorOpenGLTest, FrameFormatMatchesBackingStore) {
  FlutterBackingStore bgra_backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.type = kFlutterOpenGLTargetTypeFramebuffer,
                  .framebuffer = {.target = GL_BGRA8_EXT}}};
  FlutterLayer bgra_layer = {.type = kFlutterLayerContentTypeBackingStore,
                             .backing_store = &bgra_backing_store};
  const FlutterLayer* bgra_layers[1] = {&bgra_layer};
  EXPECT_EQ(fl_compositor_opengl_get_frame_format(bgra_layers, 1), GL_BGRA_EXT);

  FlutterBackingStore rgba_backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.type = kFlutterOpenGLTargetTypeFramebuffer,
                  .framebuffer = {.target = GL_RGBA8}}};
  FlutterLayer rgba_layer = {.type = kFlutterLayerContentTypeBackingStore,
                             .backing_store = &rgba_backing_store};
  const FlutterLayer* rgba_layers[1] = {&rgba_layer};
  EXPECT_EQ(fl_compositor_opengl_get_frame_format(rgba_layers, 1), GL_RGBA);
}

// Frames with nothing to match the format of fall back to RGBA.
TEST_F(FlCompositorOpenGLTest, FrameFormatDefaultsToRGBA) {
  EXPECT_EQ(fl_compositor_opengl_get_frame_format(nullptr, 0), GL_RGBA);

  FlutterLayer no_backing_store = {.type = kFlutterLayerContentTypeBackingStore,
                                   .backing_store = nullptr};
  const FlutterLayer* no_backing_store_layers[1] = {&no_backing_store};
  EXPECT_EQ(fl_compositor_opengl_get_frame_format(no_backing_store_layers, 1),
            GL_RGBA);

  FlutterBackingStore software_backing_store = {
      .type = kFlutterBackingStoreTypeSoftware};
  FlutterLayer software_layer = {.type = kFlutterLayerContentTypeBackingStore,
                                 .backing_store = &software_backing_store};
  const FlutterLayer* software_layers[1] = {&software_layer};
  EXPECT_EQ(fl_compositor_opengl_get_frame_format(software_layers, 1), GL_RGBA);

  // fl_engine.cc only ever creates framebuffer backing stores. A texture
  // backing store keeps its format in a different member of the same union, so
  // it must not be read as if it were a framebuffer.
  FlutterBackingStore texture_backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.type = kFlutterOpenGLTargetTypeTexture,
                  .texture = {.target = GL_BGRA8_EXT}}};
  FlutterLayer texture_layer = {.type = kFlutterLayerContentTypeBackingStore,
                                .backing_store = &texture_backing_store};
  const FlutterLayer* texture_layers[1] = {&texture_layer};
  EXPECT_EQ(fl_compositor_opengl_get_frame_format(texture_layers, 1), GL_RGBA);
}

// Platform views have no format of their own, so the format must be taken from
// the backing stores around them rather than from whichever layer comes first.
TEST_F(FlCompositorOpenGLTest, FrameFormatSkipsPlatformViews) {
  FlutterPlatformView platform_view = {.identifier = 1};
  FlutterLayer platform_view_layer = {
      .type = kFlutterLayerContentTypePlatformView,
      .platform_view = &platform_view};

  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.type = kFlutterOpenGLTargetTypeFramebuffer,
                  .framebuffer = {.target = GL_BGRA8_EXT}}};
  FlutterLayer backing_store_layer = {
      .type = kFlutterLayerContentTypeBackingStore,
      .backing_store = &backing_store};

  const FlutterLayer* layers[2] = {&platform_view_layer, &backing_store_layer};
  EXPECT_EQ(fl_compositor_opengl_get_frame_format(layers, 2), GL_BGRA_EXT);
}

// Regression test: the format must come from the layers, never from what the
// driver is capable of. Mesa advertises GL_EXT_texture_format_BGRA8888 while
// the engine still renders RGBA, so choosing BGRA from the extension gives a
// framebuffer that doesn't match the frame and composites to nothing.
TEST_F(FlCompositorOpenGLTest, FrameFormatIgnoresTextureFormatExtension) {
  ON_CALL(epoxy, epoxy_has_gl_extension(::testing::_))
      .WillByDefault(::testing::Return(true));

  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.type = kFlutterOpenGLTargetTypeFramebuffer,
                  .framebuffer = {.target = GL_RGBA8}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store};
  const FlutterLayer* layers[1] = {&layer};
  EXPECT_EQ(fl_compositor_opengl_get_frame_format(layers, 1), GL_RGBA);
}

// With a painted region, only that part of the target is replaced: the scissor
// test limits the clear and the composite to it.
TEST_F(FlCompositorOpenGLTest, CompositePaintedRegion) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;
  compositor = fl_compositor_opengl_new(opengl_manager);
  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};
  FlutterRect painted_region = {
      .left = 10, .top = 20, .right = 30, .bottom = 50};

  // Restoring the scissor box sets it again.
  EXPECT_CALL(epoxy,
              glScissor(::testing::_, ::testing::_, ::testing::_, ::testing::_))
      .Times(::testing::AnyNumber());
  // OpenGL's origin is at the bottom-left.
  EXPECT_CALL(epoxy, glScissor(10, 50, 20, 30));
  EXPECT_CALL(epoxy, glClear(GL_COLOR_BUFFER_BIT)).WillOnce([]() {
    EXPECT_EQ(glIsEnabled(GL_SCISSOR_TEST), GL_TRUE);
  });
  glDisable(GL_SCISSOR_TEST);

  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1,
                                          &painted_region);
  }).join();

  // The scissor test is restored.
  EXPECT_EQ(glIsEnabled(GL_SCISSOR_TEST), GL_FALSE);
}

// Without a painted region, the whole target is replaced.
TEST_F(FlCompositorOpenGLTest, CompositeWithoutPaintedRegion) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;
  compositor = fl_compositor_opengl_new(opengl_manager);
  g_autoptr(FlFramebuffer) target =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  EXPECT_CALL(epoxy, glClear(GL_COLOR_BUFFER_BIT)).WillOnce([]() {
    EXPECT_EQ(glIsEnabled(GL_SCISSOR_TEST), GL_FALSE);
  });
  glEnable(GL_SCISSOR_TEST);

  std::thread([&]() {
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fl_framebuffer_get_id(target));
    fl_compositor_opengl_composite_layers(compositor, layers, 1, nullptr);
  }).join();
}

TEST_F(FlCompositorOpenGLTest, GetPaintedRect) {
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .offset = {0, 0},
                        .size = {100, 80}};
  const FlutterLayer* layers[1] = {&layer};
  GdkRectangle rect;

  FlutterRect painted_region = {
      .left = 10, .top = 20, .right = 30, .bottom = 50};
  EXPECT_TRUE(
      fl_compositor_opengl_get_painted_rect(layers, 1, &painted_region, &rect));
  EXPECT_EQ(rect.x, 10);
  EXPECT_EQ(rect.y, 30);
  EXPECT_EQ(rect.width, 20);
  EXPECT_EQ(rect.height, 30);

  // Clipped to the frame.
  FlutterRect outside_region = {
      .left = -10, .top = 70, .right = 200, .bottom = 90};
  EXPECT_TRUE(
      fl_compositor_opengl_get_painted_rect(layers, 1, &outside_region, &rect));
  EXPECT_EQ(rect.x, 0);
  EXPECT_EQ(rect.y, 0);
  EXPECT_EQ(rect.width, 100);
  EXPECT_EQ(rect.height, 10);

  EXPECT_FALSE(
      fl_compositor_opengl_get_painted_rect(layers, 1, nullptr, &rect));

  // A frame without layers is cleared whole.
  EXPECT_FALSE(fl_compositor_opengl_get_painted_rect(nullptr, 0,
                                                     &painted_region, &rect));
}
