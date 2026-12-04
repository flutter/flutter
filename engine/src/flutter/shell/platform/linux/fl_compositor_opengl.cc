// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "fl_compositor_opengl.h"

#include <epoxy/egl.h>
#include <epoxy/gl.h>

#include <algorithm>
#include <cmath>
#include <cstring>

#include "flutter/common/constants.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/linux/fl_compositor_opengl_shader.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_framebuffer.h"

struct _FlCompositorOpenGL {
  GObject parent_instance;

  // TRUE if glBlitFramebuffer can be used to composite the first layer.
  gboolean can_blit;

  // TRUE if fences can be used to synchronize frames with other contexts.
  gboolean can_fence;

  // Flutter OpenGL contexts.
  FlOpenGLManager* opengl_manager;

  // Shader program used to composite layers.
  FlCompositorOpenGLShader* shader;
};

G_DEFINE_TYPE(FlCompositorOpenGL, fl_compositor_opengl, G_TYPE_OBJECT)

static void fl_compositor_opengl_dispose(GObject* object) {
  FlCompositorOpenGL* self = FL_COMPOSITOR_OPENGL(object);

  g_clear_object(&self->shader);
  g_clear_object(&self->opengl_manager);

  G_OBJECT_CLASS(fl_compositor_opengl_parent_class)->dispose(object);
}

static void fl_compositor_opengl_class_init(FlCompositorOpenGLClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = fl_compositor_opengl_dispose;
}

static void fl_compositor_opengl_init(FlCompositorOpenGL* self) {}

FlCompositorOpenGL* fl_compositor_opengl_new(FlOpenGLManager* opengl_manager) {
  FlCompositorOpenGL* self = FL_COMPOSITOR_OPENGL(
      g_object_new(fl_compositor_opengl_get_type(), nullptr));

  self->opengl_manager = FL_OPENGL_MANAGER(g_object_ref(opengl_manager));
  self->shader = fl_compositor_opengl_shader_new(opengl_manager);

  // Determine once whether glBlitFramebuffer is available on this driver.
  fl_opengl_manager_make_platform_current(opengl_manager);
  self->can_blit = fl_opengl_manager_can_blit(opengl_manager);
  self->can_fence = fl_opengl_manager_can_fence(opengl_manager);

  return self;
}

static void composite_layer(FlCompositorOpenGL* self,
                            FlFramebuffer* framebuffer,
                            double x,
                            double y,
                            int width,
                            int height) {
  double scale_x =
      static_cast<double>(fl_framebuffer_get_width(framebuffer)) / width;
  double scale_y =
      static_cast<double>(fl_framebuffer_get_height(framebuffer)) / height;
  fl_compositor_opengl_shader_set_offset(self->shader,
                                         (2 * x / width) + scale_x - 1.0,
                                         1.0 - (2 * y / height) - scale_y);
  fl_compositor_opengl_shader_set_scale(self->shader, scale_x, scale_y);

  GLuint texture_id = fl_framebuffer_get_texture_id(framebuffer);
  glBindTexture(GL_TEXTURE_2D, texture_id);

  glDrawArrays(GL_TRIANGLES, 0, 6);
}

gboolean fl_compositor_opengl_get_painted_rect(
    const FlutterLayer** layers,
    size_t layers_count,
    const FlutterRect* painted_region,
    GdkRectangle* rect) {
  if (painted_region == nullptr || layers_count == 0) {
    return FALSE;
  }

  // The frame is the size of the first layer, see
  // fl_compositor_opengl_composite_layers().
  int width = layers[0]->size.width;
  int height = layers[0]->size.height;
  int left =
      std::clamp(static_cast<int>(std::floor(painted_region->left)), 0, width);
  int top =
      std::clamp(static_cast<int>(std::floor(painted_region->top)), 0, height);
  int right = std::clamp(static_cast<int>(std::ceil(painted_region->right)),
                         left, width);
  int bottom = std::clamp(static_cast<int>(std::ceil(painted_region->bottom)),
                          top, height);

  // Flutter's origin is at the top-left, OpenGL's at the bottom-left.
  rect->x = left;
  rect->y = height - bottom;
  rect->width = right - left;
  rect->height = bottom - top;
  return TRUE;
}

void fl_compositor_opengl_composite_layers(FlCompositorOpenGL* self,
                                           const FlutterLayer** layers,
                                           size_t layers_count,
                                           const FlutterRect* painted_region) {
  // Save bindings that are set by this function.  All bindings must be restored
  // to their original values because Skia expects that its bindings have not
  // been altered.
  GLint saved_texture_binding;
  glGetIntegerv(GL_TEXTURE_BINDING_2D, &saved_texture_binding);
  GLint saved_vao_binding;
  glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &saved_vao_binding);
  GLint saved_array_buffer_binding;
  glGetIntegerv(GL_ARRAY_BUFFER_BINDING, &saved_array_buffer_binding);
  GLint saved_read_framebuffer_binding;
  glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &saved_read_framebuffer_binding);
  GLint saved_current_program;
  glGetIntegerv(GL_CURRENT_PROGRAM, &saved_current_program);
  GLboolean saved_scissor_test = glIsEnabled(GL_SCISSOR_TEST);
  GLint saved_scissor_box[4] = {0, 0, 0, 0};
  glGetIntegerv(GL_SCISSOR_BOX, saved_scissor_box);
  GLboolean saved_blend = glIsEnabled(GL_BLEND);
  GLint saved_src_rgb;
  glGetIntegerv(GL_BLEND_SRC_RGB, &saved_src_rgb);
  GLint saved_src_alpha;
  glGetIntegerv(GL_BLEND_SRC_ALPHA, &saved_src_alpha);
  GLint saved_dst_rgb;
  glGetIntegerv(GL_BLEND_DST_RGB, &saved_dst_rgb);
  GLint saved_dst_alpha;
  glGetIntegerv(GL_BLEND_DST_ALPHA, &saved_dst_alpha);
  GLfloat saved_clear_color[4] = {0.0, 0.0, 0.0, 0.0};
  glGetFloatv(GL_COLOR_CLEAR_VALUE, saved_clear_color);

  size_t width = layers_count > 0 ? layers[0]->size.width : 0;
  size_t height = layers_count > 0 ? layers[0]->size.height : 0;

  // FIXME(robert-ancell): The vertex array is the same for all views, but
  // cannot be shared in OpenGL. Find a way to not generate this every time.
  GLuint vao;
  glGenVertexArrays(1, &vao);
  glBindVertexArray(vao);

  glEnable(GL_BLEND);
  glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);

  fl_compositor_opengl_shader_use(self->shader);

  // The scissor test affects blit operations, so it is only enabled to limit
  // them to the painted region. Prevents regressions like:
  // https://github.com/flutter/flutter/issues/140828
  // See OpenGL specification version 4.6, section 18.3.1.
  GdkRectangle painted_rect;
  if (fl_compositor_opengl_get_painted_rect(layers, layers_count,
                                            painted_region, &painted_rect)) {
    glEnable(GL_SCISSOR_TEST);
    glScissor(painted_rect.x, painted_rect.y, painted_rect.width,
              painted_rect.height);
  } else {
    glDisable(GL_SCISSOR_TEST);
  }

  glClearColor(0.0, 0.0, 0.0, 0.0);
  glClear(GL_COLOR_BUFFER_BIT);

  gboolean first_layer = TRUE;
  for (size_t i = 0; i < layers_count; ++i) {
    const FlutterLayer* layer = layers[i];
    switch (layer->type) {
      case kFlutterLayerContentTypeBackingStore: {
        const FlutterBackingStore* backing_store = layer->backing_store;
        FlFramebuffer* layer_framebuffer =
            FL_FRAMEBUFFER(backing_store->open_gl.framebuffer.user_data);
        // The first layer can be blitted, and following layers composited with
        // this. If glBlitFramebuffer is unavailable, composite the first layer
        // with the shader instead.
        if (first_layer && self->can_blit) {
          glBindFramebuffer(GL_READ_FRAMEBUFFER,
                            fl_framebuffer_get_id(layer_framebuffer));
          // Flutter layer offsets have the origin at the top-left, OpenGL has
          // the origin at the bottom-left.
          GLint x0 = layer->offset.x;
          GLint y0 = height - (layer->offset.y + layer->size.height);
          GLint layer_width = layer->size.width;
          GLint layer_height = layer->size.height;
          glBlitFramebuffer(0, 0, layer_width, layer_height, x0, y0,
                            x0 + layer_width, y0 + layer_height,
                            GL_COLOR_BUFFER_BIT, GL_NEAREST);
        } else {
          composite_layer(self, layer_framebuffer, layer->offset.x,
                          layer->offset.y, width, height);
        }
        first_layer = FALSE;
      } break;
      case kFlutterLayerContentTypePlatformView: {
        // TODO(robert-ancell) Not implemented -
        // https://github.com/flutter/flutter/issues/41724
      } break;
    }
  }
  glFlush();

  glDeleteVertexArrays(1, &vao);

  if (saved_blend) {
    glEnable(GL_BLEND);
  } else {
    glDisable(GL_BLEND);
  }
  if (saved_scissor_test) {
    glEnable(GL_SCISSOR_TEST);
  } else {
    glDisable(GL_SCISSOR_TEST);
  }
  glScissor(saved_scissor_box[0], saved_scissor_box[1], saved_scissor_box[2],
            saved_scissor_box[3]);

  glClearColor(saved_clear_color[0], saved_clear_color[1], saved_clear_color[2],
               saved_clear_color[3]);
  glBindTexture(GL_TEXTURE_2D, saved_texture_binding);
  glBindVertexArray(saved_vao_binding);
  glBindBuffer(GL_ARRAY_BUFFER, saved_array_buffer_binding);
  glBindFramebuffer(GL_READ_FRAMEBUFFER, saved_read_framebuffer_binding);
  glUseProgram(saved_current_program);
  glBlendFuncSeparate(saved_src_rgb, saved_dst_rgb, saved_src_alpha,
                      saved_dst_alpha);
}

FlOpenGLManager* fl_compositor_opengl_get_opengl_manager(
    FlCompositorOpenGL* self) {
  g_return_val_if_fail(FL_IS_COMPOSITOR_OPENGL(self), nullptr);
  return self->opengl_manager;
}

gboolean fl_compositor_opengl_can_fence(FlCompositorOpenGL* self) {
  g_return_val_if_fail(FL_IS_COMPOSITOR_OPENGL(self), FALSE);
  return self->can_fence;
}

GLint fl_compositor_opengl_get_frame_format(const FlutterLayer** layers,
                                            size_t layers_count) {
  // Every backing store in a frame is created by the same engine code from
  // context-wide capabilities, so they all share a format and the first one
  // describes the frame. Layers that aren't OpenGL framebuffer backing stores,
  // e.g. platform views, don't have a format to match; fl_engine.cc only
  // creates framebuffers, so there is nothing else to read a format from.
  for (size_t i = 0; i < layers_count; i++) {
    const FlutterLayer* layer = layers[i];
    if (layer == nullptr ||
        layer->type != kFlutterLayerContentTypeBackingStore ||
        layer->backing_store == nullptr ||
        layer->backing_store->type != kFlutterBackingStoreTypeOpenGL ||
        layer->backing_store->open_gl.type !=
            kFlutterOpenGLTargetTypeFramebuffer) {
      continue;
    }

    return layer->backing_store->open_gl.framebuffer.target == GL_BGRA8_EXT
               ? GL_BGRA_EXT
               : GL_RGBA;
  }

  return GL_RGBA;
}
