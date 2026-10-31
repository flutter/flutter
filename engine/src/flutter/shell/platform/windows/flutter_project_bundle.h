// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_WINDOWS_FLUTTER_PROJECT_BUNDLE_H_
#define FLUTTER_SHELL_PLATFORM_WINDOWS_FLUTTER_PROJECT_BUNDLE_H_

#include <filesystem>
#include <optional>
#include <string>
#include <vector>

#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/windows/egl/manager.h"
#include "flutter/shell/platform/windows/public/flutter_windows.h"

namespace flutter {

using UniqueAotDataPtr =
    std::unique_ptr<_FlutterEngineAOTData, FlutterEngineCollectAOTDataFnPtr>;

enum class FlutterGpuPreference {
  NoPreference,
  LowPowerPreference,
  HighPerformancePreference,
};

enum class FlutterUIThreadPolicy {
  Default,
  RunOnPlatformThread,
  RunOnSeparateThread,
};

enum class FlutterAccessibilityMode {
  Default,
  IAccessible,
  IAccessibleEx,
};

enum class FlutterImpellerSwitch {
  Default,
  Enabled,
  Disabled,
};

// The data associated with a Flutter project needed to run it in an engine.
class FlutterProjectBundle {
 public:
  // Creates a new project bundle from the given properties.
  //
  // Treats any relative paths as relative to the directory of this executable.
  explicit FlutterProjectBundle(
      const FlutterDesktopEngineProperties& properties);

  ~FlutterProjectBundle();

  // Whether or not the bundle is valid. This does not check that the paths
  // exist, or contain valid data, just that paths were able to be constructed.
  bool HasValidPaths();

  // Returns the path to the assets directory.
  const std::filesystem::path& assets_path() { return assets_path_; }

  // Returns the path to the ICU data file.
  const std::filesystem::path& icu_path() { return icu_path_; }

  // Returns any switches that should be passed to the engine.
  const std::vector<std::string> GetSwitches();

  // Sets engine switches.
  void SetSwitches(const std::vector<std::string>& switches);

  // Attempts to load AOT data for this bundle. The returned data must be
  // retained until any engine instance it is passed to has been shut down.
  //
  // Logs and returns nullptr on failure.
  UniqueAotDataPtr LoadAotData(const FlutterEngineProcTable& engine_procs);

  // Returns the Dart entrypoint.
  const std::string& dart_entrypoint() const { return dart_entrypoint_; }

  // Returns the command line arguments to be passed through to the Dart
  // entrypoint.
  const std::vector<std::string>& dart_entrypoint_arguments() const {
    return dart_entrypoint_arguments_;
  }

  // Returns the app's GPU preference.
  FlutterGpuPreference gpu_preference() const { return gpu_preference_; }

  // Returns thread policy for running the UI isolate.
  FlutterUIThreadPolicy ui_thread_policy() { return ui_thread_policy_; }

  // Returns the accessibility mode.
  FlutterAccessibilityMode accessibility_mode() const {
    return accessibility_mode_;
  }

  // Returns the Impeller enablement switch.
  FlutterImpellerSwitch impeller_switch() const { return impeller_switch_; }

  // Returns whether the Flutter GPU API is enabled.
  bool enable_flutter_gpu() const { return enable_flutter_gpu_; }

  // Returns the cap on the D3D11 feature level that ANGLE may use, if set.
  std::optional<egl::D3DFeatureLevel> max_d3d_feature_level() const {
    return max_d3d_feature_level_;
  }

  // Whether the Direct3D 12 renderer uses the software adapter. Set through
  // FLUTTER_WINDOWS_D3D12_WARP in debug and profile builds.
  bool d3d12_use_warp() const { return d3d12_use_warp_; }

  // Whether the Direct3D 12 renderer turns the debug layer on. Set through
  // FLUTTER_WINDOWS_D3D12_DEBUG_LAYER in debug and profile builds.
  bool d3d12_debug_layer() const { return d3d12_debug_layer_; }

 private:
  std::filesystem::path assets_path_;
  std::filesystem::path icu_path_;

  // Path to the AOT library file, if any.
  std::filesystem::path aot_library_path_;

  // The Dart entrypoint to launch.
  std::string dart_entrypoint_;

  // Dart entrypoint arguments.
  std::vector<std::string> dart_entrypoint_arguments_;

  // Engine switches.
  std::vector<std::string> engine_switches_;

  // App's GPU preference.
  FlutterGpuPreference gpu_preference_;

  // Thread policy for running the UI isolate.
  FlutterUIThreadPolicy ui_thread_policy_;

  // The current accessibility mode.
  FlutterAccessibilityMode accessibility_mode_;

  // The Impeller enablement switch.
  FlutterImpellerSwitch impeller_switch_ = FlutterImpellerSwitch::Default;

  // Whether the Flutter GPU API is enabled.
  bool enable_flutter_gpu_ = false;

  // Cap on the D3D11 feature level that ANGLE may use. Set from the
  // FLUTTER_WINDOWS_MAX_D3D_FEATURE_LEVEL environment variable in debug and
  // profile builds.
  std::optional<egl::D3DFeatureLevel> max_d3d_feature_level_;

  bool d3d12_use_warp_ = false;

  bool d3d12_debug_layer_ = false;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_WINDOWS_FLUTTER_PROJECT_BUNDLE_H_
