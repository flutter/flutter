// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/surface_transaction_router.h"

#include <atomic>
#include <deque>
#include <limits>
#include <memory>
#include <thread>

#include "flutter/fml/closure.h"
#include "flutter/fml/memory/ref_counted.h"
#include "flutter/fml/message_loop_impl.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/task_runner.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

using Route = SurfaceTransactionRouter::Route;

TEST(SurfaceTransactionRouter, DefaultsToDirectRouteWithNothingUncommitted) {
  SurfaceTransactionRouter router;

  EXPECT_EQ(router.GetFrameRoute(), Route::kDirect);
  EXPECT_FALSE(router.HasUncommittedPlatformFrames());
  EXPECT_FALSE(router.HasUncommittedDirectFrames());
  EXPECT_FALSE(router.ArmDirectDrainNotificationIfNeeded());
}

TEST(SurfaceTransactionRouter, FrameRouteIsLatchedUntilSetAgain) {
  SurfaceTransactionRouter router;

  router.SetFrameRoute(Route::kPlatform);
  EXPECT_EQ(router.GetFrameRoute(), Route::kPlatform);
  // The route is read once per surface submission; it must not be consumed
  // by the first read because one frame can submit an overlay and the root.
  EXPECT_EQ(router.GetFrameRoute(), Route::kPlatform);

  router.SetFrameRoute(Route::kDirect);
  EXPECT_EQ(router.GetFrameRoute(), Route::kDirect);
}

TEST(SurfaceTransactionRouter, PlatformFramesStayUncommittedUntilEachCommits) {
  SurfaceTransactionRouter router;

  router.OnPlatformFrameSubmitted();
  router.OnPlatformFrameSubmitted();
  EXPECT_TRUE(router.HasUncommittedPlatformFrames());

  router.OnPlatformFramesCommitted(1);
  EXPECT_TRUE(router.HasUncommittedPlatformFrames());

  router.OnPlatformFramesCommitted(1);
  EXPECT_FALSE(router.HasUncommittedPlatformFrames());
}

TEST(SurfaceTransactionRouter, BatchedCommitAccountsForCoalescedFrames) {
  SurfaceTransactionRouter router;

  router.OnPlatformFrameSubmitted();
  router.OnPlatformFrameSubmitted();
  router.OnPlatformFrameSubmitted();
  EXPECT_TRUE(router.HasUncommittedPlatformFrames());

  // First staged frame commits on its own; two coalesced frames remain pending.
  router.OnPlatformFramesCommitted(1);
  EXPECT_TRUE(router.HasUncommittedPlatformFrames());

  // Both coalesced frames report together in a single commit.
  router.OnPlatformFramesCommitted(2);
  EXPECT_FALSE(router.HasUncommittedPlatformFrames());
}

TEST(SurfaceTransactionRouter, NonPositiveCommitCountIsIgnored) {
  SurfaceTransactionRouter router;

  router.OnPlatformFrameSubmitted();
  router.OnPlatformFramesCommitted(0);
  router.OnPlatformFramesCommitted(-1);
  router.OnPlatformFramesCommitted(std::numeric_limits<int32_t>::min());
  EXPECT_TRUE(router.HasUncommittedPlatformFrames());

  router.OnPlatformFramesCommitted(1);
  EXPECT_FALSE(router.HasUncommittedPlatformFrames());
}

TEST(SurfaceTransactionRouter, UnmatchedOrOverCommitSaturatesAtZero) {
  SurfaceTransactionRouter router;

  router.OnPlatformFramesCommitted(1);
  EXPECT_FALSE(router.HasUncommittedPlatformFrames());

  router.OnPlatformFrameSubmitted();
  router.OnPlatformFramesCommitted(5);
  EXPECT_FALSE(router.HasUncommittedPlatformFrames());

  router.OnPlatformFrameSubmitted();
  router.OnPlatformFramesCommitted(std::numeric_limits<int32_t>::max());
  EXPECT_FALSE(router.HasUncommittedPlatformFrames());

  // Had any stray or excess commit driven the count negative, this submission
  // would be invisible and a direct frame could overtake it.
  router.OnPlatformFrameSubmitted();
  EXPECT_TRUE(router.HasUncommittedPlatformFrames());

  router.OnPlatformFramesCommitted(1);
  EXPECT_FALSE(router.HasUncommittedPlatformFrames());
}

TEST(SurfaceTransactionRouter,
     ArmDirectDrainNotificationReturnsFalseImmediatelyWhenNoDirectFrames) {
  int drained_calls = 0;
  auto router = std::make_shared<SurfaceTransactionRouter>(
      [&](const std::weak_ptr<SurfaceTransactionRouter>&) { drained_calls++; });

  EXPECT_FALSE(router->HasUncommittedDirectFrames());
  EXPECT_FALSE(router->ArmDirectDrainNotificationIfNeeded());
  EXPECT_EQ(drained_calls, 0);
}

TEST(SurfaceTransactionRouter,
     ArmDirectDrainNotificationFiresOnceWhenLastDirectFrameCommits) {
  int drained_calls = 0;
  std::weak_ptr<SurfaceTransactionRouter> received_router;
  auto router = std::make_shared<SurfaceTransactionRouter>(
      [&](const std::weak_ptr<SurfaceTransactionRouter>& weak_router) {
        drained_calls++;
        received_router = weak_router;
      });

  router->OnDirectFrameSubmitted();
  router->OnDirectFrameSubmitted();
  EXPECT_TRUE(router->HasUncommittedDirectFrames());
  EXPECT_TRUE(router->ArmDirectDrainNotificationIfNeeded());
  EXPECT_EQ(drained_calls, 0);

  // First direct frame commits; one remains, so drain callback must not fire.
  router->OnDirectFrameCommitted();
  EXPECT_TRUE(router->HasUncommittedDirectFrames());
  EXPECT_EQ(drained_calls, 0);

  // Last direct frame commits; drain callback fires once with live weak_ptr.
  router->OnDirectFrameCommitted();
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
  EXPECT_EQ(drained_calls, 1);
  EXPECT_EQ(received_router.lock(), router);

  // Subsequent direct submissions without re-arming must not fire the callback.
  router->OnDirectFrameSubmitted();
  router->OnDirectFrameCommitted();
  EXPECT_EQ(drained_calls, 1);

  // Re-arming for a later batch fires again once that batch drains.
  router->OnDirectFrameSubmitted();
  EXPECT_TRUE(router->ArmDirectDrainNotificationIfNeeded());
  router->OnDirectFrameCommitted();
  EXPECT_EQ(drained_calls, 2);
}

TEST(SurfaceTransactionRouter, UnmatchedDirectCommitSaturatesAtZero) {
  int drained_calls = 0;
  auto router = std::make_shared<SurfaceTransactionRouter>(
      [&](const std::weak_ptr<SurfaceTransactionRouter>&) { drained_calls++; });

  router->OnDirectFrameCommitted();
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
  EXPECT_EQ(drained_calls, 0);

  // Stray commit must not drive the count negative and mask a later submission.
  router->OnDirectFrameSubmitted();
  EXPECT_TRUE(router->HasUncommittedDirectFrames());
  EXPECT_TRUE(router->ArmDirectDrainNotificationIfNeeded());
  router->OnDirectFrameCommitted();
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
  EXPECT_EQ(drained_calls, 1);
}

namespace {

class ManualTaskRunner final : public fml::TaskRunner {
 public:
  ManualTaskRunner() : fml::TaskRunner(nullptr) {}

  void PostTask(const fml::closure& task) override { tasks_.push_back(task); }

  bool RunNext() {
    if (tasks_.empty()) {
      return false;
    }
    fml::closure task = std::move(tasks_.front());
    tasks_.pop_front();
    task();
    return true;
  }

  size_t pending_count() const { return tasks_.size(); }

 private:
  std::deque<fml::closure> tasks_;
};

}  // namespace

// Regression test for a Binder thread preempted between its decrement CAS and
// notify_on_direct_drain_.exchange(false) consuming a newer arm: when the stale
// posted platform task runs while the newer direct frame is still pending, it
// must re-arm rather than drop the wakeup.
TEST(SurfaceTransactionRouter,
     MakePlatformDrainCallbackReArmsWhenNewerDirectFrameIsPending) {
  auto task_runner = fml::MakeRefCounted<ManualTaskRunner>();
  int platform_notifications = 0;
  auto router = std::make_shared<SurfaceTransactionRouter>(
      SurfaceTransactionRouter::MakePlatformDrainCallback(
          task_runner, [&]() { platform_notifications++; }));

  // D1 submits, platform arms, D1 commits and posts stale wake task W1.
  router->OnDirectFrameSubmitted();
  EXPECT_TRUE(router->ArmDirectDrainNotificationIfNeeded());
  router->OnDirectFrameCommitted();
  ASSERT_EQ(task_runner->pending_count(), 1u);

  // Before W1 runs, D2 is submitted (and suppose W1 had consumed P3's arm,
  // leaving notify_on_direct_drain_ == false). Running W1 while D2 is pending
  // must NOT notify Java, and MUST re-arm the router so D2's commit wakes Java.
  router->OnDirectFrameSubmitted();
  ASSERT_TRUE(task_runner->RunNext());
  EXPECT_EQ(platform_notifications, 0);
  EXPECT_EQ(task_runner->pending_count(), 0u);

  // Now D2 commits: because W1 re-armed, a fresh wake task W2 is posted and
  // delivers the notification.
  router->OnDirectFrameCommitted();
  ASSERT_EQ(task_runner->pending_count(), 1u);
  ASSERT_TRUE(task_runner->RunNext());
  EXPECT_EQ(platform_notifications, 1);

  // If the router is destroyed before a posted task runs, it safely no-ops.
  router->OnDirectFrameSubmitted();
  EXPECT_TRUE(router->ArmDirectDrainNotificationIfNeeded());
  router->OnDirectFrameCommitted();
  ASSERT_EQ(task_runner->pending_count(), 1u);
  router.reset();
  ASSERT_TRUE(task_runner->RunNext());
  EXPECT_EQ(platform_notifications, 1);
}

TEST(SurfaceTransactionRouter, TracksPendingOverlaySyncAndSurfaceResize) {
  SurfaceTransactionRouter router;

  EXPECT_FALSE(router.HasPendingOverlaySync());
  router.SetHasPendingOverlaySync(true);
  EXPECT_TRUE(router.HasPendingOverlaySync());
  router.SetHasPendingOverlaySync(false);
  EXPECT_FALSE(router.HasPendingOverlaySync());

  EXPECT_FALSE(router.ConsumeSurfaceResized());
  router.OnSurfaceResized();
  EXPECT_TRUE(router.ConsumeSurfaceResized());
  // Consuming resets the one-shot surface-resized flag.
  EXPECT_FALSE(router.ConsumeSurfaceResized());
}

TEST(SurfaceTransactionRouter, ConcurrentArmAndDirectCommitNeverLosesWakeup) {
  constexpr int kRounds = 2000;
  std::atomic<bool> notified{false};
  std::atomic<bool> stop{false};
  fml::AutoResetWaitableEvent start_commit;
  fml::AutoResetWaitableEvent commit_done;
  fml::AutoResetWaitableEvent drain_event;
  auto router = std::make_shared<SurfaceTransactionRouter>(
      [&](const std::weak_ptr<SurfaceTransactionRouter>&) {
        notified.store(true, std::memory_order_release);
        drain_event.Signal();
      });

  std::thread binder_thread([&]() {
    while (true) {
      start_commit.Wait();
      if (stop.load(std::memory_order_acquire)) {
        return;
      }
      router->OnDirectFrameCommitted();
      commit_done.Signal();
    }
  });
  fml::ScopedCleanupClosure join_worker([&]() {
    stop.store(true, std::memory_order_release);
    start_commit.Signal();
    if (binder_thread.joinable()) {
      binder_thread.join();
    }
  });

  for (int i = 0; i < kRounds; ++i) {
    notified.store(false, std::memory_order_relaxed);
    router->OnDirectFrameSubmitted();

    start_commit.Signal();
    const bool must_wait = router->ArmDirectDrainNotificationIfNeeded();
    if (must_wait) {
      const bool timed_out =
          drain_event.WaitWithTimeout(fml::TimeDelta::FromSeconds(5));
      EXPECT_FALSE(timed_out) << "Lost wakeup on round " << i;
      if (timed_out) {
        commit_done.Wait();
        break;
      }
      EXPECT_TRUE(notified.load(std::memory_order_acquire));
    }
    commit_done.Wait();
    // Drain any signal fired if commit won the race after Arm returned false.
    drain_event.Reset();
    EXPECT_FALSE(router->HasUncommittedDirectFrames());
  }
}

}  // namespace testing
}  // namespace flutter
