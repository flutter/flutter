// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_FL_ENGINE_VULKAN_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_FL_ENGINE_VULKAN_H_

#include "flutter/shell/platform/linux/fl_opengl_manager.h"
#include "flutter/shell/platform/linux/fl_vulkan_manager.h"

gboolean fl_engine_vulkan_initialize(FlVulkanManager* manager,
                                     FlutterVulkanRendererConfig* config,
                                     GError** error);
gboolean fl_engine_vulkan_probe(FlVulkanManager* manager,
                                FlOpenGLManager* opengl_manager,
                                GError** error);

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_FL_ENGINE_VULKAN_H_
