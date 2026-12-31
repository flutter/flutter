// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_PLAYGROUND_SWITCHES_H_
#define FLUTTER_IMPELLER_PLAYGROUND_SWITCHES_H_

#include <chrono>
#include <optional>

#include "flutter/fml/command_line.h"
#include "impeller/base/flags.h"

namespace impeller {

struct PlaygroundSwitches {
  bool enable_playground = false;
  // If specified, the playgrounds will render for at least the duration
  // specified in the timeout. If the timeout is zero, exactly one frame will be
  // rendered in the playground.
  std::optional<std::chrono::milliseconds> timeout;
  bool enable_vulkan_validation = false;
  //----------------------------------------------------------------------------
  /// Enable the synchronization validation feature of the Vulkan validation
  /// layers. This implies `enable_vulkan_validation`. Synchronization
  /// validation adds significant CPU overhead so it is only intended to be
  /// enabled for a select set of tests.
  ///
  bool enable_vulkan_sync_validation = false;
  //----------------------------------------------------------------------------
  /// Seek a SwiftShader library in known locations and use it when running
  /// Vulkan. It is a fatal error to provide this option and not have the test
  /// find a SwiftShader implementation.
  ///
  bool use_swiftshader = false;
  /// Attempt to use Angle on the system instead of the available OpenGL ES
  /// implementation. This is on-by-default on macOS due to the broken-ness in
  /// the deprecated OpenGL implementation. On other platforms, it this opt-in
  /// via the flag with the system OpenGL ES implementation used by fault.
  ///
  bool use_angle = false;

  //----------------------------------------------------------------------------
  /// Run playground tests parameterized on the Direct3D 11 backend. The D3D11
  /// backend is experimental, so its playground tests are skipped unless this
  /// is specified via `--enable_d3d11_playground`.
  ///
  bool enable_d3d11_playground = false;

  /// Whether the Playground instance can share contexts among multiple
  /// instantiations. This value is initialized by the Playground before
  /// it instantiates the |PlaygroundImpl| object. Implementations are free
  /// to share or not share contexts if this switch is true, but must create
  /// a new context for each Impl object created if the value is false.
  bool can_share_context = true;

  bool enable_wide_gamut = false;

  Flags flags;

  PlaygroundSwitches();

  explicit PlaygroundSwitches(const fml::CommandLine& args);

  bool operator==(const PlaygroundSwitches&) const = default;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_PLAYGROUND_SWITCHES_H_
