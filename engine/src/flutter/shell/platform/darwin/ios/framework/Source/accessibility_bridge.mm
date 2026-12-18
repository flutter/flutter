// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/framework/Source/accessibility_bridge.h"

#include <algorithm>
#include <cmath>
#include <utility>

#include "flutter/fml/logging.h"
#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterViewController_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/TextInputSemanticsObject.h"
#import "flutter/shell/platform/darwin/ios/platform_view_ios.h"

#include "flutter/common/constants.h"

#pragma GCC diagnostic error "-Wundeclared-selector"

FLUTTER_ASSERT_ARC

namespace flutter {
namespace {

class DefaultIosDelegate : public AccessibilityBridge::IosDelegate {
 public:
  bool IsFlutterViewControllerPresentingModalViewController(
      FlutterViewController* view_controller) override {
    if (view_controller) {
      return view_controller.isPresentingViewController;
    } else {
      return false;
    }
  }

  void PostAccessibilityNotification(UIAccessibilityNotifications notification,
                                     id argument) override {
    UIAccessibilityPostNotification(notification, argument);
  }
};
}  // namespace

AccessibilityBridge::AccessibilityBridge(
    FlutterViewController* view_controller,
    PlatformViewIOS* platform_view,
    __weak FlutterPlatformViewsController* platform_views_controller,
    std::unique_ptr<IosDelegate> ios_delegate)
    : view_controller_(view_controller),
      accessibility_element_init_container_([[UIView alloc] initWithFrame:CGRectZero]),
      platform_view_(platform_view),
      platform_views_controller_(platform_views_controller),
      objects_([[NSMutableDictionary alloc] init]),
      previous_routes_({}),
      ios_delegate_(ios_delegate ? std::move(ios_delegate)
                                 : std::make_unique<DefaultIosDelegate>()),
      weak_factory_(this) {
  accessibility_channel_ = [[FlutterBasicMessageChannel alloc]
         initWithName:@"flutter/accessibility"
      binaryMessenger:platform_view->GetOwnerViewController().engine.binaryMessenger
                codec:[FlutterStandardMessageCodec sharedInstance]];
  fml::WeakPtr<AccessibilityBridge> weak_self = GetWeakPtr();
  [accessibility_channel_ setMessageHandler:^(id message, FlutterReply reply) {
    if (weak_self) {
      weak_self->HandleEvent((NSDictionary*)message);
    }
    reply(nil);
  }];
}

AccessibilityBridge::~AccessibilityBridge() {
  [accessibility_channel_ setMessageHandler:nil];
  clearState();
}

void AccessibilityBridge::SetViewController(FlutterViewController* viewController,
                                            FlutterView* previousView) {
  if (viewController) {
    FML_DCHECK(viewController.platformViewsController == platform_views_controller_)
        << "A reattached FlutterViewController must belong to the same FlutterEngine.";
  }
  view_controller_ = viewController;
  UIView* currentView = ViewIfLoaded();
  if (previousView != currentView) {
    ClearAccessibilityElementsIfOwnedByBridge(previousView);
  }
  UpdateAccessibilityElementsForCurrentView();
  NotifySemanticsObjectsViewChanged();
}

UIView<UITextInput>* AccessibilityBridge::textInputView() {
  return [[platform_view_->GetOwnerViewController().engine textInputPlugin] textInputView];
}

bool AccessibilityBridge::HasSemantics() const {
  return objects_[@(kRootNodeId)] != nil;
}

void AccessibilityBridge::AccessibilityObjectDidBecomeFocused(int32_t id) {
  last_focused_semantics_object_id_ = id;
  [accessibility_channel_ sendMessage:@{@"type" : @"didGainFocus", @"nodeId" : @(id)}];
}

void AccessibilityBridge::AccessibilityObjectDidLoseFocus(int32_t id) {
  if (last_focused_semantics_object_id_ == id) {
    last_focused_semantics_object_id_ = kSemanticObjectIdInvalid;
  }
}

namespace {

// Computes the numbers to announce for `object`'s scroll position.
AccessibilityScrollStatus ComputeScrollStatus(SemanticsObject* object) {
  const flutter::SemanticsNode& node = object.node;

  AccessibilityScrollStatus status;
  status.uid = object.uid;

  if (node.scrollChildren > 0) {
    // Skip off-screen cache extent rows, which the framework marks hidden.
    int64_t visible = 0;
    for (SemanticsObject* child in object.children) {
      if (!child.node.flags.isHidden) {
        ++visible;
      }
    }
    int64_t total = node.scrollChildren;
    int64_t first = std::clamp<int64_t>(node.scrollIndex + 1, 1, total);
    status.form = AccessibilityScrollStatus::Form::kRows;
    status.range_start = first;
    status.range_end = std::min(total, first + std::max<int64_t>(visible, 1) - 1);
    status.total_count = total;
    return status;
  }

  // Otherwise "page x of y", from the scroll extents.
  double position = node.scrollPosition;
  double extent_min = node.scrollExtentMin;
  double extent_max = node.scrollExtentMax;
  if (std::isnan(position) || !std::isfinite(extent_max)) {
    // No page count exists for an infinite or unknown extent.
    return status;
  }
  if (std::isnan(extent_min)) {
    extent_min = 0.0;
  }

  const bool horizontal = node.HasAction(flutter::SemanticsAction::kScrollLeft) ||
                          node.HasAction(flutter::SemanticsAction::kScrollRight);
  const double viewport_extent = horizontal ? node.rect.width() : node.rect.height();
  if (viewport_extent <= 0.0) {
    return status;
  }

  // A partial last screen counts as a page. The tolerance stops floating point
  // error in the extents from adding a page.
  constexpr double kPageTolerance = 1e-6;
  const double scroll_range = std::max(extent_max - extent_min, 0.0);
  int64_t total_pages = std::max<int64_t>(
      static_cast<int64_t>(
          std::ceil(((scroll_range + viewport_extent) / viewport_extent) - kPageTolerance)),
      1);

  // Map scroll progress onto the pages so the end is always the last page.
  int64_t current_page = 1;
  if (scroll_range > 0.0 && total_pages > 1) {
    const double progress = std::clamp((position - extent_min) / scroll_range, 0.0, 1.0);
    current_page = 1 + static_cast<int64_t>(std::round(progress * (total_pages - 1)));
  }
  status.form = AccessibilityScrollStatus::Form::kPage;
  status.range_start = std::clamp<int64_t>(current_page, 1, total_pages);
  status.total_count = total_pages;
  return status;
}

}  // namespace

NSString* AccessibilityScrollStatus::Format() const {
  switch (form) {
    case Form::kNone:
      return nil;
    case Form::kRows:
      return [NSString
          stringWithFormat:@"rows %lld to %lld of %lld", range_start, range_end, total_count];
    case Form::kPage:
      return [NSString stringWithFormat:@"page %lld of %lld", range_start, total_count];
  }
}

void AccessibilityBridge::UpdateSemantics(
    flutter::SemanticsNodeUpdates nodes,
    const flutter::CustomAccessibilityActionUpdates& actions) {
  BOOL layoutChanged = NO;
  // The object whose scroll position changed in this update, if any.
  SemanticsObject* scrolledObject = nil;
  BOOL needsAnnouncement = NO;
  for (const auto& entry : actions) {
    const flutter::CustomAccessibilityAction& action = entry.second;
    actions_[action.id] = action;
  }
  // The semantics cache is updated even while the owner view is not loaded. UIKit
  // accessibility notifications are only useful once there is a loaded view with
  // accessibility elements to inspect.
  BOOL shouldPostAccessibilityNotifications =
      view_controller_ && ViewIfLoaded() &&
      !ios_delegate_->IsFlutterViewControllerPresentingModalViewController(view_controller_);
  for (const auto& entry : nodes) {
    const flutter::SemanticsNode& node = entry.second;
    SemanticsObject* object = GetOrCreateObject(node.id, nodes);
    layoutChanged = layoutChanged || [object nodeWillCauseLayoutChange:&node];
    if ([object nodeWillCauseScroll:&node]) {
      scrolledObject = object;
    }
    needsAnnouncement = [object nodeShouldTriggerAnnouncement:&node];
    [object setSemanticsNode:&node];
    NSUInteger newChildCountInTraversalOrder = node.childrenInTraversalOrder.size();
    NSMutableArray* newChildren =
        [[NSMutableArray alloc] initWithCapacity:newChildCountInTraversalOrder];
    for (NSUInteger i = 0; i < newChildCountInTraversalOrder; ++i) {
      SemanticsObject* child = GetOrCreateObject(node.childrenInTraversalOrder[i], nodes);
      [newChildren addObject:child];
    }
    NSUInteger newChildCountInHitTestOrder = node.childrenInHitTestOrder.size();
    NSMutableArray* newChildrenInHitTestOrder =
        [[NSMutableArray alloc] initWithCapacity:newChildCountInHitTestOrder];
    for (NSUInteger i = 0; i < newChildCountInHitTestOrder; ++i) {
      SemanticsObject* child = GetOrCreateObject(node.childrenInHitTestOrder[i], nodes);
      [newChildrenInHitTestOrder addObject:child];
    }
    object.children = newChildren;
    object.childrenInHitTestOrder = newChildrenInHitTestOrder;
    if (!node.customAccessibilityActions.empty()) {
      NSMutableArray<FlutterCustomAccessibilityAction*>* accessibilityCustomActions =
          [[NSMutableArray alloc] init];
      for (int32_t action_id : node.customAccessibilityActions) {
        auto found = actions_.find(action_id);
        if (found == actions_.end()) {
          // The framework hasn't sent an action with this ID, so it has no label.
          continue;
        }
        const flutter::CustomAccessibilityAction& action = found->second;
        if (action.overrideId != -1) {
          // iOS does not support overriding standard actions, so we ignore any
          // custom actions that have an override id provided.
          continue;
        }
        NSString* label = @(action.label.data());
        SEL selector = @selector(onCustomAccessibilityAction:);
        FlutterCustomAccessibilityAction* customAction =
            [[FlutterCustomAccessibilityAction alloc] initWithName:label
                                                            target:object
                                                          selector:selector];
        customAction.uid = action_id;
        [accessibilityCustomActions addObject:customAction];
      }
      object.accessibilityCustomActions = accessibilityCustomActions;
    } else {
      // The node has no custom actions.
      // Remove any that a previous update set on the object.
      object.accessibilityCustomActions = nil;
    }

    if (needsAnnouncement && shouldPostAccessibilityNotifications) {
      // Try to be more polite - iOS 11+ supports
      // UIAccessibilitySpeechAttributeQueueAnnouncement which should avoid
      // interrupting system notifications or other elements.
      // Expectation: roughly match the behavior of polite announcements on
      // Android.
      NSString* announcement = [[NSString alloc] initWithUTF8String:object.node.label.c_str()];
      ios_delegate_->PostAccessibilityNotification(
          UIAccessibilityAnnouncementNotification,
          [[NSAttributedString alloc] initWithString:announcement
                                          attributes:@{
                                            UIAccessibilitySpeechAttributeQueueAnnouncement : @YES
                                          }]);
    }
  }

  SemanticsObject* root = objects_[@(kRootNodeId)];

  bool routeChanged = false;
  SemanticsObject* lastAdded = nil;

  if (root) {
    UpdateAccessibilityElementsForCurrentView();
    NSMutableArray<SemanticsObject*>* newRoutes = [[NSMutableArray alloc] init];
    [root collectRoutes:newRoutes];
    // Finds the last route that is not in the previous routes.
    for (SemanticsObject* route in newRoutes) {
      if (std::find(previous_routes_.begin(), previous_routes_.end(), [route uid]) ==
          previous_routes_.end()) {
        lastAdded = route;
      }
    }
    // If all the routes are in the previous route, get the last route.
    if (lastAdded == nil && [newRoutes count] > 0) {
      int index = [newRoutes count] - 1;
      lastAdded = [newRoutes objectAtIndex:index];
    }
    // There are two cases if lastAdded != nil
    // 1. lastAdded is not in previous routes. In this case,
    //    [lastAdded uid] != previous_route_id_
    // 2. All new routes are in previous routes and
    //    lastAdded = newRoutes.last.
    // In the first case, we need to announce new route. In the second case,
    // we need to announce if one list is shorter than the other.
    if (lastAdded != nil &&
        ([lastAdded uid] != previous_route_id_ || [newRoutes count] != previous_routes_.size())) {
      previous_route_id_ = [lastAdded uid];
      routeChanged = true;
    }
    previous_routes_.clear();
    for (SemanticsObject* route in newRoutes) {
      previous_routes_.push_back([route uid]);
    }
  } else {
    UIView* view = ViewIfLoaded();
    ClearAccessibilityElementsIfOwnedByBridge(view);
  }

  NSMutableArray<NSNumber*>* doomed_uids = [NSMutableArray arrayWithArray:objects_.allKeys];
  if (root) {
    VisitObjectsRecursivelyAndRemove(root, doomed_uids);
  }
  [objects_ removeObjectsForKeys:doomed_uids];

  for (SemanticsObject* object in objects_.allValues) {
    [object accessibilityBridgeDidFinishUpdate];
  }

  if (!shouldPostAccessibilityNotifications) {
    return;
  }

  layoutChanged = layoutChanged || [doomed_uids count] > 0;

  if (routeChanged) {
    NSString* routeName = [lastAdded routeName];
    ios_delegate_->PostAccessibilityNotification(UIAccessibilityScreenChangedNotification,
                                                 routeName);
  }

  if (scrolledObject) {
    // A scroll spans many frames, so only announce when the status changes.
    AccessibilityScrollStatus status = ComputeScrollStatus(scrolledObject);
    if (status != last_scroll_status_) {
      last_scroll_status_ = status;
      ios_delegate_->PostAccessibilityNotification(UIAccessibilityPageScrolledNotification,
                                                   status.Format());
    }
  }

  if (layoutChanged) {
    SemanticsObject* next = FindNextFocusableIfNecessary();
    SemanticsObject* lastFocused = [objects_ objectForKey:@(last_focused_semantics_object_id_)];
    // Only specify the focus item if the new focus is different, avoiding double focuses on the
    // same item. See: https://github.com/flutter/flutter/issues/104176. If there is a route
    // change, we always refocus.
    ios_delegate_->PostAccessibilityNotification(
        UIAccessibilityLayoutChangedNotification,
        (routeChanged || next != lastFocused) ? next.nativeAccessibility : NULL);
  }
}

void AccessibilityBridge::DispatchSemanticsAction(int32_t node_uid,
                                                  flutter::SemanticsAction action) {
  // Announce the result of every VoiceOver scroll, even if it's unchanged, as
  // native scroll views do.
  if (action == flutter::SemanticsAction::kScrollUp ||
      action == flutter::SemanticsAction::kScrollDown ||
      action == flutter::SemanticsAction::kScrollLeft ||
      action == flutter::SemanticsAction::kScrollRight) {
    last_scroll_status_ = {};
  }
  // TODO(team-ios): Remove implicit view assumption.
  // https://github.com/flutter/flutter/issues/142845
  platform_view_->DispatchSemanticsAction(kFlutterImplicitViewId, node_uid, action, {});
}

void AccessibilityBridge::DispatchSemanticsAction(int32_t node_uid,
                                                  flutter::SemanticsAction action,
                                                  fml::MallocMapping args) {
  // TODO(team-ios): Remove implicit view assumption.
  // https://github.com/flutter/flutter/issues/142845
  platform_view_->DispatchSemanticsAction(kFlutterImplicitViewId, node_uid, action,
                                          std::move(args));
}

static void ReplaceSemanticsObject(SemanticsObject* oldObject,
                                   SemanticsObject* newObject,
                                   NSMutableDictionary<NSNumber*, SemanticsObject*>* objects) {
  // `newObject` should represent the same id as `oldObject`.
  FML_DCHECK(oldObject.node.id == newObject.uid);
  NSNumber* nodeId = @(oldObject.node.id);
  SemanticsObject* parent = oldObject.parent;
  NSUInteger positionInChildlist = [parent.children indexOfObjectIdenticalTo:oldObject];
  oldObject.children = @[];
  oldObject.childrenInHitTestOrder = @[];
  [parent replaceChildAtIndex:positionInChildlist withChild:newObject];
  // Hit-test and traversal orders can differ, so match the old object by identity.
  [parent replaceChildInHitTestOrder:oldObject withChild:newObject];
  [objects removeObjectForKey:nodeId];
  objects[nodeId] = newObject;
}

static SemanticsObject* CreateObject(const flutter::SemanticsNode& node,
                                     const fml::WeakPtr<AccessibilityBridge>& weak_ptr) {
  if (node.flags.isTextField && !node.flags.isReadOnly) {
    // Text fields are backed by objects that implement UITextInput.
    return [[TextInputSemanticsObject alloc] initWithBridge:weak_ptr uid:node.id];
  } else if (!node.flags.isInMutuallyExclusiveGroup &&
             (node.flags.isToggled != flutter::SemanticsTristate::kNone ||
              node.flags.isChecked != flutter::SemanticsCheckState::kNone)) {
    return [[FlutterSwitchSemanticsObject alloc] initWithBridge:weak_ptr uid:node.id];
  } else if (node.flags.hasImplicitScrolling) {
    return [[FlutterScrollableSemanticsObject alloc] initWithBridge:weak_ptr uid:node.id];
  } else if (node.IsPlatformViewNode()) {
    FlutterPlatformViewsController* platformViewsController =
        weak_ptr->GetPlatformViewsController();
    FlutterTouchInterceptingView* touchInterceptingView =
        [platformViewsController flutterTouchInterceptingViewForId:node.platformViewId];
    return [[FlutterPlatformViewSemanticsContainer alloc] initWithBridge:weak_ptr
                                                                     uid:node.id
                                                            platformView:touchInterceptingView];
  } else {
    return [[FlutterSemanticsObject alloc] initWithBridge:weak_ptr uid:node.id];
  }
}

SemanticsObject* AccessibilityBridge::GetOrCreateObject(int32_t uid,
                                                        flutter::SemanticsNodeUpdates& updates) {
  SemanticsObject* object = objects_[@(uid)];
  if (!object) {
    auto newNodeEntry = updates.find(uid);
    if (newNodeEntry != updates.end()) {
      object = CreateObject(newNodeEntry->second, GetWeakPtr());
    } else {
      // The bridge hasn't received a node with this ID.
      // Use an empty node that will be updated in a future update.
      flutter::SemanticsNode node;
      node.id = uid;
      object = CreateObject(node, GetWeakPtr());
      [object setSemanticsNode:&node];
    }
    objects_[@(uid)] = object;
  } else {
    // Existing node case
    // Skip the type check for an object created or replaced earlier in this update. It was
    // created from this update, so it already has the right type. Until `UpdateSemantics`
    // applies the update, it has no node, so its node ID is still the default of 0.
    bool hasNode = object.node.id == uid;
    auto nodeEntry = updates.find(uid);
    if (hasNode && nodeEntry != updates.end()) {
      // There's an update for this node
      flutter::SemanticsNode node = nodeEntry->second;
      if (object.node.flags.isTextField != node.flags.isTextField ||
          object.node.flags.isReadOnly != node.flags.isReadOnly ||
          (object.node.flags.isChecked == flutter::SemanticsCheckState::kNone) !=
              (node.flags.isChecked == flutter::SemanticsCheckState::kNone) ||
          ((object.node.flags.isToggled == flutter::SemanticsTristate::kNone) !=
           (node.flags.isToggled == flutter::SemanticsTristate::kNone)) ||
          object.node.flags.hasImplicitScrolling != node.flags.hasImplicitScrolling

      ) {
        // The node changed its type. In this case, we cannot reuse the existing
        // SemanticsObject implementation. Instead, we replace it with a new
        // instance.
        SemanticsObject* newSemanticsObject = CreateObject(node, GetWeakPtr());
        ReplaceSemanticsObject(object, newSemanticsObject, objects_);
        object = newSemanticsObject;
      }
    }
  }
  return object;
}

void AccessibilityBridge::VisitObjectsRecursivelyAndRemove(SemanticsObject* object,
                                                           NSMutableArray<NSNumber*>* doomed_uids) {
  [doomed_uids removeObject:@(object.uid)];
  for (SemanticsObject* child in [object children])
    VisitObjectsRecursivelyAndRemove(child, doomed_uids);
}

SemanticsObject* AccessibilityBridge::FindNextFocusableIfNecessary() {
  // This property will be -1 if the focus is outside of the flutter
  // application. In this case, we should not refocus anything.
  if (last_focused_semantics_object_id_ == kSemanticObjectIdInvalid) {
    return nil;
  }

  // Tries to refocus the previous focused semantics object to avoid random jumps.
  return FindFirstFocusable(objects_[@(last_focused_semantics_object_id_)]);
}

SemanticsObject* AccessibilityBridge::FindFirstFocusable(SemanticsObject* parent) {
  SemanticsObject* currentObject = parent ?: objects_[@(kRootNodeId)];
  if (!currentObject) {
    return nil;
  }
  if (currentObject.isAccessibilityElement) {
    return currentObject;
  }

  for (SemanticsObject* child in [currentObject children]) {
    SemanticsObject* candidate = FindFirstFocusable(child);
    if (candidate) {
      return candidate;
    }
  }
  return nil;
}

void AccessibilityBridge::HandleEvent(NSDictionary<NSString*, id>* annotatedEvent) {
  NSString* type = annotatedEvent[@"type"];
  if ([type isEqualToString:@"announce"]) {
    NSString* message = annotatedEvent[@"data"][@"message"];
    ios_delegate_->PostAccessibilityNotification(UIAccessibilityAnnouncementNotification, message);
  }
  if ([type isEqualToString:@"focus"]) {
    SemanticsObject* node = objects_[annotatedEvent[@"nodeId"]];
    ios_delegate_->PostAccessibilityNotification(UIAccessibilityLayoutChangedNotification, node);
  }
}

fml::WeakPtr<AccessibilityBridge> AccessibilityBridge::GetWeakPtr() {
  return weak_factory_.GetWeakPtr();
}

bool AccessibilityBridge::AccessibilityElementsWereInstalledByBridge(NSArray* elements) const {
  if (elements.count != 1) {
    return false;
  }
  id element = elements.firstObject;
  SemanticsObject* semanticsObject = nil;
  if ([element isKindOfClass:[SemanticsObjectContainer class]]) {
    semanticsObject = ((SemanticsObjectContainer*)element).semanticsObject;
  } else if ([element isKindOfClass:[FlutterSemanticsScrollView class]]) {
    semanticsObject = ((FlutterSemanticsScrollView*)element).semanticsObject;
  }
  return semanticsObject && semanticsObject.bridge == this;
}

void AccessibilityBridge::ClearAccessibilityElementsIfOwnedByBridge(UIView* view) {
  if (!view) {
    return;
  }
  if (AccessibilityElementsWereInstalledByBridge(view.accessibilityElements)) {
    view.accessibilityElements = nil;
  }
}

void AccessibilityBridge::UpdateAccessibilityElementsForCurrentView() {
  UIView* view = ViewIfLoaded();
  if (!view) {
    return;
  }
  SemanticsObject* root = objects_[@(kRootNodeId)];
  if (!root) {
    view.accessibilityElements = nil;
    return;
  }
  id accessibilityContainer = [root accessibilityContainer];
  if (!accessibilityContainer) {
    view.accessibilityElements = nil;
    return;
  }
  view.accessibilityElements = @[ accessibilityContainer ];
}

void AccessibilityBridge::NotifySemanticsObjectsViewChanged() {
  for (SemanticsObject* object in objects_.allValues) {
    [object accessibilityBridgeDidChangeView];
  }
}

void AccessibilityBridge::clearState() {
  [objects_ removeAllObjects];
  previous_route_id_ = 0;
  previous_routes_.clear();
  last_scroll_status_ = {};
  view_controller_.viewIfLoaded.accessibilityElements = nil;
}

}  // namespace flutter
