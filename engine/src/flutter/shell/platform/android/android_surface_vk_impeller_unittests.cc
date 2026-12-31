// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/android_surface_vk_impeller.h"

#include <memory>
#include <utility>
#include <vector>

#include "flutter/impeller/toolkit/android/proc_table.h"
#include "flutter/shell/platform/android/external_view_embedder/surface_transaction_router.h"
#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

using ::testing::_;
using ::testing::DoAll;
using ::testing::Return;
using ::testing::SetArgReferee;

using Route = SurfaceTransactionRouter::Route;

// Replaces the ASurfaceTransaction procs with fakes while in scope so tests can
// verify whether MakeCreateTransactionCB returned an owned native transaction
// (with ASurfaceTransaction_setOnCommit tracking) or a Java-borrowed
// transaction without requiring SurfaceFlinger.
class ScopedFakeSurfaceTransactions {
 public:
  explicit ScopedFakeSurfaceTransactions(bool enable_set_on_commit = true,
                                         bool create_returns_null = false)
      : table_(impeller::android::GetMutableProcTable()),
        create_(table_.ASurfaceTransaction_create.proc),
        delete_(table_.ASurfaceTransaction_delete.proc),
        set_on_commit_(table_.ASurfaceTransaction_setOnCommit.proc),
        set_on_complete_(table_.ASurfaceTransaction_setOnComplete.proc),
        apply_(table_.ASurfaceTransaction_apply.proc),
        create_returns_null_(create_returns_null) {
    instance_ = this;
    table_.ASurfaceTransaction_create.proc = []() -> ASurfaceTransaction* {
      instance_->create_count_++;
      return instance_->create_returns_null_
                 ? nullptr
                 : reinterpret_cast<ASurfaceTransaction*>(0x1);
    };
    table_.ASurfaceTransaction_delete.proc = [](ASurfaceTransaction*) {
      instance_->delete_count_++;
    };
    if (enable_set_on_commit) {
      table_.ASurfaceTransaction_setOnCommit.proc =
          [](ASurfaceTransaction*, void* ctx, ASurfaceTransaction_OnCommit fn) {
            instance_->pending_commit_callbacks_.push_back({ctx, fn});
          };
    } else {
      table_.ASurfaceTransaction_setOnCommit.proc = nullptr;
    }
    table_.ASurfaceTransaction_setOnComplete.proc =
        [](ASurfaceTransaction*, void* ctx, ASurfaceTransaction_OnComplete fn) {
          instance_->pending_complete_callbacks_.push_back({ctx, fn});
        };
    table_.ASurfaceTransaction_apply.proc = [](ASurfaceTransaction*) {
      instance_->apply_count_++;
    };
  }

  ~ScopedFakeSurfaceTransactions() {
    // SurfaceTransaction::Apply allocates callback contexts on the heap; invoke
    // every registered callback so its context is freed cleanly.
    FirePendingCommits();
    for (const CompleteCallback& callback : pending_complete_callbacks_) {
      callback.func(callback.context,
                    reinterpret_cast<ASurfaceTransactionStats*>(0x1));
    }
    table_.ASurfaceTransaction_create.proc = create_;
    table_.ASurfaceTransaction_delete.proc = delete_;
    table_.ASurfaceTransaction_setOnCommit.proc = set_on_commit_;
    table_.ASurfaceTransaction_setOnComplete.proc = set_on_complete_;
    table_.ASurfaceTransaction_apply.proc = apply_;
    instance_ = nullptr;
  }

  ScopedFakeSurfaceTransactions(const ScopedFakeSurfaceTransactions&) = delete;
  ScopedFakeSurfaceTransactions& operator=(
      const ScopedFakeSurfaceTransactions&) = delete;

  void FirePendingCommits() {
    auto callbacks = std::move(pending_commit_callbacks_);
    pending_commit_callbacks_.clear();
    for (const CommitCallback& callback : callbacks) {
      callback.func(callback.context,
                    reinterpret_cast<ASurfaceTransactionStats*>(0x1));
    }
  }

  int create_count() const { return create_count_; }
  int delete_count() const { return delete_count_; }
  int apply_count() const { return apply_count_; }
  size_t pending_commit_count() const {
    return pending_commit_callbacks_.size();
  }

 private:
  struct CommitCallback {
    void* context = nullptr;
    ASurfaceTransaction_OnCommit func = nullptr;
  };

  struct CompleteCallback {
    void* context = nullptr;
    ASurfaceTransaction_OnComplete func = nullptr;
  };

  static inline ScopedFakeSurfaceTransactions* instance_ = nullptr;

  impeller::android::ProcTable& table_;
  decltype(&ASurfaceTransaction_create) create_;
  decltype(&ASurfaceTransaction_delete) delete_;
  decltype(&ASurfaceTransaction_setOnCommit) set_on_commit_;
  decltype(&ASurfaceTransaction_setOnComplete) set_on_complete_;
  decltype(&ASurfaceTransaction_apply) apply_;
  const bool create_returns_null_;
  int create_count_ = 0;
  int delete_count_ = 0;
  int apply_count_ = 0;
  std::vector<CommitCallback> pending_commit_callbacks_;
  std::vector<CompleteCallback> pending_complete_callbacks_;
};

}  // namespace

TEST(AndroidSurfaceVKImpellerTest,
     DirectRouteCreatesOwnedTransactionAndTracksOnCommitWithoutCallingJNI) {
  ScopedFakeSurfaceTransactions fake_txs;
  auto jni_mock = std::make_shared<JNIMock>();
  int drained_calls = 0;
  auto router = std::make_shared<SurfaceTransactionRouter>(
      [&](const std::weak_ptr<SurfaceTransactionRouter>&) { drained_calls++; });
  router->SetFrameRoute(Route::kDirect);

  EXPECT_CALL(*jni_mock, createTransaction(_)).Times(0);

  auto cb = AndroidSurfaceVKImpeller::MakeCreateTransactionCB(jni_mock, router);
  impeller::android::SurfaceTransaction tx = cb();
  ASSERT_TRUE(tx.IsValid());
  EXPECT_EQ(fake_txs.create_count(), 1);
  EXPECT_EQ(fake_txs.apply_count(), 0);
  EXPECT_TRUE(router->HasUncommittedDirectFrames());

  EXPECT_TRUE(tx.Apply());
  EXPECT_EQ(fake_txs.apply_count(), 1);
  EXPECT_EQ(fake_txs.delete_count(), 1);
  EXPECT_EQ(fake_txs.pending_commit_count(), 1u);
  // Direct transaction remains uncommitted until ASurfaceTransaction_OnCommit
  // fires.
  EXPECT_TRUE(router->HasUncommittedDirectFrames());
  EXPECT_TRUE(router->ArmDirectDrainNotificationIfNeeded());
  EXPECT_EQ(drained_calls, 0);

  fake_txs.FirePendingCommits();
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
  EXPECT_EQ(drained_calls, 1);
}

TEST(AndroidSurfaceVKImpellerTest,
     DirectRouteReleasesUncommittedCountWhenDestroyedWithoutApply) {
  ScopedFakeSurfaceTransactions fake_txs;
  auto jni_mock = std::make_shared<JNIMock>();
  auto router = std::make_shared<SurfaceTransactionRouter>();
  router->SetFrameRoute(Route::kDirect);

  auto cb = AndroidSurfaceVKImpeller::MakeCreateTransactionCB(jni_mock, router);
  {
    impeller::android::SurfaceTransaction tx = cb();
    ASSERT_TRUE(tx.IsValid());
    EXPECT_TRUE(router->HasUncommittedDirectFrames());
  }
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
  EXPECT_EQ(fake_txs.apply_count(), 0);
  EXPECT_EQ(fake_txs.delete_count(), 1);
}

TEST(AndroidSurfaceVKImpellerTest,
     DirectRouteReleasesUncommittedCountWhenCreateReturnsNull) {
  ScopedFakeSurfaceTransactions fake_txs(/*enable_set_on_commit=*/true,
                                         /*create_returns_null=*/true);
  auto jni_mock = std::make_shared<JNIMock>();
  auto router = std::make_shared<SurfaceTransactionRouter>();
  router->SetFrameRoute(Route::kDirect);

  auto cb = AndroidSurfaceVKImpeller::MakeCreateTransactionCB(jni_mock, router);
  impeller::android::SurfaceTransaction tx = cb();
  EXPECT_FALSE(tx.IsValid());
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
}

TEST(AndroidSurfaceVKImpellerTest,
     DirectRouteReleasesUncommittedCountImmediatelyWhenSetOnCommitUnavailable) {
  ScopedFakeSurfaceTransactions fake_txs(/*enable_set_on_commit=*/false);
  auto jni_mock = std::make_shared<JNIMock>();
  auto router = std::make_shared<SurfaceTransactionRouter>();
  router->SetFrameRoute(Route::kDirect);

  auto cb = AndroidSurfaceVKImpeller::MakeCreateTransactionCB(jni_mock, router);
  impeller::android::SurfaceTransaction tx = cb();
  ASSERT_TRUE(tx.IsValid());
  EXPECT_TRUE(router->HasUncommittedDirectFrames());

  EXPECT_TRUE(tx.Apply());
  EXPECT_EQ(fake_txs.apply_count(), 1);
  EXPECT_EQ(fake_txs.pending_commit_count(), 0u);
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
}

TEST(AndroidSurfaceVKImpellerTest,
     DirectRouteOnCommitAfterRouterDestroyedIsSafe) {
  ScopedFakeSurfaceTransactions fake_txs;
  auto jni_mock = std::make_shared<JNIMock>();
  int drained_calls = 0;
  auto router = std::make_shared<SurfaceTransactionRouter>(
      [&](const std::weak_ptr<SurfaceTransactionRouter>&) { drained_calls++; });
  router->SetFrameRoute(Route::kDirect);

  auto cb = AndroidSurfaceVKImpeller::MakeCreateTransactionCB(jni_mock, router);
  impeller::android::SurfaceTransaction tx = cb();
  ASSERT_TRUE(tx.IsValid());
  EXPECT_TRUE(tx.Apply());
  EXPECT_EQ(fake_txs.pending_commit_count(), 1u);

  // Destroy the router and callback before SurfaceFlinger fires OnCommit.
  cb = nullptr;
  router.reset();
  fake_txs.FirePendingCommits();
  EXPECT_EQ(drained_calls, 0);
}

TEST(AndroidSurfaceVKImpellerTest,
     PlatformRouteBorrowsTransactionFromJNIAndPublishesOnApply) {
  ScopedFakeSurfaceTransactions fake_txs;
  auto jni_mock = std::make_shared<JNIMock>();
  auto router = std::make_shared<SurfaceTransactionRouter>();
  router->SetFrameRoute(Route::kPlatform);

  bool published = false;
  uint64_t cancel_handle = 0;
  auto* borrowed_tx = reinterpret_cast<ASurfaceTransaction*>(0x2);
  EXPECT_CALL(*jni_mock, createTransaction(_))
      .WillOnce(DoAll(
          SetArgReferee<0>(std::function<bool(uint64_t)>([&](uint64_t handle) {
            published = true;
            cancel_handle = handle;
            return true;
          })),
          Return(borrowed_tx)));

  auto cb = AndroidSurfaceVKImpeller::MakeCreateTransactionCB(jni_mock, router);
  impeller::android::SurfaceTransaction tx = cb();
  ASSERT_TRUE(tx.IsValid());
  EXPECT_EQ(fake_txs.create_count(), 0);
  EXPECT_FALSE(published);
  EXPECT_FALSE(router->HasUncommittedDirectFrames());

  bool canceled = false;
  EXPECT_TRUE(tx.Apply(nullptr, [&canceled]() { canceled = true; }));
  EXPECT_TRUE(published);
  EXPECT_NE(cancel_handle, 0u);
  // Java owns applying and deleting borrowed transactions.
  EXPECT_EQ(fake_txs.apply_count(), 0);
  EXPECT_EQ(fake_txs.delete_count(), 0);
  EXPECT_EQ(fake_txs.pending_commit_count(), 0u);
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
  impeller::android::SurfaceTransaction::CancelUnapplied(cancel_handle);
  EXPECT_TRUE(canceled);
}

TEST(AndroidSurfaceVKImpellerTest, NullRouterFallsBackToPlatformRoute) {
  ScopedFakeSurfaceTransactions fake_txs;
  auto jni_mock = std::make_shared<JNIMock>();

  bool published = false;
  uint64_t cancel_handle = 0;
  auto* borrowed_tx = reinterpret_cast<ASurfaceTransaction*>(0x3);
  EXPECT_CALL(*jni_mock, createTransaction(_))
      .WillOnce(DoAll(
          SetArgReferee<0>(std::function<bool(uint64_t)>([&](uint64_t handle) {
            published = true;
            cancel_handle = handle;
            return true;
          })),
          Return(borrowed_tx)));

  auto cb =
      AndroidSurfaceVKImpeller::MakeCreateTransactionCB(jni_mock, nullptr);
  impeller::android::SurfaceTransaction tx = cb();
  ASSERT_TRUE(tx.IsValid());
  EXPECT_EQ(fake_txs.create_count(), 0);

  EXPECT_TRUE(tx.Apply());
  EXPECT_TRUE(published);
  EXPECT_NE(cancel_handle, 0u);
  EXPECT_EQ(fake_txs.apply_count(), 0);
  impeller::android::SurfaceTransaction::CancelUnapplied(cancel_handle);
}

TEST(AndroidSurfaceVKImpellerTest,
     PlatformRouteReturnsInvalidTransactionWhenJNIReturnsNull) {
  ScopedFakeSurfaceTransactions fake_txs;
  auto jni_mock = std::make_shared<JNIMock>();
  auto router = std::make_shared<SurfaceTransactionRouter>();

  // Platform frame A is pending; Frame B routes via kPlatform because A is
  // uncommitted. If Java returns null for B's transaction,
  // MakeCreateTransactionCB must return an invalid transaction instead of
  // applying B directly on a different apply token (which could let A overtake
  // B).
  router->OnPlatformFrameSubmitted();
  router->SetFrameRoute(Route::kPlatform);

  EXPECT_CALL(*jni_mock, createTransaction(_)).WillOnce(Return(nullptr));

  auto cb = AndroidSurfaceVKImpeller::MakeCreateTransactionCB(jni_mock, router);
  impeller::android::SurfaceTransaction tx = cb();
  EXPECT_FALSE(tx.IsValid());
  EXPECT_FALSE(tx.Apply());
  EXPECT_EQ(fake_txs.create_count(), 0);
  EXPECT_EQ(fake_txs.apply_count(), 0);
  EXPECT_FALSE(router->HasUncommittedDirectFrames());

  // Draining Frame A leaves no stray direct count.
  router->OnPlatformFramesCommitted(1);
  EXPECT_FALSE(router->HasUncommittedPlatformFrames());
  EXPECT_FALSE(router->HasUncommittedDirectFrames());
}

}  // namespace testing
}  // namespace flutter
