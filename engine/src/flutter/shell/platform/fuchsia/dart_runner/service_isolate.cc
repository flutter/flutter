// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/fuchsia/dart_runner/service_isolate.h"

#include <memory>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/fuchsia/dart_runner/builtin_libraries.h"
#include "flutter/shell/platform/fuchsia/dart_runner/dart_component_controller.h"
#include "third_party/dart/runtime/include/bin/dart_io_api.h"
#include "third_party/tonic/converter/dart_converter.h"
#include "third_party/tonic/dart_library_natives.h"
#include "third_party/tonic/dart_microtask_queue.h"
#include "third_party/tonic/dart_state.h"
#include "third_party/tonic/typed_data/typed_list.h"

namespace dart_runner {
namespace {

#if defined(AOT_RUNTIME)
dart_utils::ElfSnapshot elf_snapshot;  // AOT snapshot
#else
dart_utils::MappedResource mapped_isolate_snapshot_data;  // JIT snapshot
dart_utils::MappedResource mapped_vmservice_kernel;       // JIT VM service dill
#endif
tonic::DartLibraryNatives* service_natives = nullptr;

Dart_NativeFunction GetNativeFunction(Dart_Handle name,
                                      int argument_count,
                                      bool* auto_setup_scope) {
  FML_CHECK(service_natives);
  return service_natives->GetNativeFunction(name, argument_count,
                                            auto_setup_scope);
}

const uint8_t* GetSymbol(Dart_NativeFunction native_function) {
  FML_CHECK(service_natives);
  return service_natives->GetSymbol(native_function);
}

#define SHUTDOWN_ON_ERROR(handle)           \
  if (Dart_IsError(handle)) {               \
    *error = strdup(Dart_GetError(handle)); \
    FML_LOG(ERROR) << *error;               \
    Dart_ExitScope();                       \
    Dart_ShutdownIsolate();                 \
    return nullptr;                         \
  }

// TODO(bkonyi): remove once vm_service_entrypoint.dart removes
// _notifyServerState (https://github.com/dart-lang/sdk/issues/64161).
void NotifyServerState(Dart_NativeArguments args) {
  // NOP.
}

void EmbedderInformationCallback(Dart_EmbedderInformation* info) {
  info->version = DART_EMBEDDER_INFORMATION_CURRENT_VERSION;
  info->name = "dart_runner";
  info->current_rss = -1;
  info->max_rss = -1;

  zx_info_task_stats_t task_stats;
  zx_handle_t process = zx_process_self();
  zx_status_t status = zx_object_get_info(
      process, ZX_INFO_TASK_STATS, &task_stats, sizeof(task_stats), NULL, NULL);
  if (status == ZX_OK) {
    info->current_rss =
        task_stats.mem_private_bytes + task_stats.mem_shared_bytes;
  }
}

}  // namespace

Dart_Isolate CreateServiceIsolate(const char* uri,
                                  Dart_IsolateFlags* flags,
                                  char** error) {
  Dart_SetEmbedderInformationCallback(EmbedderInformationCallback);

  const uint8_t *vmservice_data = nullptr, *vmservice_instructions = nullptr;

#if defined(AOT_RUNTIME)
  // The VM service was compiled as a separate AOT ELF snapshot.
  const char* snapshot_path = "/pkg/data/vmservice_snapshot.so";
  if (!elf_snapshot.Load(nullptr, snapshot_path)) {
    *error = strdup("Failed to load snapshot for service isolate");
    FML_LOG(ERROR) << *error;
    return nullptr;
  }
  vmservice_data = elf_snapshot.IsolateData();
  vmservice_instructions = elf_snapshot.IsolateInstrs();
  if (vmservice_data == nullptr || vmservice_instructions == nullptr) {
    *error = strdup("VM service ELF snapshot missing AOT symbols");
    FML_LOG(ERROR) << *error;
    return nullptr;
  }
#else
  // The VM service runs on top of the core snapshot using its compiled kernel.
  const char* snapshot_data_path = "/pkg/data/isolate_core_snapshot_data.bin";
  if (!dart_utils::MappedResource::LoadFromNamespace(
          nullptr, snapshot_data_path, mapped_isolate_snapshot_data)) {
    *error = strdup("Failed to load snapshot for service isolate");
    FML_LOG(ERROR) << *error;
    return nullptr;
  }
  const char* kernel_path = "/pkg/data/vmservice_snapshot.dill";
  if (!dart_utils::MappedResource::LoadFromNamespace(nullptr, kernel_path,
                                                     mapped_vmservice_kernel)) {
    *error = strdup("Failed to load kernel for service isolate");
    FML_LOG(ERROR) << *error;
    return nullptr;
  }
  vmservice_data = mapped_isolate_snapshot_data.address();
#endif

  Dart_IsolateFlags isolate_flags;
  if (flags != nullptr) {
    isolate_flags = *flags;
  } else {
    Dart_IsolateFlagsInitialize(&isolate_flags);
  }
  isolate_flags.is_system_isolate = true;
  isolate_flags.is_service_isolate = true;
  isolate_flags.null_safety = true;

  auto state = std::make_unique<std::shared_ptr<tonic::DartState>>(
      std::make_shared<tonic::DartState>());
  Dart_Isolate isolate = Dart_CreateIsolateGroup(
      uri, DART_VM_SERVICE_ISOLATE_NAME, vmservice_data, vmservice_instructions,
      &isolate_flags, state.get(), state.get(), error);
  if (!isolate) {
    FML_LOG(ERROR) << "Dart_CreateIsolateGroup failed: " << *error;
    return nullptr;
  }

  // Ownership transfers to the Dart VM (freed by IsolateGroupCleanupCallback).
  state.release()->get()->SetIsolate(isolate);

  // Setup native entries.
  if (!service_natives) {
    service_natives = new tonic::DartLibraryNatives();
    service_natives->Register({
        {"VMServiceIO_NotifyServerState", NotifyServerState, 1, true},
    });
  }

  Dart_EnterScope();

#if !defined(AOT_RUNTIME)
  Dart_Handle kernel_library = Dart_LoadLibraryFromKernel(
      mapped_vmservice_kernel.address(), mapped_vmservice_kernel.size());
  SHUTDOWN_ON_ERROR(kernel_library);
  Dart_Handle set_root_result = Dart_SetRootLibrary(kernel_library);
  SHUTDOWN_ON_ERROR(set_root_result);
#endif

  InitBuiltinLibrariesForIsolate(std::string(uri), nullptr, fileno(stdout),
                                 fileno(stderr), zx::channel(), true);

  Dart_Handle library = Dart_RootLibrary();
  SHUTDOWN_ON_ERROR(library);
  Dart_Handle result =
      Dart_SetNativeResolver(library, GetNativeFunction, GetSymbol);
  SHUTDOWN_ON_ERROR(result);

  // _ip = '127.0.0.1'
  result = Dart_SetField(library, Dart_NewStringFromCString("_ip"),
                         Dart_NewStringFromCString("127.0.0.1"));
  SHUTDOWN_ON_ERROR(result);

  // _port = 0
  result = Dart_SetField(library, Dart_NewStringFromCString("_port"),
                         Dart_NewInteger(0));
  SHUTDOWN_ON_ERROR(result);

  // _autoStart = true
  result = Dart_SetField(library, Dart_NewStringFromCString("_autoStart"),
                         Dart_NewBoolean(true));
  SHUTDOWN_ON_ERROR(result);

  // _originCheckDisabled = false
  result =
      Dart_SetField(library, Dart_NewStringFromCString("_originCheckDisabled"),
                    Dart_NewBoolean(false));
  SHUTDOWN_ON_ERROR(result);

  // _authCodesDisabled = false
  result =
      Dart_SetField(library, Dart_NewStringFromCString("_authCodesDisabled"),
                    Dart_NewBoolean(false));
  SHUTDOWN_ON_ERROR(result);

  // _enableServicePortFallback = false
  result = Dart_SetField(
      library, Dart_NewStringFromCString("_enableServicePortFallback"),
      Dart_NewBoolean(false));
  SHUTDOWN_ON_ERROR(result);

  Dart_Handle io_lib = Dart_LookupLibrary(Dart_NewStringFromCString("dart:io"));
  SHUTDOWN_ON_ERROR(io_lib);
  Dart_Handle signal_watch = Dart_Invoke(
      io_lib, Dart_NewStringFromCString("_getWatchSignalInternal"), 0, nullptr);
  SHUTDOWN_ON_ERROR(signal_watch);
  result = Dart_SetField(library, Dart_NewStringFromCString("_signalWatch"),
                         signal_watch);
  SHUTDOWN_ON_ERROR(result);

  // Make runnable.
  Dart_ExitScope();
  Dart_ExitIsolate();
  *error = Dart_IsolateMakeRunnable(isolate);
  if (*error != nullptr) {
    FML_LOG(ERROR) << *error;
    Dart_EnterIsolate(isolate);
    Dart_ShutdownIsolate();
    return nullptr;
  }
  return isolate;
}

}  // namespace dart_runner
