// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_LIB_GPU_PIPELINE_PREPARATION_H_
#define FLUTTER_LIB_GPU_PIPELINE_PREPARATION_H_

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

#include "flutter/fml/closure.h"
#include "flutter/fml/macros.h"

namespace flutter {
namespace gpu {

/// Counts the backend pipelines a context builds, so that an app can tell
/// what its draws waited for. Safe to use from any thread.
struct PipelineCounters {
  /// Builds started ahead of the draws that use them.
  std::atomic<uint64_t> prepared = 0;
  /// Prepared builds that finished with a usable pipeline.
  std::atomic<uint64_t> built = 0;
  /// Prepared builds that failed.
  std::atomic<uint64_t> failed = 0;
  /// Builds a draw had to wait for.
  std::atomic<uint64_t> compiled_at_draw = 0;
};

/// The build of a backend pipeline, started ahead of the draws that use it.
///
/// Every request for the same pipeline and state shares one. Safe to use from
/// any thread.
class PipelinePreparation {
 public:
  /// Mirrors the Dart `PipelineStatus` enum, which crosses as its index.
  enum class Status : int {
    kPending = 0,
    kReady = 1,
    kFailed = 2,
  };

  PipelinePreparation();

  ~PipelinePreparation();

  Status GetStatus() const { return status_.load(std::memory_order_acquire); }

  /// Why the build failed. Empty unless the status is `kFailed`.
  std::string GetError() const;

  /// Runs [callback] once the build finishes, on the thread that finishes it.
  /// If it already finished, [callback] runs before this returns.
  void WhenComplete(fml::closure callback);

  /// Finishes the build as `kReady` or `kFailed`. Returns false, changing
  /// nothing, if it already finished.
  bool Complete(Status status, std::string error = "");

 private:
  std::atomic<Status> status_ = Status::kPending;
  mutable std::mutex mutex_;
  std::string error_;
  std::vector<fml::closure> callbacks_;

  FML_DISALLOW_COPY_AND_ASSIGN(PipelinePreparation);
};

}  // namespace gpu
}  // namespace flutter

#endif  // FLUTTER_LIB_GPU_PIPELINE_PREPARATION_H_
