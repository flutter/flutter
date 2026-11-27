// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_compositor_opengl_private.h"

// GTK3 renderers own the destination frame. The compositor only draws into
// the framebuffer bound by the caller and does not retain a frame for later
// presentation.
gboolean fl_compositor_opengl_composite_layers(FlCompositorOpenGL* self,
                                               const FlutterLayer** layers,
                                               size_t layers_count) {
  const size_t width = layers_count > 0 ? layers[0]->size.width : 0;
  const size_t height = layers_count > 0 ? layers[0]->size.height : 0;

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

  GLuint vao;
  glGenVertexArrays(1, &vao);
  glBindVertexArray(vao);
  glBindBuffer(GL_ARRAY_BUFFER, self->vertex_buffer);
  GLint position_location = glGetAttribLocation(self->program, "position");
  glEnableVertexAttribArray(position_location);
  glVertexAttribPointer(position_location, 2, GL_FLOAT, GL_FALSE,
                        sizeof(GLfloat) * 4, 0);
  GLint texcoord_location = glGetAttribLocation(self->program, "in_texcoord");
  glEnableVertexAttribArray(texcoord_location);
  glVertexAttribPointer(texcoord_location, 2, GL_FLOAT, GL_FALSE,
                        sizeof(GLfloat) * 4,
                        reinterpret_cast<void*>(sizeof(GLfloat) * 2));

  glEnable(GL_BLEND);
  glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
  glUseProgram(self->program);
  glDisable(GL_SCISSOR_TEST);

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
          fl_compositor_opengl_blit_layer(layer, height);
        } else {
          fl_compositor_opengl_composite_layer(self, layer_framebuffer,
                                               layer->offset.x, layer->offset.y,
                                               width, height);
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

  glClearColor(saved_clear_color[0], saved_clear_color[1], saved_clear_color[2],
               saved_clear_color[3]);
  glBindTexture(GL_TEXTURE_2D, saved_texture_binding);
  glBindVertexArray(saved_vao_binding);
  glBindBuffer(GL_ARRAY_BUFFER, saved_array_buffer_binding);
  glBindFramebuffer(GL_READ_FRAMEBUFFER, saved_read_framebuffer_binding);
  glUseProgram(saved_current_program);
  glBlendFuncSeparate(saved_src_rgb, saved_dst_rgb, saved_src_alpha,
                      saved_dst_alpha);
  return TRUE;
}

FlCompositorOpenGL* fl_compositor_opengl_new(FlOpenGLManager* opengl_manager,
                                             gboolean shareable) {
  g_autoptr(FlTaskRunner) task_runner = fl_task_runner_new(nullptr);
  return fl_compositor_opengl_new(task_runner, opengl_manager, shareable);
}

void fl_compositor_opengl_get_frame_size(FlCompositorOpenGL* compositor,
                                         size_t* width,
                                         size_t* height) {
  fl_compositor_get_frame_size(FL_COMPOSITOR(compositor), width, height);
}

gboolean fl_compositor_opengl_render(FlCompositorOpenGL* compositor,
                                     cairo_t* cr,
                                     GdkWindow* window) {
  return fl_compositor_render(FL_COMPOSITOR(compositor), cr, window, FALSE);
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
