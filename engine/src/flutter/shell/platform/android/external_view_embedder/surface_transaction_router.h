// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_SURFACE_TRANSACTION_ROUTER_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_SURFACE_TRANSACTION_ROUTER_H_

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>

#include "flutter/fml/macros.h"
#include "flutter/fml/memory/ref_ptr.h"
#include "flutter/fml/task_runner.h"

namespace flutter {

//------------------------------------------------------------------------------
/// @brief      Decides, per frame, how the SurfaceControl transactions of the
///             HCPP swapchain reach SurfaceFlinger, and coordinates ordering
///             across route transitions by tracking uncommitted platform-routed
///             and direct-routed frames.
///
///             A swapchain buffer is presented by applying a transaction.
///             There are two ways to do that:
///
///             - |Route::kDirect|: the raster thread owns the transaction and
///               applies it itself as soon as the frame is submitted.
///             - |Route::kPlatform|: the transaction is created by Java
///               (PlatformViewsController2.createUnpublishedTransaction) and
///               merged with the platform view mutations of the same frame on
///               the platform thread, which hands the merged transaction to
///               ViewRootImpl (AttachedSurfaceControl.applyTransactionOnDraw)
///               so that it is applied together with the next View hierarchy
///               draw.
///
///             The two routes apply with different apply tokens, so
///             SurfaceFlinger does not order them with respect to each other:
///
///             - Platform -> direct: a direct frame could otherwise overtake a
///               platform frame that is still waiting for its View draw,
///               showing the older buffer after the newer one. To prevent that,
///               the view embedder keeps routing frames through the platform
///               thread while |HasUncommittedPlatformFrames| is true. Because
///               those trailing frames are themselves platform-routed and
///               increment the count, returning to |Route::kDirect| under
///               continuous animation after a platform view or resize requires
///               a commit to land before the next frame evaluates the route (or
///               a brief pause in frame production); otherwise the router stays
///               fail-safely on |Route::kPlatform|. Similarly, if a
///               ViewRootImpl is torn down with a pending transaction unapplied
///               so its commit listener never fires, the count remains non-zero
///               and the router degrades fail-safely to |Route::kPlatform|
///               (TODO: consider recovering leaked counts when a brand-new
///               window attaches).
///             - Direct -> platform: a direct frame whose GPU acquire fence
///               takes longer to signal (for example, a heavy BackdropFilter)
///               can remain queued in SurfaceFlinger until the same
///               flushTransactionQueues() pass as the first platform-routed
///               frame. Because the two transactions carry different apply
///               tokens, SurfaceFlinger may apply the platform transaction
///               (new root buffer + platform view + overlay) first and the
///               older direct transaction second, overwriting the root surface
///               with the stale buffer while the platform view stays visible.
///               To prevent that without blocking the platform thread, every
///               direct transaction increments |uncommitted_direct_frames_| and
///               registers an ASurfaceTransaction_setOnCommit callback that
///               decrements it. When a platform-routed frame begins on the
///               platform thread, it calls
///               |ArmDirectDrainNotificationIfNeeded|: if all direct frames
///               have already committed (the common case), it proceeds
///               immediately with zero wait; otherwise PlatformViewsController2
///               defers all View mutations and the frame transaction into its
///               existing QueuedFrame until the router's drain callback signals
///               on the platform thread. (For a resize frame whose preceding
///               direct frame is still pending, this can defer the new-size
///               buffer by one vsync while Android draws the resized
///               hierarchy.)
///
///             Only the raster thread selects the route; all swapchain presents
///             on Android run inside
///             AndroidExternalViewEmbedder2::SubmitFlutterView (a present
///             outside SubmitFlutterView would see the default |Route::kDirect|
///             and apply directly). The uncommitted counts and drain
///             notification flag are shared across the raster thread
///             (submission), the platform thread (platform commit / arming),
///             and SurfaceFlinger's Binder callback thread (direct commit), and
///             are therefore atomic.
///
class SurfaceTransactionRouter final
    : public std::enable_shared_from_this<SurfaceTransactionRouter> {
 public:
  enum class Route {
    kDirect,
    kPlatform,
  };

  // Invoked from the thread running |OnDirectFrameCommitted| (typically
  // SurfaceFlinger's Binder callback thread) when |uncommitted_direct_frames_|
  // transitions to zero after |ArmDirectDrainNotificationIfNeeded| armed a
  // notification. Receives a weak_ptr to this router so asynchronous dispatch
  // can safely re-check/re-arm on the target thread without extending the
  // router's lifetime or creating a reference cycle.
  using DirectFramesDrainedCallback =
      std::function<void(const std::weak_ptr<SurfaceTransactionRouter>&)>;

  //----------------------------------------------------------------------------
  /// @brief      Creates a |DirectFramesDrainedCallback| that hops to
  ///             |platform_task_runner| and invokes
  ///             |on_drained_on_platform_thread| once no direct frames remain
  ///             uncommitted.
  ///
  ///             If a newer direct frame is uncommitted when the posted task
  ///             runs (for example, if a Binder thread was preempted between
  ///             its decrement CAS and flag exchange and consumed a newer arm),
  ///             the task re-arms via |ArmDirectDrainNotificationIfNeeded|
  ///             instead of dropping the wakeup.
  ///
  static DirectFramesDrainedCallback MakePlatformDrainCallback(
      fml::RefPtr<fml::TaskRunner> platform_task_runner,
      std::function<void()> on_drained_on_platform_thread);

  explicit SurfaceTransactionRouter(
      DirectFramesDrainedCallback on_direct_frames_drained = nullptr);

  ~SurfaceTransactionRouter();

  //----------------------------------------------------------------------------
  /// @brief      Selects the route of the frame that is being submitted. The
  ///             route stays in effect until it is set again, so the caller
  ///             must restore |Route::kDirect| when the submission is over.
  ///
  /// @note       Raster thread only.
  ///
  void SetFrameRoute(Route route);

  //----------------------------------------------------------------------------
  /// @brief      The route of the frame that is being submitted. Read by the
  ///             swapchain when it creates the transaction that presents a
  ///             buffer.
  ///
  /// @note       Raster thread only.
  ///
  Route GetFrameRoute() const;

  //----------------------------------------------------------------------------
  /// @brief      Records that a frame was handed to the platform thread.
  ///
  /// @note       Thread safe.
  ///
  void OnPlatformFrameSubmitted();

  //----------------------------------------------------------------------------
  /// @brief      Records that SurfaceFlinger committed |count| platform-routed
  ///             frames (which may have been coalesced into a single deferred
  ///             frame in Java), or that they were dropped without ever being
  ///             applied. Non-positive counts and commits not matched by
  ///             earlier |OnPlatformFrameSubmitted| calls are ignored.
  ///
  /// @note       Thread safe.
  ///
  void OnPlatformFramesCommitted(int32_t count);

  //----------------------------------------------------------------------------
  /// @brief      Whether any platform-routed frame is still uncommitted.
  ///
  /// @note       Thread safe.
  ///
  bool HasUncommittedPlatformFrames() const;

  //----------------------------------------------------------------------------
  /// @brief      Records that a direct-routed transaction is about to be
  ///             applied on the raster thread.
  ///
  /// @note       Thread safe.
  ///
  void OnDirectFrameSubmitted();

  //----------------------------------------------------------------------------
  /// @brief      Records that SurfaceFlinger committed a direct-routed
  ///             transaction (or that the transaction failed/was discarded
  ///             before applying). When the uncommitted direct count drops to
  ///             zero and a drain notification was armed, invokes
  ///             |on_direct_frames_drained_|.
  ///
  /// @note       Thread safe (typically called on a Binder callback thread).
  ///
  void OnDirectFrameCommitted();

  //----------------------------------------------------------------------------
  /// @brief      Whether any direct-routed transaction is still uncommitted.
  ///
  /// @note       Thread safe.
  ///
  bool HasUncommittedDirectFrames() const;

  //----------------------------------------------------------------------------
  /// @brief      Checks whether any direct-routed transactions are still
  ///             uncommitted and, if so, arms |on_direct_frames_drained_| so it
  ///             will fire once they all commit. Uses a race-free arm-then-
  ///             recheck barrier against |OnDirectFrameCommitted|.
  ///
  ///             Returns |false| immediately if no direct transactions are
  ///             pending; returns |true| if the caller should defer applying
  ///             platform-routed View mutations and transactions until the
  ///             drain notification arrives.
  ///
  /// @note       Platform thread only.
  ///
  bool ArmDirectDrainNotificationIfNeeded();

  //----------------------------------------------------------------------------
  /// @brief      Records whether Java's PlatformViewsController2 has pending
  ///             overlay work (deferred reparent or visibility re-sync) that
  ///             must run inside commitActiveFrame(). While true, the view
  ///             embedder keeps routing frames through |Route::kPlatform| so
  ///             pending overlay state is never stranded on |Route::kDirect|.
  ///
  /// @note       Thread safe.
  ///
  void SetHasPendingOverlaySync(bool pending);

  //----------------------------------------------------------------------------
  /// @brief      Whether Java has pending overlay reparent or visibility sync.
  ///
  /// @note       Thread safe.
  ///
  bool HasPendingOverlaySync() const;

  //----------------------------------------------------------------------------
  /// @brief      Records that the root swapchain was resized on the raster
  ///             thread (e.g. via PlatformViewAndroid::NotifyChanged), which
  ///             can happen before the UI thread updates layer_tree.frame_size.
  ///             The next frame submission consumes this flag and routes via
  ///             |Route::kPlatform| so the resized AHB buffer synchronizes
  ///             with ViewRootImpl BLAST sync.
  ///
  /// @note       Thread safe.
  ///
  void OnSurfaceResized();

  //----------------------------------------------------------------------------
  /// @brief      Consumes and returns whether a root swapchain resize was
  ///             recorded since the previous submission.
  ///
  /// @note       Thread safe.
  ///
  bool ConsumeSurfaceResized();

 private:
  // Raster thread only.
  Route frame_route_ = Route::kDirect;

  std::atomic<int32_t> uncommitted_platform_frames_{0};
  std::atomic<int32_t> uncommitted_direct_frames_{0};
  std::atomic<bool> notify_on_direct_drain_{false};
  std::atomic<bool> has_pending_overlay_sync_{false};
  std::atomic<bool> surface_resized_{false};
  const DirectFramesDrainedCallback on_direct_frames_drained_;

  FML_DISALLOW_COPY_AND_ASSIGN(SurfaceTransactionRouter);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_SURFACE_TRANSACTION_ROUTER_H_
