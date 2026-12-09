// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WINDOW_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WINDOW_H_

#include <cmath>
#include <string>

#include "flutter/shell/platform/linux_next/input_handler.h"

namespace flutter {

class RenderBuffer;

// A top-level window showing Flutter content. Implemented by each display
// backend.
//
// The window is configured on the platform thread, but contents are presented
// from the raster thread.
class Window {
 public:
  class Delegate {
   public:
    virtual ~Delegate() = default;

    // Called when the window size or scale changes.
    virtual void OnWindowConfigure() = 0;

    // Called when the user requests the window be closed.
    virtual void OnWindowClose() = 0;
  };

  struct Params {
    // The initial logical size of the content.
    int width = 0;
    int height = 0;
    std::string application_id;
  };

  virtual ~Window() = default;

  // The size of the content in logical pixels. May be called from any
  // thread.
  virtual int width() const = 0;
  virtual int height() const = 0;

  // The number of physical pixels per logical pixel. May be called from any
  // thread.
  virtual double scale() const = 0;

  // The size of the content in physical pixels.
  int physical_width() const { return std::lround(width() * scale()); }
  int physical_height() const { return std::lround(height() * scale()); }

  virtual void SetTitle(const std::string& title) = 0;

  // Sends input events on the window to |handler|, or stops sending them if
  // |handler| is nullptr. The handler must be removed before it is
  // destroyed.
  virtual void SetInputHandler(InputHandler* handler) = 0;

  // Sends keyboard events to |handler| while the window has keyboard focus,
  // or stops sending them if |handler| is nullptr. The handler must be
  // removed before it is destroyed.
  virtual void SetKeyboardHandler(KeyboardHandler* handler) = 0;

  // Sets the cursor shown while the pointer is over the window. |shape| is
  // a wp_cursor_shape_device_v1 shape, or kHiddenCursorShape. Does nothing
  // if the pointer is not over the window, so the cursor must be set again
  // when the pointer enters.
  virtual void SetCursor(uint32_t shape) = 0;

  // Shows |buffer| in the window. The buffer is rendered with OpenGL
  // conventions (bottom row first).
  //
  // Called on the raster thread with the render context current, after
  // RenderBuffer::PrepareToPresent.
  virtual void Present(RenderBuffer* buffer) = 0;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WINDOW_H_
