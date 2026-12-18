// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/third_party/tonic/dart_state.h"
#include "flutter/common/task_runners.h"
#include "flutter/fml/memory/ref_counted.h"
#include "flutter/runtime/dart_vm_lifecycle.h"
#include "flutter/runtime/isolate_configuration.h"
#include "flutter/testing/fixture_test.h"
#include "flutter/third_party/tonic/dart_wrappable.h"

namespace flutter {
namespace testing {

using DartState = FixtureTest;

TEST_F(DartState, CurrentWithNullDataDoesNotSegfault) {
  ASSERT_FALSE(DartVMRef::IsInstanceRunning());
  auto settings = CreateSettingsForFixture();
  auto vm_snapshot = DartSnapshot::VMSnapshotFromSettings(settings);
  auto isolate_snapshot = DartSnapshot::IsolateSnapshotFromSettings(settings);
  auto vm_ref = DartVMRef::Create(settings, vm_snapshot, isolate_snapshot);
  ASSERT_TRUE(vm_ref);
  auto vm_data = vm_ref.GetVMData();
  ASSERT_TRUE(vm_data);
  TaskRunners task_runners(GetCurrentTestName(),    //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner()   //
  );
  auto isolate_configuration =
      IsolateConfiguration::InferFromSettings(settings);
  Dart_IsolateFlags isolate_flags;
  Dart_IsolateFlagsInitialize(&isolate_flags);
  isolate_flags.null_safety =
      isolate_configuration->IsNullSafetyEnabled(*isolate_snapshot);
  isolate_flags.snapshot_is_dontneed_safe = isolate_snapshot->IsDontNeedSafe();
  char* error;
  Dart_CreateIsolateGroup(
      "main.dart", "main", vm_data->GetIsolateSnapshot()->GetDataMapping(),
      vm_data->GetIsolateSnapshot()->GetInstructionsMapping(), &isolate_flags,
      nullptr, nullptr, &error);
  ASSERT_FALSE(error) << error;
  ::free(error);

  ASSERT_FALSE(tonic::DartState::Current());

  Dart_ShutdownIsolate();
  ASSERT_TRUE(Dart_CurrentIsolate() == nullptr);
}

TEST_F(DartState, IsShuttingDown) {
  ASSERT_FALSE(DartVMRef::IsInstanceRunning());
  auto settings = CreateSettingsForFixture();
  auto vm_ref = DartVMRef::Create(settings);
  ASSERT_TRUE(vm_ref);
  auto vm_data = vm_ref.GetVMData();
  ASSERT_TRUE(vm_data);
  TaskRunners task_runners(GetCurrentTestName(),    //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner()   //
  );
  auto isolate_configuration =
      IsolateConfiguration::InferFromSettings(settings);

  UIDartState::Context context(std::move(task_runners));
  context.advisory_script_uri = "main.dart";
  context.advisory_script_entrypoint = "main";
  auto weak_isolate = DartIsolate::CreateRunningRootIsolate(
      vm_data->GetSettings(),              // settings
      vm_data->GetIsolateSnapshot(),       // isolate snapshot
      nullptr,                             // platform configuration
      DartIsolate::Flags{},                // flags
      nullptr,                             // root_isolate_create_callback
      settings.isolate_create_callback,    // isolate create callback
      settings.isolate_shutdown_callback,  // isolate shutdown callback
      "main",                              // dart entrypoint
      std::nullopt,                        // dart entrypoint library
      {},                                  // dart entrypoint arguments
      std::move(isolate_configuration),    // isolate configuration
      std::move(context)                   // engine context
  );
  auto root_isolate = weak_isolate.lock();
  ASSERT_TRUE(root_isolate);

  tonic::DartState* dart_state = root_isolate.get();
  ASSERT_FALSE(dart_state->IsShuttingDown());

  ASSERT_TRUE(root_isolate->Shutdown());

  ASSERT_TRUE(dart_state->IsShuttingDown());
}

namespace {

class TestDartWrappable final
    : public fml::RefCountedThreadSafe<TestDartWrappable>,
      public tonic::DartWrappable {
  DEFINE_WRAPPERTYPEINFO();
  FML_FRIEND_MAKE_REF_COUNTED(TestDartWrappable);

 public:
  ~TestDartWrappable() override { *destroyed_ = true; }
  void RetainDartWrappableReference() const override { AddRef(); }
  void ReleaseDartWrappableReference() const override { Release(); }

 private:
  explicit TestDartWrappable(bool* destroyed) : destroyed_(destroyed) {}

  bool* destroyed_;
};

IMPLEMENT_WRAPPERTYPEINFO(test, TestDartWrappable);

}  // namespace

TEST_F(DartState, ClearDartWrappablesReleasesUncollectedWrappablesOnShutdown) {
  ASSERT_FALSE(DartVMRef::IsInstanceRunning());
  auto settings = CreateSettingsForFixture();
  auto vm_ref = DartVMRef::Create(settings);
  ASSERT_TRUE(vm_ref);
  auto vm_data = vm_ref.GetVMData();
  ASSERT_TRUE(vm_data);
  TaskRunners task_runners(GetCurrentTestName(),    //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner(),  //
                           GetCurrentTaskRunner()   //
  );
  auto isolate_configuration =
      IsolateConfiguration::InferFromSettings(settings);

  UIDartState::Context context(std::move(task_runners));
  context.advisory_script_uri = "main.dart";
  context.advisory_script_entrypoint = "main";
  auto weak_isolate = DartIsolate::CreateRunningRootIsolate(
      vm_data->GetSettings(),              // settings
      vm_data->GetIsolateSnapshot(),       // isolate snapshot
      nullptr,                             // platform configuration
      DartIsolate::Flags{},                // flags
      nullptr,                             // root_isolate_create_callback
      settings.isolate_create_callback,    // isolate create callback
      settings.isolate_shutdown_callback,  // isolate shutdown callback
      "main",                              // dart entrypoint
      std::nullopt,                        // dart entrypoint library
      {},                                  // dart entrypoint arguments
      std::move(isolate_configuration),    // isolate configuration
      std::move(context)                   // engine context
  );
  auto root_isolate = weak_isolate.lock();
  ASSERT_TRUE(root_isolate);

  bool destroyed_tail = false;
  bool destroyed_middle = false;
  bool destroyed_head = false;
  bool destroyed_retained = false;
  fml::RefPtr<TestDartWrappable> retained_wrappable;
  Dart_PersistentHandle detached_wrapper_handle = nullptr;
  Dart_Isolate sibling_isolate = nullptr;
  {
    tonic::DartState::Scope scope(root_isolate.get());
    Dart_Handle dart_ui =
        Dart_LookupLibrary(Dart_NewStringFromCString("dart:ui"));
    ASSERT_FALSE(Dart_IsError(dart_ui)) << Dart_GetError(dart_ui);
    Dart_Handle image_class = Dart_GetNonNullableType(
        dart_ui, Dart_NewStringFromCString("_Image"), 0, nullptr);
    ASSERT_FALSE(Dart_IsError(image_class)) << Dart_GetError(image_class);

    // Register four wrappables so the intrusive list exercises tail, middle,
    // head, and C++-retained lifecycles.
    Dart_Handle wrapper_tail = Dart_Allocate(image_class);
    ASSERT_FALSE(Dart_IsError(wrapper_tail)) << Dart_GetError(wrapper_tail);
    auto wrappable_tail =
        fml::MakeRefCounted<TestDartWrappable>(&destroyed_tail);
    wrappable_tail->AssociateWithDartWrapper(wrapper_tail);
    detached_wrapper_handle = Dart_NewPersistentHandle(wrapper_tail);

    Dart_Handle wrapper_middle = Dart_Allocate(image_class);
    ASSERT_FALSE(Dart_IsError(wrapper_middle)) << Dart_GetError(wrapper_middle);
    auto wrappable_middle =
        fml::MakeRefCounted<TestDartWrappable>(&destroyed_middle);
    wrappable_middle->AssociateWithDartWrapper(wrapper_middle);

    Dart_Handle wrapper_head = Dart_Allocate(image_class);
    ASSERT_FALSE(Dart_IsError(wrapper_head)) << Dart_GetError(wrapper_head);
    auto wrappable_head =
        fml::MakeRefCounted<TestDartWrappable>(&destroyed_head);
    wrappable_head->AssociateWithDartWrapper(wrapper_head);

    Dart_Handle wrapper_retained = Dart_Allocate(image_class);
    ASSERT_FALSE(Dart_IsError(wrapper_retained))
        << Dart_GetError(wrapper_retained);
    retained_wrappable =
        fml::MakeRefCounted<TestDartWrappable>(&destroyed_retained);
    retained_wrappable->AssociateWithDartWrapper(wrapper_retained);

    // Explicitly clear the middle node before shutdown; exercises middle-node
    // unlinking and verifies it is not double-released on shutdown.
    wrappable_middle->ClearDartWrapper();
    wrappable_middle = nullptr;
    EXPECT_TRUE(destroyed_middle);

    // Drop C++ refs to head and tail while their Dart wrappers stay alive.
    wrappable_tail = nullptr;
    wrappable_head = nullptr;
    EXPECT_FALSE(destroyed_tail);
    EXPECT_FALSE(destroyed_head);
    EXPECT_FALSE(destroyed_retained);
  }

  // Create a sibling isolate in the same IsolateGroup so root_isolate->Shutdown
  // does NOT tear down the IsolateGroup or trigger VM group-shutdown weak
  // handle finalization.
  char* error = nullptr;
  sibling_isolate = Dart_CreateIsolateInGroup(
      root_isolate->isolate(), "sibling", nullptr, nullptr, nullptr, &error);
  ASSERT_NE(sibling_isolate, nullptr) << (error ? error : "");
  ::free(error);
  Dart_ExitIsolate();

  ASSERT_TRUE(root_isolate->Shutdown());

  // ClearDartWrappables() must have released the uncollected wrappables
  // immediately even though the sibling isolate keeps the IsolateGroup alive.
  EXPECT_TRUE(destroyed_tail);
  EXPECT_TRUE(destroyed_head);
  // The C++-retained wrappable had its Dart wrapper detached without
  // destroying the C++ object.
  EXPECT_FALSE(destroyed_retained);
  EXPECT_EQ(retained_wrappable->dart_wrapper(), nullptr);

  // Verify the detached Dart wrapper's native peer field was zeroed, then
  // delete the persistent handle and shut down the sibling isolate to finish
  // IsolateGroup teardown.
  Dart_EnterIsolate(sibling_isolate);
  {
    tonic::DartApiScope api_scope;
    Dart_Handle wrapper = Dart_HandleFromPersistent(detached_wrapper_handle);
    ASSERT_FALSE(Dart_IsError(wrapper));
    intptr_t peer = -1;
    Dart_Handle peer_res = Dart_GetNativeInstanceField(
        wrapper, tonic::DartWrappable::kPeerIndex, &peer);
    ASSERT_FALSE(Dart_IsError(peer_res)) << Dart_GetError(peer_res);
    EXPECT_EQ(peer, 0);
    Dart_DeletePersistentHandle(detached_wrapper_handle);
  }
  Dart_ShutdownIsolate();

  // Group teardown must not double-release the C++-retained wrappable.
  EXPECT_FALSE(destroyed_retained);
  retained_wrappable = nullptr;
  EXPECT_TRUE(destroyed_retained);
}

}  // namespace testing
}  // namespace flutter
