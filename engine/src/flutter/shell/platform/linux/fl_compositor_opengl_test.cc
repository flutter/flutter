// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <optional>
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

  std::lock_guard<std::mutex> lock(epoxy.egl_made_current_mutex);
  EXPECT_THAT(epoxy.egl_made_current,
              ::testing::Contains(::testing::Ne(EGL_NO_CONTEXT)));
  EXPECT_THAT(epoxy.egl_made_current,
              ::testing::Not(::testing::Contains(
                  fl_opengl_manager_get_context(opengl_manager))));
}

// GDK uses GLX on X11, and libglvnd refuses to make a GLX context current on a
// thread that has an EGL context current. So nothing done on the platform
// thread may leave one current, or the next window GDK paints fails with
// BadAccess (https://github.com/flutter/flutter/issues/186577).
TEST_F(FlCompositorOpenGLTest, NewReleasesContext) {
  compositor = fl_compositor_opengl_new(opengl_manager);

  EXPECT_EQ(epoxy.egl_current_context, EGL_NO_CONTEXT);
}

// The reverse also holds: libglvnd won't make an EGL context current while GDK
// has a GLX context current, so GDK's must be released before the compositor
// takes the platform context, or a second window's compositor is never set up.
TEST_F(FlCompositorOpenGLTest, NewReleasesGdkContextFirst) {
  ::testing::NiceMock<flutter::testing::MockGtk> gtk;
  std::optional<size_t> made_current_when_gdk_released;
  EXPECT_CALL(gtk, gdk_gl_context_clear_current)
      .WillOnce([this, &made_current_when_gdk_released]() {
        std::lock_guard<std::mutex> lock(epoxy.egl_made_current_mutex);
        made_current_when_gdk_released = epoxy.egl_made_current.size();
      })
      .WillRepeatedly(::testing::Return());

  compositor = fl_compositor_opengl_new(opengl_manager);

  EXPECT_EQ(made_current_when_gdk_released, 0u);
}

TEST_F(FlCompositorOpenGLTest, DisposeReleasesGdkContextFirst) {
  ::testing::NiceMock<flutter::testing::MockGtk> gtk;
  compositor = fl_compositor_opengl_new(opengl_manager);
  size_t made_current_before_dispose;
  {
    std::lock_guard<std::mutex> lock(epoxy.egl_made_current_mutex);
    made_current_before_dispose = epoxy.egl_made_current.size();
  }
  std::optional<size_t> made_current_when_gdk_released;
  EXPECT_CALL(gtk, gdk_gl_context_clear_current)
      .WillOnce([this, &made_current_when_gdk_released]() {
        std::lock_guard<std::mutex> lock(epoxy.egl_made_current_mutex);
        made_current_when_gdk_released = epoxy.egl_made_current.size();
      })
      .WillRepeatedly(::testing::Return());

  g_clear_object(&compositor);

  EXPECT_EQ(made_current_when_gdk_released, made_current_before_dispose);
}

// Windows are destroyed on the platform thread too, and disposal needs a
// context current to delete the compositor's GL objects.
TEST_F(FlCompositorOpenGLTest, DisposeReleasesContext) {
  compositor = fl_compositor_opengl_new(opengl_manager);
  size_t made_current_before_dispose;
  {
    std::lock_guard<std::mutex> lock(epoxy.egl_made_current_mutex);
    made_current_before_dispose = epoxy.egl_made_current.size();
  }

  g_clear_object(&compositor);

  {
    std::lock_guard<std::mutex> lock(epoxy.egl_made_current_mutex);
    EXPECT_GT(epoxy.egl_made_current.size(), made_current_before_dispose);
  }
  EXPECT_EQ(epoxy.egl_current_context, EGL_NO_CONTEXT);
}

// The layers replace the target contents, so a frame with nothing to
// rasterize (which has no layers) clears the previous frame.
TEST_F(FlCompositorOpenGLTest, CompositeNoLayers) {
  compositor = fl_compositor_opengl_new(opengl_manager);

  EXPECT_CALL(epoxy, glClear(GL_COLOR_BUFFER_BIT));

  fl_compositor_opengl_composite_layers(compositor, nullptr, 0);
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
    fl_compositor_opengl_composite_layers(compositor, layers, 1);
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
    fl_compositor_opengl_composite_layers(compositor, layers, 1);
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
    fl_compositor_opengl_composite_layers(compositor, layers, 1);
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
    fl_compositor_opengl_composite_layers(compositor, layers, 1);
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
    fl_compositor_opengl_composite_layers(compositor, layers, 1);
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
    fl_compositor_opengl_composite_layers(compositor, layers, 1);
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
    fl_compositor_opengl_composite_layers(compositor, layers, 1);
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
