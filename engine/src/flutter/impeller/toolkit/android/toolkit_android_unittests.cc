// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <atomic>
#include <memory>

#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/testing/testing.h"
#include "impeller/toolkit/android/choreographer.h"
#include "impeller/toolkit/android/hardware_buffer.h"
#include "impeller/toolkit/android/proc_table.h"
#include "impeller/toolkit/android/surface_control.h"
#include "impeller/toolkit/android/surface_transaction.h"

namespace impeller::android::testing {

#define DISABLE_ANDROID_PROC(name)                                    \
  struct Disable##name {                                              \
    Disable##name() {                                                 \
      real_proc = GetMutableProcTable().name.proc;                    \
      GetMutableProcTable().name.proc = nullptr;                      \
    }                                                                 \
    ~Disable##name() { GetMutableProcTable().name.proc = real_proc; } \
    decltype(name)* real_proc;                                        \
  } disable##name;

TEST(ToolkitAndroidTest, CanCreateProcTable) {
  ProcTable proc_table;
  ASSERT_TRUE(proc_table.IsValid());
}

TEST(ToolkitAndroidTest, GuardsAgainstZeroSizedDescriptors) {
  auto desc = HardwareBufferDescriptor::MakeForSwapchainImage({0, 0});
  ASSERT_GT(desc.size.width, 0u);
  ASSERT_GT(desc.size.height, 0u);
}

TEST(ToolkitAndroidTest, CanCreateHardwareBuffer) {
  if (!HardwareBuffer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Hardware buffers are not supported on this platform.";
  }
  ASSERT_TRUE(HardwareBuffer::IsAvailableOnPlatform());
  auto desc = HardwareBufferDescriptor::MakeForSwapchainImage({100, 100});
  ASSERT_TRUE(desc.IsAllocatable());
  HardwareBuffer buffer(desc);
  ASSERT_TRUE(buffer.IsValid());
}

TEST(ToolkitAndroidTest, CanGetHardwareBufferIDs) {
  if (!HardwareBuffer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Hardware buffers are not supported on this platform.";
  }
  ASSERT_TRUE(HardwareBuffer::IsAvailableOnPlatform());
  if (!GetProcTable().AHardwareBuffer_getId.IsAvailable()) {
    GTEST_SKIP() << "Hardware buffer IDs are not available on this platform.";
  }
  auto desc = HardwareBufferDescriptor::MakeForSwapchainImage({100, 100});
  ASSERT_TRUE(desc.IsAllocatable());
  HardwareBuffer buffer(desc);
  ASSERT_TRUE(buffer.IsValid());
  ASSERT_TRUE(buffer.GetSystemUniqueID().has_value());
}

TEST(ToolkitAndroidTest, HardwareBufferNullIDIfAPIUnavailable) {
  DISABLE_ANDROID_PROC(AHardwareBuffer_getId);
  ASSERT_FALSE(HardwareBuffer::GetSystemUniqueID(nullptr).has_value());
}

TEST(ToolkitAndroidTest, CanDescribeHardwareBufferHandles) {
  if (!HardwareBuffer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Hardware buffers are not supported on this platform.";
  }
  ASSERT_TRUE(HardwareBuffer::IsAvailableOnPlatform());
  auto desc = HardwareBufferDescriptor::MakeForSwapchainImage({100, 100});
  ASSERT_TRUE(desc.IsAllocatable());
  HardwareBuffer buffer(desc);
  ASSERT_TRUE(buffer.IsValid());
  auto a_desc = HardwareBuffer::Describe(buffer.GetHandle());
  ASSERT_TRUE(a_desc.has_value());
  ASSERT_EQ(a_desc->width, 100u);   // NOLINT
  ASSERT_EQ(a_desc->height, 100u);  // NOLINT
}

TEST(ToolkitAndroidTest, CanApplySurfaceTransaction) {
  if (!SurfaceTransaction::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Surface controls are not supported on this platform.";
  }
  ASSERT_TRUE(SurfaceTransaction::IsAvailableOnPlatform());
  SurfaceTransaction transaction;
  ASSERT_TRUE(transaction.IsValid());
  fml::AutoResetWaitableEvent event;
  ASSERT_TRUE(transaction.Apply([&event](auto) { event.Signal(); }));
  event.Wait();
}

TEST(ToolkitAndroidTest, OwnedSurfaceTransactionWithOnCommitFiresCallbacks) {
  if (!SurfaceTransaction::IsAvailableOnPlatform() ||
      !GetProcTable().ASurfaceTransaction_setOnCommit.IsAvailable()) {
    GTEST_SKIP()
        << "SurfaceTransaction OnCommit is not supported on this platform.";
  }
  auto on_commit = std::make_shared<fml::AutoResetWaitableEvent>();
  SurfaceTransaction transaction([on_commit]() { on_commit->Signal(); });
  ASSERT_TRUE(transaction.IsValid());
  auto on_complete = std::make_shared<fml::AutoResetWaitableEvent>();
  ASSERT_TRUE(
      transaction.Apply([on_complete](auto) { on_complete->Signal(); }));
  EXPECT_FALSE(on_commit->WaitWithTimeout(fml::TimeDelta::FromSeconds(10)));
  EXPECT_FALSE(on_complete->WaitWithTimeout(fml::TimeDelta::FromSeconds(10)));
}

TEST(ToolkitAndroidTest,
     BorrowedSurfaceTransactionInvokesPublishCallbackAndFiresOnComplete) {
  if (!SurfaceTransaction::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Surface controls are not supported on this platform.";
  }
  ASurfaceTransaction* raw_tx = GetProcTable().ASurfaceTransaction_create();
  ASSERT_NE(raw_tx, nullptr);

  bool published = false;
  uint64_t published_handle = 0;
  SurfaceTransaction borrowed_tx(raw_tx, [&](uint64_t cancel_handle) {
    // Native wrapper must release its reference before handing the transaction
    // back to Java for application/closing.
    EXPECT_FALSE(borrowed_tx.IsValid());
    EXPECT_NE(cancel_handle, 0u);
    published_handle = cancel_handle;
    published = true;
    GetProcTable().ASurfaceTransaction_apply(raw_tx);
    GetProcTable().ASurfaceTransaction_delete(raw_tx);
    return true;
  });
  ASSERT_TRUE(borrowed_tx.IsValid());
  EXPECT_FALSE(borrowed_tx.IsOwned());
  EXPECT_FALSE(published);

  auto on_complete = std::make_shared<fml::AutoResetWaitableEvent>();
  auto canceled = std::make_shared<std::atomic<bool>>(false);
  ASSERT_TRUE(borrowed_tx.Apply([on_complete](auto) { on_complete->Signal(); },
                                [canceled]() { canceled->store(true); }));
  EXPECT_TRUE(published);
  EXPECT_FALSE(on_complete->WaitWithTimeout(fml::TimeDelta::FromSeconds(10)));
  // Canceling an already-completed handle must be a harmless no-op.
  SurfaceTransaction::CancelUnapplied(published_handle);
  EXPECT_FALSE(canceled->load());
}

TEST(ToolkitAndroidTest,
     BorrowedSurfaceTransactionCancelUnappliedInvokesOnCancelOnce) {
  if (!SurfaceTransaction::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Surface controls are not supported on this platform.";
  }
  ASurfaceTransaction* raw_tx = GetProcTable().ASurfaceTransaction_create();
  ASSERT_NE(raw_tx, nullptr);

  uint64_t cancel_handle = 0;
  SurfaceTransaction borrowed_tx(raw_tx, [&](uint64_t handle) {
    cancel_handle = handle;
    // Discard without applying.
    GetProcTable().ASurfaceTransaction_delete(raw_tx);
    return true;
  });
  ASSERT_TRUE(borrowed_tx.IsValid());

  int complete_calls = 0;
  int cancel_calls = 0;
  ASSERT_TRUE(borrowed_tx.Apply([&](auto) { complete_calls++; },
                                [&]() { cancel_calls++; }));
  ASSERT_NE(cancel_handle, 0u);
  EXPECT_EQ(cancel_calls, 0);

  SurfaceTransaction::CancelUnapplied(cancel_handle);
  SurfaceTransaction::CancelUnapplied(cancel_handle);
  EXPECT_EQ(cancel_calls, 1);
  EXPECT_EQ(complete_calls, 0);
}

TEST(ToolkitAndroidTest,
     BorrowedSurfaceTransactionRetirePendingHandleSuppressesLateCallbacks) {
  auto& set_on_complete =
      GetMutableProcTable().ASurfaceTransaction_setOnComplete;
  auto* prev_set_on_complete = set_on_complete.proc;
  static void* captured_ctx = nullptr;
  static ASurfaceTransaction_OnComplete captured_fn = nullptr;
  captured_ctx = nullptr;
  captured_fn = nullptr;
  set_on_complete.proc = [](ASurfaceTransaction*, void* ctx,
                            ASurfaceTransaction_OnComplete fn) {
    captured_ctx = ctx;
    captured_fn = fn;
  };
  struct RestoreProc {
    decltype(set_on_complete.proc)* slot;
    decltype(set_on_complete.proc) prev;
    ~RestoreProc() { *slot = prev; }
  } restore{&set_on_complete.proc, prev_set_on_complete};

  uint64_t out_handle = 0;
  uint64_t published_handle = 0;
  SurfaceTransaction borrowed_tx(reinterpret_cast<ASurfaceTransaction*>(0x4242),
                                 [&](uint64_t handle) {
                                   published_handle = handle;
                                   return true;
                                 });
  ASSERT_TRUE(borrowed_tx.IsValid());

  int complete_calls = 0;
  int cancel_calls = 0;
  ASSERT_TRUE(borrowed_tx.Apply([&](auto) { complete_calls++; },
                                [&]() { cancel_calls++; }, &out_handle));
  EXPECT_NE(out_handle, 0u);
  EXPECT_EQ(out_handle, published_handle);
  ASSERT_NE(captured_fn, nullptr);

  SurfaceTransaction::RetirePendingHandle(out_handle);
  // Both late CancelUnapplied and late OnComplete must be no-ops.
  SurfaceTransaction::CancelUnapplied(out_handle);
  captured_fn(captured_ctx, reinterpret_cast<ASurfaceTransactionStats*>(0x1));
  EXPECT_EQ(complete_calls, 0);
  EXPECT_EQ(cancel_calls, 0);
}

TEST(ToolkitAndroidTest,
     BorrowedSurfaceTransactionPublishFailureReturnsFalseAndRetiresHandle) {
  auto& set_on_complete =
      GetMutableProcTable().ASurfaceTransaction_setOnComplete;
  auto* prev_set_on_complete = set_on_complete.proc;
  static void* captured_ctx = nullptr;
  static ASurfaceTransaction_OnComplete captured_fn = nullptr;
  captured_ctx = nullptr;
  captured_fn = nullptr;
  set_on_complete.proc = [](ASurfaceTransaction*, void* ctx,
                            ASurfaceTransaction_OnComplete fn) {
    captured_ctx = ctx;
    captured_fn = fn;
  };
  struct RestoreProc {
    decltype(set_on_complete.proc)* slot;
    decltype(set_on_complete.proc) prev;
    ~RestoreProc() { *slot = prev; }
  } restore{&set_on_complete.proc, prev_set_on_complete};

  uint64_t out_handle = 123u;
  uint64_t seen_handle = 0;
  SurfaceTransaction borrowed_tx(reinterpret_cast<ASurfaceTransaction*>(0x4343),
                                 [&](uint64_t handle) {
                                   seen_handle = handle;
                                   return false;
                                 });
  int complete_calls = 0;
  int cancel_calls = 0;
  EXPECT_FALSE(borrowed_tx.Apply([&](auto) { complete_calls++; },
                                 [&]() { cancel_calls++; }, &out_handle));
  EXPECT_NE(seen_handle, 0u);
  EXPECT_EQ(out_handle, 0u);
  EXPECT_EQ(cancel_calls, 0);

  // Retired on publish failure: late CancelUnapplied and OnComplete are no-ops.
  SurfaceTransaction::CancelUnapplied(seen_handle);
  ASSERT_NE(captured_fn, nullptr);
  captured_fn(captured_ctx, reinterpret_cast<ASurfaceTransactionStats*>(0x1));
  EXPECT_EQ(complete_calls, 0);
  EXPECT_EQ(cancel_calls, 0);
}

TEST(ToolkitAndroidTest, SetContentsRejectsInvalidTransaction) {
  auto& set_buffer = GetMutableProcTable().ASurfaceTransaction_setBuffer;
  auto* prev_set_buffer = set_buffer.proc;
  static int set_buffer_calls = 0;
  set_buffer_calls = 0;
  set_buffer.proc = [](ASurfaceTransaction*, ASurfaceControl*, AHardwareBuffer*,
                       int) { set_buffer_calls++; };
  struct RestoreProc {
    decltype(set_buffer.proc)* slot;
    decltype(set_buffer.proc) prev;
    ~RestoreProc() { *slot = prev; }
  } restore{&set_buffer.proc, prev_set_buffer};

  SurfaceTransaction invalid_tx(nullptr, nullptr);
  ASSERT_FALSE(invalid_tx.IsValid());
  // Pass non-null control and buffer pointers to verify the invalid-transaction
  // guard itself rejects the call without reaching the NDK proc table.
  const auto* dummy_control = reinterpret_cast<const SurfaceControl*>(0x10);
  const auto* dummy_buffer = reinterpret_cast<const HardwareBuffer*>(0x20);
  EXPECT_FALSE(invalid_tx.SetContents(dummy_control, dummy_buffer));
  EXPECT_EQ(set_buffer_calls, 0);
}

TEST(ToolkitAndroidTest, SurfacControlsAreAvailable) {
  if (!SurfaceControl::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Surface controls are not supported on this platform.";
  }
  ASSERT_TRUE(SurfaceControl::IsAvailableOnPlatform());
}

TEST(ToolkitAndroidTest, ChoreographerIsAvailable) {
  if (!Choreographer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Choreographer is not supported on this platform.";
  }
  ASSERT_TRUE(Choreographer::IsAvailableOnPlatform());
}

TEST(ToolkitAndroidTest, CanPostAndNotWaitForFrameCallbacks) {
  if (!Choreographer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Choreographer is not supported on this platform.";
  }
  const auto& choreographer = Choreographer::GetInstance();
  ASSERT_TRUE(choreographer.IsValid());
  ASSERT_TRUE(choreographer.PostFrameCallback([](auto) {}));
}

TEST(ToolkitAndroidTest, CanPostAndWaitForFrameCallbacks) {
  if (!Choreographer::IsAvailableOnPlatform()) {
    GTEST_SKIP() << "Choreographer is not supported on this platform.";
  }
  if ((true)) {
    GTEST_SKIP()
        << "Disabled till the test harness is in an Android activity. "
           "Running it without one will hang because the choreographer "
           "frame callback will never execute.";
  }
  const auto& choreographer = Choreographer::GetInstance();
  ASSERT_TRUE(choreographer.IsValid());
  fml::AutoResetWaitableEvent event;
  ASSERT_TRUE(choreographer.PostFrameCallback(
      [&event](auto point) { event.Signal(); }));
  event.Wait();
}

}  // namespace impeller::android::testing
