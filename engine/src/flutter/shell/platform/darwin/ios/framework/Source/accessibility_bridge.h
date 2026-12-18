// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_ACCESSIBILITY_BRIDGE_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_ACCESSIBILITY_BRIDGE_H_

#import <UIKit/UIKit.h>

#include <memory>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/fml/memory/weak_ptr.h"
#include "flutter/lib/ui/semantics/custom_accessibility_action.h"
#include "flutter/lib/ui/semantics/semantics_node.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterChannels.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterTextInputPlugin.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterView.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterViewController_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/SemanticsObject.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/accessibility_bridge_ios.h"

namespace flutter {
class PlatformViewIOS;

/**
 * The numbers behind a spoken scroll status. Compared across frames to skip
 * repeated announcements without building strings.
 */
struct AccessibilityScrollStatus {
  enum class Form { kNone, kRows, kPage };

  Form form = Form::kNone;
  int32_t uid = -1;
  // 1-based first visible row (for kRows) or current page (for kPage).
  int64_t range_start = 0;
  // 1-based last visible row (for kRows); unused for kPage.
  int64_t range_end = 0;
  // Total rows (for kRows) or total pages (for kPage).
  int64_t total_count = 0;

  // Renders this status as the string UIAccessibilityPageScrolledNotification
  // expects, or nil if there is nothing accurate to say.
  NSString* Format() const;

  bool operator==(const AccessibilityScrollStatus& other) const = default;
};

/**
 * An accessibility instance is bound to the `FlutterEngine` through
 * `PlatformViewIOS` and can be rebound to one `FlutterViewController` at a
 * time.
 *
 * It helps populate the UIView's accessibilityElements property from Flutter's
 * semantics nodes.
 */
class AccessibilityBridge final : public AccessibilityBridgeIos {
 public:
  /** Delegate for handling iOS operations. */
  class IosDelegate {
   public:
    virtual ~IosDelegate() = default;
    /// Returns true when the FlutterViewController associated with the `view`
    /// is presenting a modal view controller.
    virtual bool IsFlutterViewControllerPresentingModalViewController(
        FlutterViewController* view_controller) = 0;
    virtual void PostAccessibilityNotification(UIAccessibilityNotifications notification,
                                               id argument) = 0;
  };

  AccessibilityBridge(FlutterViewController* view_controller,
                      PlatformViewIOS* platform_view,
                      __weak FlutterPlatformViewsController* platform_views_controller,
                      std::unique_ptr<IosDelegate> ios_delegate = nullptr);
  ~AccessibilityBridge();

  // Rebinds the cached semantics tree from `previousView` to `viewController` without recreating
  // the bridge. A non-nil new view controller must belong to the same engine because the platform
  // views controller is fixed for the lifetime of the bridge.
  void SetViewController(FlutterViewController* viewController, FlutterView* previousView);
  void UpdateSemantics(flutter::SemanticsNodeUpdates nodes,
                       const flutter::CustomAccessibilityActionUpdates& actions);
  // Returns true when a root semantics object is cached in the bridge.
  bool HasSemantics() const;
  void HandleEvent(NSDictionary<NSString*, id>* annotatedEvent);
  void DispatchSemanticsAction(int32_t id, flutter::SemanticsAction action) override;
  void DispatchSemanticsAction(int32_t id,
                               flutter::SemanticsAction action,
                               fml::MallocMapping args) override;
  void AccessibilityObjectDidBecomeFocused(int32_t id) override;
  void AccessibilityObjectDidLoseFocus(int32_t id) override;
  NSString* GetDefaultLocale() override { return view_controller_.applicationLocale; }

  UIView<UITextInput>* textInputView() override;

  UIView* view() const override { return view_controller_.view; }

  UIView* ViewIfLoaded() const override { return view_controller_.viewIfLoaded; }

  UIView* AccessibilityElementInitializationContainer() const override {
    return ViewIfLoaded() ?: accessibility_element_init_container_;
  }

  bool isVoiceOverRunning() const override { return view_controller_.isVoiceOverRunning; }

  fml::WeakPtr<AccessibilityBridge> GetWeakPtr();

  FlutterPlatformViewsController* GetPlatformViewsController() const override {
    return platform_views_controller_;
  };

  void clearState();

 private:
  bool AccessibilityElementsWereInstalledByBridge(NSArray* elements) const;
  void ClearAccessibilityElementsIfOwnedByBridge(UIView* view);
  void UpdateAccessibilityElementsForCurrentView();
  void NotifySemanticsObjectsViewChanged();
  SemanticsObject* GetOrCreateObject(int32_t id, flutter::SemanticsNodeUpdates& updates);
  SemanticsObject* FindNextFocusableIfNecessary();
  // Finds the first focusable SemanticsObject rooted at the parent. This includes the parent itself
  // if it is a focusable SemanticsObject.
  //
  // If the parent is nil, this function use the root SemanticsObject as the parent.
  SemanticsObject* FindFirstFocusable(SemanticsObject* parent);
  void VisitObjectsRecursivelyAndRemove(SemanticsObject* object,
                                        NSMutableArray<NSNumber*>* doomed_uids);

  __weak FlutterViewController* view_controller_;
  UIView* accessibility_element_init_container_;
  PlatformViewIOS* platform_view_;
  __weak FlutterPlatformViewsController* platform_views_controller_;

  // If the this id is kSemanticObjectIdInvalid, it means either nothing has
  // been focused or the focus is currently outside of the flutter application
  // (i.e. the status bar or keyboard)
  static constexpr int32_t kSemanticObjectIdInvalid = -1;
  int32_t last_focused_semantics_object_id_ = kSemanticObjectIdInvalid;

  // The last announced scroll status, used to skip repeats.
  AccessibilityScrollStatus last_scroll_status_;

  NSMutableDictionary<NSNumber*, SemanticsObject*>* objects_;
  FlutterBasicMessageChannel* accessibility_channel_;
  int32_t previous_route_id_ = 0;
  std::unordered_map<int32_t, flutter::CustomAccessibilityAction> actions_;
  std::vector<int32_t> previous_routes_;
  std::unique_ptr<IosDelegate> ios_delegate_;
  fml::WeakPtrFactory<AccessibilityBridge> weak_factory_;  // Must be the last member.
  FML_DISALLOW_COPY_AND_ASSIGN(AccessibilityBridge);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_ACCESSIBILITY_BRIDGE_H_
