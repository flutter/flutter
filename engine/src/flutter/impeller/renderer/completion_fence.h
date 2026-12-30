// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_COMPLETION_FENCE_H_
#define FLUTTER_IMPELLER_RENDERER_COMPLETION_FENCE_H_

#include <chrono>

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      Marks a point in the commands a context has issued, for
///             finding out when the GPU has finished everything before it.
///
///             Only backends whose command buffer completions do not already
///             wait for the GPU provide one. See
///             `Context::CreateCompletionFence`.
///
class CompletionFence {
 public:
  virtual ~CompletionFence() = default;

  //----------------------------------------------------------------------------
  /// @brief      Waits for the GPU to pass the fence. A zero timeout polls.
  ///
  ///             Must be called on a thread that can use the context.
  ///
  /// @return     Whether the GPU has passed the fence. Also true when the
  ///             wait cannot be performed, so that a caller never waits on a
  ///             fence that cannot signal.
  ///
  virtual bool Wait(std::chrono::nanoseconds timeout) = 0;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_COMPLETION_FENCE_H_
