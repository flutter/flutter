// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_SEMANTICSNODETESTBUILDER_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_SEMANTICSNODETESTBUILDER_H_

#include <initializer_list>
#include <string>
#include <utility>
#include <vector>

#include "flutter/lib/ui/semantics/semantics_node.h"

namespace flutter {
namespace testing {

/// Builds `flutter::SemanticsNode`s for tests.
///
/// Fields that are not set keep the default values of `flutter::SemanticsNode`.
///
/// Example:
///
///     flutter::SemanticsNode node =
///         SemanticsNodeBuilder(1)
///             .Label("Back")
///             .Flags({.isButton = true})
///             .Actions({flutter::SemanticsAction::kTap})
///             .Rect(0, 0, 100, 50)
///             .Build();
class SemanticsNodeBuilder {
 public:
  explicit SemanticsNodeBuilder(int32_t id) { node_.id = id; }

  SemanticsNodeBuilder& Label(std::string label) {
    node_.label = std::move(label);
    return *this;
  }

  /// Replaces all of the node's flags.
  ///
  /// Designated initializers must name the fields in the order that
  /// `flutter::SemanticsFlags` declares them.
  SemanticsNodeBuilder& Flags(SemanticsFlags flags) {
    node_.flags = flags;
    return *this;
  }

  /// Replaces all of the node's actions.
  SemanticsNodeBuilder& Actions(
      std::initializer_list<SemanticsAction> actions) {
    node_.actions = 0;
    for (SemanticsAction action : actions) {
      node_.actions |= static_cast<int32_t>(action);
    }
    return *this;
  }

  /// Sets the node's rect, in the node's local coordinates.
  SemanticsNodeBuilder& Rect(float x, float y, float width, float height) {
    node_.rect = SkRect::MakeXYWH(x, y, width, height);
    return *this;
  }

  SemanticsNodeBuilder& Transform(const SkM44& transform) {
    node_.transform = transform;
    return *this;
  }

  SemanticsNodeBuilder& ScrollPosition(double position) {
    node_.scrollPosition = position;
    return *this;
  }

  SemanticsNodeBuilder& ScrollExtentMax(double extent) {
    node_.scrollExtentMax = extent;
    return *this;
  }

  /// Sets the IDs of the node's children, in both traversal order and hit-test
  /// order.
  SemanticsNodeBuilder& Children(std::vector<int32_t> children) {
    node_.childrenInTraversalOrder = children;
    node_.childrenInHitTestOrder = std::move(children);
    return *this;
  }

  /// Sets the IDs of the node's children in hit-test order, for nodes whose
  /// hit-test order differs from the traversal order that `Children` sets.
  SemanticsNodeBuilder& HitTestChildren(std::vector<int32_t> children) {
    node_.childrenInHitTestOrder = std::move(children);
    return *this;
  }

  /// Sets the IDs of the node's custom accessibility actions.
  SemanticsNodeBuilder& CustomActions(std::vector<int32_t> action_ids) {
    node_.customAccessibilityActions = std::move(action_ids);
    return *this;
  }

  SemanticsNode Build() const { return node_; }

 private:
  SemanticsNode node_;
};

}  // namespace testing
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_SEMANTICSNODETESTBUILDER_H_
