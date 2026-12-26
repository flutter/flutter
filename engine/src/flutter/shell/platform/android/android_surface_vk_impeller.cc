// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/android_surface_vk_impeller.h"

#include <atomic>
#include <memory>
#include <utility>

#include "flutter/fml/concurrent_message_loop.h"
#include "flutter/fml/logging.h"
#include "flutter/fml/memory/ref_ptr.h"
#include "flutter/impeller/renderer/backend/vulkan/context_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/swapchain/swapchain_vk.h"
#include "flutter/shell/gpu/gpu_surface_vulkan_impeller.h"
#include "flutter/vulkan/vulkan_native_surface_android.h"
#include "impeller/renderer/backend/vulkan/swapchain/ahb/ahb_swapchain_vk.h"
#include "impeller/toolkit/android/surface_transaction.h"

namespace flutter {

AndroidSurfaceVKImpeller::AndroidSurfaceVKImpeller(
    const std::shared_ptr<AndroidContextVKImpeller>& android_context,
    std::shared_ptr<SurfaceTransactionRouter> transaction_router)
    : transaction_router_(std::move(transaction_router)) {
  is_valid_ = android_context->IsValid();

  auto& context_vk =
      impeller::ContextVK::Cast(*android_context->GetImpellerContext());
  surface_context_vk_ = context_vk.CreateSurfaceContext();
}

AndroidSurfaceVKImpeller::~AndroidSurfaceVKImpeller() = default;

bool AndroidSurfaceVKImpeller::IsValid() const {
  return is_valid_;
}

void AndroidSurfaceVKImpeller::TeardownOnScreenContext() {
  surface_context_vk_->TeardownSwapchain();
}

std::unique_ptr<Surface> AndroidSurfaceVKImpeller::CreateGPUSurface(
    GrDirectContext* gr_context) {
  if (!IsValid()) {
    return nullptr;
  }

  if (!native_window_ || !native_window_->IsValid()) {
    return nullptr;
  }

  std::unique_ptr<GPUSurfaceVulkanImpeller> gpu_surface =
      std::make_unique<GPUSurfaceVulkanImpeller>(nullptr, surface_context_vk_);

  if (!gpu_surface->IsValid()) {
    return nullptr;
  }

  return gpu_surface;
}

bool AndroidSurfaceVKImpeller::OnScreenSurfaceResize(const DlISize& size) {
  surface_context_vk_->UpdateSurfaceSize(
      impeller::ISize{size.width, size.height});
  return true;
}

bool AndroidSurfaceVKImpeller::ResourceContextMakeCurrent() {
  return true;
}

bool AndroidSurfaceVKImpeller::ResourceContextClearCurrent() {
  return true;
}

impeller::CreateTransactionCB AndroidSurfaceVKImpeller::MakeCreateTransactionCB(
    std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
    std::shared_ptr<SurfaceTransactionRouter> transaction_router) {
  return [jni_facade = std::move(jni_facade),
          router = std::move(transaction_router)]() {
    FML_CHECK(jni_facade) << "JNI was nullptr";
    auto make_tracked_direct_transaction = [&router]() {
      if (!router) {
        return impeller::android::SurfaceTransaction();
      }
      struct DirectFrameCommitToken {
        std::weak_ptr<SurfaceTransactionRouter> router;
        std::atomic<bool> committed{false};

        void Commit() {
          if (!committed.exchange(true, std::memory_order_acq_rel)) {
            // Locking on a Binder callback thread may run
            // ~SurfaceTransactionRouter there if the shell tore down
            // concurrently; its captured TaskRunner and JNI facade are
            // thread-safe to destroy on any thread.
            if (auto locked = router.lock()) {
              locked->OnDirectFrameCommitted();
            }
          }
        }

        ~DirectFrameCommitToken() { Commit(); }
      };

      router->OnDirectFrameSubmitted();
      auto token = std::make_shared<DirectFrameCommitToken>();
      token->router = router;
      return impeller::android::SurfaceTransaction(
          [token = std::move(token)]() { token->Commit(); });
    };

    // The embedder latches the route for the whole frame submission; see
    // |SurfaceTransactionRouter|. Without a router every frame goes through
    // the platform thread.
    if (router &&
        router->GetFrameRoute() == SurfaceTransactionRouter::Route::kDirect) {
      return make_tracked_direct_transaction();
    }
    std::function<bool(uint64_t)> publish_callback;
    ASurfaceTransaction* tx = jni_facade->createTransaction(publish_callback);
    if (tx == nullptr) {
      if (router) {
        // On Route::kPlatform, do not fall back to a direct transaction:
        // direct transactions use a different apply token and could overtake
        // an earlier uncommitted platform frame or split a root/overlay pair.
        // Return an invalid transaction so Present() fails cleanly.
        return impeller::android::SurfaceTransaction(nullptr, nullptr);
      }
      return make_tracked_direct_transaction();
    }
    return impeller::android::SurfaceTransaction(tx,
                                                 std::move(publish_callback));
  };
}

bool AndroidSurfaceVKImpeller::SetNativeWindow(
    fml::RefPtr<AndroidNativeWindow> window,
    const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade) {
  if (window && (native_window_ == window)) {
    return OnScreenSurfaceResize(window->GetSize());
  }

  native_window_ = nullptr;

  if (!window || !window->IsValid()) {
    return false;
  }

  impeller::CreateTransactionCB cb =
      MakeCreateTransactionCB(jni_facade, transaction_router_);

  auto swapchain = impeller::SwapchainVK::Create(
      std::reinterpret_pointer_cast<impeller::Context>(
          surface_context_vk_->GetParent()),
      window->handle(), cb);

  if (surface_context_vk_->SetSwapchain(std::move(swapchain))) {
    native_window_ = std::move(window);
    return true;
  }

  return false;
}

std::shared_ptr<impeller::Context>
AndroidSurfaceVKImpeller::GetImpellerContext() {
  return surface_context_vk_;
}

}  // namespace flutter
