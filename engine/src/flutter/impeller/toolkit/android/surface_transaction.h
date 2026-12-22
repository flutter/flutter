// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_TOOLKIT_ANDROID_SURFACE_TRANSACTION_H_
#define FLUTTER_IMPELLER_TOOLKIT_ANDROID_SURFACE_TRANSACTION_H_

#include <cstdint>
#include <functional>
#include <map>

#include "flutter/fml/unique_fd.h"
#include "flutter/fml/unique_object.h"
#include "impeller/geometry/color.h"
#include "impeller/toolkit/android/proc_table.h"

namespace impeller::android {

class SurfaceControl;
class HardwareBuffer;

/// @brief A wrapper class that indicates whether a SurfaceTransaction was
/// created by the flutter engine or was borrowed from Java for platform
/// interop.
struct WrappedSurfaceTransaction {
  using PublishCallback = std::function<bool(uint64_t cancel_handle)>;

  ASurfaceTransaction* tx = nullptr;

  /// Whether this SurfaceTransaction was created by the engine or imported from
  /// Java.
  bool owned = true;

  /// Invoked after all native writes into a borrowed (non-owned) transaction
  /// have completed, to hand the transaction back to Java for application along
  /// with a non-zero handle that Java can pass to
  /// `SurfaceTransaction::CancelUnapplied` if the transaction is discarded
  /// without ever being applied. Returns `true` if Java accepted the
  /// transaction, or `false` if publication failed (in which case
  /// `SurfaceTransaction::Apply` retires the handle without invoking
  /// `on_cancel` and returns `false`).
  PublishCallback publish_callback;

  bool operator==(const WrappedSurfaceTransaction& other) const {
    return other.tx == tx;
  }
};

//------------------------------------------------------------------------------
/// @brief      A wrapper for ASurfaceTransaction.
///             https://developer.android.com/ndk/reference/group/native-activity#asurfacetransaction
///
///             A surface transaction is a collection of updates to the
///             hierarchy of surfaces (represented by `ASurfaceControl`
///             instances) that are applied atomically in the compositor.
///
///             This wrapper is only available on Android API 29 and above.
///
/// @note       Transactions should be short lived objects (create, apply,
///             collect). But, if these are used on multiple threads, they must
///             be externally synchronized.
///
class SurfaceTransaction {
 public:
  //----------------------------------------------------------------------------
  /// @return     `true` if any surface transactions can be created on this
  ///             platform.
  ///
  static bool IsAvailableOnPlatform();

  using OnCommitCallback = std::function<void()>;
  using OnCancelCallback = std::function<void()>;
  using PublishCallback = WrappedSurfaceTransaction::PublishCallback;

  //----------------------------------------------------------------------------
  /// @brief      Retires a borrowed transaction's pending completion entry when
  ///             Java discards the transaction without applying it to
  ///             SurfaceFlinger. Invokes the `OnCancelCallback` passed to
  ///             `Apply` (if any) at most once and frees the registered state
  ///             so a dropped transaction cannot leak. Safe to call with 0 or
  ///             a handle that was already completed or canceled.
  ///
  /// @note       Thread safe.
  ///
  static void CancelUnapplied(uint64_t handle);

  //----------------------------------------------------------------------------
  /// @brief      Unregisters a pending borrowed transaction handle without
  ///             invoking either its completion or cancellation callback. Used
  ///             when the owning swapchain tears down so registry entries
  ///             cannot outlive a lost window draw, while late callbacks become
  ///             safe no-ops.
  ///
  /// @note       Thread safe.
  ///
  static void RetirePendingHandle(uint64_t handle);

  SurfaceTransaction();

  //----------------------------------------------------------------------------
  /// @brief      Creates a natively owned transaction with an optional commit
  ///             callback invoked via `ASurfaceTransaction_setOnCommit` once
  ///             SurfaceFlinger has committed the applied transaction.
  ///
  ///             If the transaction cannot be created, is destroyed without
  ///             being applied, or `ASurfaceTransaction_setOnCommit` is
  ///             unavailable (API < 31), the callback is destroyed without
  ///             being invoked so any RAII guard it holds can clean up.
  ///
  explicit SurfaceTransaction(OnCommitCallback on_commit_callback);

  ~SurfaceTransaction();

  SurfaceTransaction(const SurfaceTransaction&) = delete;

  SurfaceTransaction& operator=(const SurfaceTransaction&) = delete;

  //----------------------------------------------------------------------------
  /// @brief      Wraps a transaction borrowed from Java.
  ///
  /// @param[in]  transaction       The borrowed transaction.
  /// @param[in]  publish_callback  Invoked from `Apply` once all native writes
  ///                               into the transaction have completed, passing
  ///                               the cancellation handle registered for this
  ///                               transaction. This is the point at which it
  ///                               is safe for Java to merge, apply, or close
  ///                               the transaction.
  ///
  SurfaceTransaction(ASurfaceTransaction* transaction,
                     PublishCallback publish_callback);

  bool IsValid() const;

  bool IsOwned() const;

  //----------------------------------------------------------------------------
  /// @brief      Encodes that the updated contents of a surface control are
  ///             specified by the given hardware buffer. The update will not be
  ///             committed till the call to `Apply` however.
  ///
  /// @see        `SurfaceTransaction::Apply`.
  ///
  /// @param[in]  control         The control.
  /// @param[in]  buffer          The hardware buffer.
  /// @param[in]  acquire_fence   The fence to wait on before setting the
  ///                             contents.
  ///
  /// @return     If the update was encoded in the transaction.
  ///
  [[nodiscard]] bool SetContents(const SurfaceControl* control,
                                 const HardwareBuffer* buffer,
                                 fml::UniqueFD acquire_fence = {});

  //----------------------------------------------------------------------------
  /// @brief      Encodes the updated background color of the surface control.
  ///             The update will not be committed till the call to `Apply`
  ///             however.
  ///
  /// @see        `SurfaceTransaction::Apply`.
  ///
  /// @param[in]  control  The control
  /// @param[in]  color    The color
  ///
  /// @return     `true` if the background control will be set when transaction
  ///              is applied.
  ///
  [[nodiscard]] bool SetBackgroundColor(const SurfaceControl& control,
                                        const Color& color);

  using OnCompleteCallback = std::function<void(ASurfaceTransactionStats*)>;

  //----------------------------------------------------------------------------
  /// @brief      Applies the updated encoded in the transaction and invokes the
  ///             callback when the updated are complete.
  ///
  /// @warning    The callback will be invoked on a system managed thread.
  ///
  /// @note       It is fine to immediately destroy the transaction after the
  ///             call to apply. It is not necessary to wait for transaction
  ///             completion to collect the transaction handle.
  ///
  /// @param[in]  callback          The callback invoked when SurfaceFlinger
  ///                               completes an applied transaction.
  /// @param[in]  on_cancel         Optional callback invoked instead of
  ///                               `callback` if a borrowed transaction is
  ///                               discarded unapplied via `CancelUnapplied`.
  /// @param[out] out_cancel_handle Optional output receiving the registered
  ///                               token for a borrowed transaction (0 for
  ///                               owned transactions).
  ///
  /// @return     `true` if the surface transaction was applied (or published
  ///             for borrowed transactions). `true` does not indicate the
  ///             application was completed however. Only the invocation of the
  ///             callback denotes transaction completion.
  ///
  [[nodiscard]] bool Apply(OnCompleteCallback callback = nullptr,
                           OnCancelCallback on_cancel = nullptr,
                           uint64_t* out_cancel_handle = nullptr);

  //----------------------------------------------------------------------------
  /// @brief      Set the new parent control of the given control. If the new
  ///             parent is null, it is removed from the control hierarchy.
  ///
  /// @param[in]  control     The control
  /// @param[in]  new_parent  The new parent
  ///
  /// @return     `true` if the control will be re-parented when the transaction
  ///             is applied.
  ///
  [[nodiscard]] bool SetParent(const SurfaceControl& control,
                               const SurfaceControl* new_parent = nullptr);

 private:
  struct UniqueASurfaceTransactionTraits {
    static WrappedSurfaceTransaction InvalidValue() { return {}; }

    static bool IsValid(const WrappedSurfaceTransaction& value) {
      return value.tx != nullptr;
    }

    static void Free(const WrappedSurfaceTransaction& value) {
      if (value.owned && value.tx) {
        GetProcTable().ASurfaceTransaction_delete(value.tx);
      }
    }
  };

  fml::UniqueObject<WrappedSurfaceTransaction, UniqueASurfaceTransactionTraits>
      transaction_;
  OnCommitCallback on_commit_callback_;
};

}  // namespace impeller::android

#endif  // FLUTTER_IMPELLER_TOOLKIT_ANDROID_SURFACE_TRANSACTION_H_
