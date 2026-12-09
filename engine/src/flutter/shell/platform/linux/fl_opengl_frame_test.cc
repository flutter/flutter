// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_opengl_frame.h"

#include <epoxy/gl.h>

#include "flutter/shell/platform/linux/fl_compositor_opengl.h"
#include "flutter/shell/platform/linux/fl_framebuffer.h"
#include "flutter/shell/platform/linux/fl_opengl_manager.h"
#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "flutter/shell/platform/linux/testing/mock_epoxy.h"
#include "gtest/gtest.h"

class FlOpenGLFrameTest : public flutter::testing::LinuxTest {
 protected:
  void SetUp() override {
    opengl_manager = fl_opengl_manager_new();
    compositor = fl_compositor_opengl_new(opengl_manager);
  }

  ~FlOpenGLFrameTest() override {
    g_clear_object(&compositor);
    g_clear_object(&opengl_manager);
  }

  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  FlOpenGLManager* opengl_manager = nullptr;
  FlCompositorOpenGL* compositor = nullptr;
};

TEST_F(FlOpenGLFrameTest, GetSizeInitiallyZero) {
  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  size_t frame_width = 123;
  size_t frame_height = 456;
  fl_opengl_frame_get_size(frame, &frame_width, &frame_height);
  EXPECT_EQ(frame_width, 0u);
  EXPECT_EQ(frame_height, 0u);
}

TEST_F(FlOpenGLFrameTest, CompositeRGBA) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_RGBA8, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  EXPECT_CALL(epoxy, glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, width, height, 0,
                                  GL_RGBA, GL_UNSIGNED_BYTE, nullptr));

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);

  size_t frame_width = 0;
  size_t frame_height = 0;
  fl_opengl_frame_get_size(frame, &frame_width, &frame_height);
  EXPECT_EQ(frame_width, width);
  EXPECT_EQ(frame_height, height);
}

TEST_F(FlOpenGLFrameTest, CompositeBGRA) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_BGRA_EXT, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_BGRA8_EXT, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  EXPECT_CALL(epoxy, glTexImage2D(GL_TEXTURE_2D, 0, GL_BGRA_EXT, width, height,
                                  0, GL_BGRA_EXT, GL_UNSIGNED_BYTE, nullptr));

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);

  size_t frame_width = 0;
  size_t frame_height = 0;
  fl_opengl_frame_get_size(frame, &frame_width, &frame_height);
  EXPECT_EQ(frame_width, width);
  EXPECT_EQ(frame_height, height);
}

TEST_F(FlOpenGLFrameTest, ZeroSizeClearsFrame) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_RGBA8, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);

  size_t frame_width = 0;
  size_t frame_height = 0;
  fl_opengl_frame_get_size(frame, &frame_width, &frame_height);
  EXPECT_EQ(frame_width, width);
  EXPECT_EQ(frame_height, height);

  FlutterLayer zero_layer = {.type = kFlutterLayerContentTypeBackingStore,
                             .backing_store = &backing_store,
                             .offset = {0, 0},
                             .size = {0, 0}};
  const FlutterLayer* zero_layers[1] = {&zero_layer};
  fl_opengl_frame_composite(frame, compositor, zero_layers, 1, nullptr);

  fl_opengl_frame_get_size(frame, &frame_width, &frame_height);
  EXPECT_EQ(frame_width, 0u);
  EXPECT_EQ(frame_height, 0u);
}

// A frame with nothing to rasterize (e.g. everything painted is fully
// transparent) has no layers. The previous frame must not be shown again.
TEST_F(FlOpenGLFrameTest, NoLayersClearsFrame) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_RGBA8, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);

  EXPECT_CALL(epoxy, glClear(GL_COLOR_BUFFER_BIT));

  fl_opengl_frame_composite(frame, compositor, nullptr, 0, nullptr);

  // The frame is kept at the same size so it still matches the window and is
  // drawn, showing the view background rather than the previous frame.
  size_t frame_width = 0;
  size_t frame_height = 0;
  fl_opengl_frame_get_size(frame, &frame_width, &frame_height);
  EXPECT_EQ(frame_width, width);
  EXPECT_EQ(frame_height, height);
}

// A frame with no layers received before any content has been rendered has
// nothing to clear.
TEST_F(FlOpenGLFrameTest, NoLayersWithoutFrame) {
  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();

  EXPECT_CALL(epoxy, glClear).Times(0);

  fl_opengl_frame_composite(frame, compositor, nullptr, 0, nullptr);

  size_t frame_width = 123;
  size_t frame_height = 456;
  fl_opengl_frame_get_size(frame, &frame_width, &frame_height);
  EXPECT_EQ(frame_width, 0u);
  EXPECT_EQ(frame_height, 0u);
}

// Frames are copied into CPU memory so they can be used in the OpenGL context
// GTK draws with, which doesn't share objects with the Flutter context.
TEST_F(FlOpenGLFrameTest, CompositeReadsBackPixels) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_RGBA8, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  EXPECT_CALL(epoxy, glReadPixels(0, 0, width, height, GL_RGBA,
                                  GL_UNSIGNED_BYTE, ::testing::NotNull()));

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);
}

// Checks a frame does not pay for a second synchronization - glReadPixels()
// already waits for the frame to be rendered.
TEST_F(FlOpenGLFrameTest, CompositeNotSynchronizedTwice) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_RGBA8, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  EXPECT_CALL(epoxy, glFinish()).Times(0);

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);
}

TEST_F(FlOpenGLFrameTest, DrawWithoutFrame) {
  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();

  cairo_surface_t* surface =
      cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 100, 100);
  cairo_t* cr = cairo_create(surface);

  EXPECT_FALSE(fl_opengl_frame_draw(frame, cr, nullptr, 1, 100, 100));

  cairo_destroy(cr);
  cairo_surface_destroy(surface);
}

// The composited frame is uploaded from CPU memory into a texture in the
// context being drawn with, then discarded once drawn.
TEST_F(FlOpenGLFrameTest, DrawUploadsPixels) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_RGBA8, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);

  cairo_surface_t* surface =
      cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width, height);
  cairo_t* cr = cairo_create(surface);

  EXPECT_CALL(epoxy,
              glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, width, height, 0, GL_RGBA,
                           GL_UNSIGNED_BYTE, ::testing::NotNull()));
  EXPECT_CALL(epoxy, glDeleteTextures(1, ::testing::NotNull()));

  EXPECT_TRUE(fl_opengl_frame_draw(frame, cr, nullptr, 1, width, height));

  // Check the texture was deleted by the draw, not by the later teardown of
  // the frame and framebuffer.
  ::testing::Mock::VerifyAndClearExpectations(&epoxy);

  cairo_destroy(cr);
  cairo_surface_destroy(surface);
}

// A painted region is composited and copied into a frame that holds the
// previous one, leaving the rest of it.
TEST_F(FlOpenGLFrameTest, CompositePaintedRegion) {
  constexpr size_t width = 100;
  constexpr size_t height = 100;

  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGBA, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_RGBA8, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};
  FlutterRect painted_region = {
      .left = 10, .top = 20, .right = 30, .bottom = 50};

  EXPECT_FALSE(fl_opengl_frame_is_complete(frame));

  // A new frame does not hold a previous one around the painted region.
  fl_opengl_frame_composite(frame, compositor, layers, 1, &painted_region);
  EXPECT_FALSE(fl_opengl_frame_is_complete(frame));

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);
  EXPECT_TRUE(fl_opengl_frame_is_complete(frame));

  // Only the rows painted are copied, counted from the bottom.
  EXPECT_CALL(epoxy, glReadPixels(0, 50, width, 30, GL_RGBA, GL_UNSIGNED_BYTE,
                                  ::testing::_));
  fl_opengl_frame_composite(frame, compositor, layers, 1, &painted_region);
  EXPECT_TRUE(fl_opengl_frame_is_complete(frame));
}

// A resized frame no longer holds the previous one.
TEST_F(FlOpenGLFrameTest, CompositePaintedRegionAfterResize) {
  g_autoptr(FlOpenGLFrame) frame = fl_opengl_frame_new();
  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGBA, 200, 200, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {
          .type = kFlutterOpenGLTargetTypeFramebuffer,
          .framebuffer = {.target = GL_RGBA8, .user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {100, 100}};
  const FlutterLayer* layers[1] = {&layer};
  FlutterRect painted_region = {
      .left = 10, .top = 20, .right = 30, .bottom = 50};

  fl_opengl_frame_composite(frame, compositor, layers, 1, nullptr);
  EXPECT_TRUE(fl_opengl_frame_is_complete(frame));

  layer.size = {200, 200};
  fl_opengl_frame_composite(frame, compositor, layers, 1, &painted_region);
  EXPECT_FALSE(fl_opengl_frame_is_complete(frame));
}
