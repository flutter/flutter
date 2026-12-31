// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/impeller/toolkit/android/surface_transaction.h"

#include <limits>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <utility>

#include "flutter/impeller/toolkit/android/hardware_buffer.h"
#include "flutter/impeller/toolkit/android/surface_control.h"
#include "impeller/base/validation.h"

namespace impeller::android {

namespace {

struct TransactionInFlightData {
  SurfaceTransaction::OnCompleteCallback callback;
};

struct TransactionCommitData {
  SurfaceTransaction::OnCommitCallback callback;
};

struct BorrowedTransactionData {
  SurfaceTransaction::OnCompleteCallback on_complete;
  SurfaceTransaction::OnCancelCallback on_cancel;
};

// Tracks pending borrowed transactions by integer token so that an unapplied
// transaction discarded in Java can be retired and freed cleanly via
// SurfaceTransaction::CancelUnapplied without leaking or risking a
// use-after-free if an OnComplete callback arrives concurrently.
class BorrowedTransactionRegistry {
 public:
  static BorrowedTransactionRegistry& Instance() {
    static auto* instance = new BorrowedTransactionRegistry();
    return *instance;
  }

  uintptr_t Register(std::shared_ptr<BorrowedTransactionData> data) {
    std::lock_guard lock(mutex_);
    uintptr_t token = next_token_;
    while (token == 0 || pending_.find(token) != pending_.end()) {
      ++token;
    }
    next_token_ = token + 1;
    pending_.emplace(token, std::move(data));
    return token;
  }

  std::shared_ptr<BorrowedTransactionData> Take(uintptr_t token) {
    if (token == 0) {
      return nullptr;
    }
    std::lock_guard lock(mutex_);
    auto it = pending_.find(token);
    if (it == pending_.end()) {
      return nullptr;
    }
    std::shared_ptr<BorrowedTransactionData> data = std::move(it->second);
    pending_.erase(it);
    return data;
  }

 private:
  std::mutex mutex_;
  uintptr_t next_token_ = 1;
  std::unordered_map<uintptr_t, std::shared_ptr<BorrowedTransactionData>>
      pending_;
};

void OnBorrowedTransactionComplete(void* context,
                                   ASurfaceTransactionStats* stats) {
  const uintptr_t token = reinterpret_cast<uintptr_t>(context);
  auto data = BorrowedTransactionRegistry::Instance().Take(token);
  if (data && data->on_complete) {
    data->on_complete(stats);
  }
}

}  // namespace

SurfaceTransaction::SurfaceTransaction() : SurfaceTransaction(nullptr) {}

SurfaceTransaction::SurfaceTransaction(OnCommitCallback on_commit_callback)
    : transaction_(WrappedSurfaceTransaction{
          GetProcTable().ASurfaceTransaction_create(), /*owned=*/true,
          /*publish_callback=*/nullptr}) {
  if (transaction_.is_valid()) {
    on_commit_callback_ = std::move(on_commit_callback);
  }
}

SurfaceTransaction::SurfaceTransaction(ASurfaceTransaction* transaction,
                                       PublishCallback publish_callback)
    : transaction_(WrappedSurfaceTransaction{transaction, /*owned=*/false,
                                             std::move(publish_callback)}) {}

SurfaceTransaction::~SurfaceTransaction() = default;

bool SurfaceTransaction::IsValid() const {
  return transaction_.is_valid();
}

bool SurfaceTransaction::IsOwned() const {
  return transaction_.is_valid() && transaction_.get().owned;
}

void SurfaceTransaction::CancelUnapplied(uint64_t handle) {
  if (handle == 0 || handle > std::numeric_limits<uintptr_t>::max()) {
    return;
  }
  auto data = BorrowedTransactionRegistry::Instance().Take(
      static_cast<uintptr_t>(handle));
  if (data && data->on_cancel) {
    data->on_cancel();
  }
}

void SurfaceTransaction::RetirePendingHandle(uint64_t handle) {
  if (handle == 0 || handle > std::numeric_limits<uintptr_t>::max()) {
    return;
  }
  BorrowedTransactionRegistry::Instance().Take(static_cast<uintptr_t>(handle));
}

bool SurfaceTransaction::Apply(OnCompleteCallback callback,
                               OnCancelCallback on_cancel,
                               uint64_t* out_cancel_handle) {
  if (out_cancel_handle != nullptr) {
    *out_cancel_handle = 0;
  }
  if (!IsValid()) {
    return false;
  }

  if (!callback) {
    callback = [](auto) {};
  }

  const auto& proc_table = GetProcTable();

  // If the transaction was created in Java, then it must be applied in
  // the Java PlatformViewController and not as a part of the engine render
  // loop.
  if (!transaction_.get().owned) {
    PublishCallback publish_cb = std::move(transaction_.get().publish_callback);
    if (!publish_cb) {
      transaction_.reset();
      return false;
    }
    auto data = std::make_shared<BorrowedTransactionData>();
    data->on_complete = std::move(callback);
    data->on_cancel = std::move(on_cancel);
    const uintptr_t token =
        BorrowedTransactionRegistry::Instance().Register(std::move(data));
    if (out_cancel_handle != nullptr) {
      *out_cancel_handle = static_cast<uint64_t>(token);
    }
    proc_table.ASurfaceTransaction_setOnComplete(
        transaction_.get().tx,           //
        reinterpret_cast<void*>(token),  //
        &OnBorrowedTransactionComplete);
    // All native writes into the transaction are done at this point. Hand it
    // back to Java, which owns applying or canceling it.
    transaction_.reset();
    if (!publish_cb(static_cast<uint64_t>(token))) {
      // Publication failed (e.g., FlutterJNI detached or threw). Retire the
      // registry entry without invoking on_cancel so the caller handles the
      // `false` return directly without double-accounting.
      RetirePendingHandle(static_cast<uint64_t>(token));
      if (out_cancel_handle != nullptr) {
        *out_cancel_handle = 0;
      }
      return false;
    }
    return true;
  }

  auto data = std::make_unique<TransactionInFlightData>();
  data->callback = std::move(callback);
  proc_table.ASurfaceTransaction_setOnComplete(
      transaction_.get().tx,  //
      data.release(),         //
      [](void* context, ASurfaceTransactionStats* stats) -> void {
        auto data = reinterpret_cast<TransactionInFlightData*>(context);
        data->callback(stats);
        delete data;
      });

  if (on_commit_callback_ &&
      proc_table.ASurfaceTransaction_setOnCommit.IsAvailable()) {
    auto commit_data = std::make_unique<TransactionCommitData>();
    commit_data->callback = std::move(on_commit_callback_);
    proc_table.ASurfaceTransaction_setOnCommit(
        transaction_.get().tx,  //
        commit_data.release(),  //
        [](void* context, ASurfaceTransactionStats* stats) -> void {
          auto data = reinterpret_cast<TransactionCommitData*>(context);
          data->callback();
          delete data;
        });
  }

  proc_table.ASurfaceTransaction_apply(transaction_.get().tx);

  // Transactions may not be applied over and over. Also clear any unregistered
  // on-commit callback (e.g. when ASurfaceTransaction_setOnCommit is
  // unavailable on API < 31) so any RAII guard it holds runs promptly.
  on_commit_callback_ = nullptr;
  transaction_.reset();
  return true;
}

bool SurfaceTransaction::SetContents(const SurfaceControl* control,
                                     const HardwareBuffer* buffer,
                                     fml::UniqueFD acquire_fence) {
  if (!IsValid() || control == nullptr || buffer == nullptr) {
    VALIDATION_LOG << "Invalid transaction, control, or buffer.";
    return false;
  }
  GetProcTable().ASurfaceTransaction_setBuffer(
      transaction_.get().tx,                                   //
      control->GetHandle(),                                    //
      buffer->GetHandle(),                                     //
      acquire_fence.is_valid() ? acquire_fence.release() : -1  //
  );
  return true;
}

bool SurfaceTransaction::SetBackgroundColor(const SurfaceControl& control,
                                            const Color& color) {
  if (!IsValid() || !control.IsValid()) {
    return false;
  }
  GetProcTable().ASurfaceTransaction_setColor(transaction_.get().tx,  //
                                              control.GetHandle(),    //
                                              color.red,              //
                                              color.green,            //
                                              color.blue,             //
                                              color.alpha,            //
                                              ADATASPACE_SRGB_LINEAR  //
  );
  return true;
}

bool SurfaceTransaction::SetParent(const SurfaceControl& control,
                                   const SurfaceControl* new_parent) {
  if (!IsValid() || !control.IsValid()) {
    return false;
  }
  if (new_parent && !new_parent->IsValid()) {
    return false;
  }
  GetProcTable().ASurfaceTransaction_reparent(
      transaction_.get().tx,                                     //
      control.GetHandle(),                                       //
      new_parent == nullptr ? nullptr : new_parent->GetHandle()  //
  );
  return true;
}

bool SurfaceTransaction::IsAvailableOnPlatform() {
  return GetProcTable().IsValid() &&
         GetProcTable().ASurfaceTransaction_create.IsAvailable();
}

}  // namespace impeller::android
