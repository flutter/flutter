// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_accessible_node.h"

#include <algorithm>
#include <cmath>

#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_view_accessible.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_standard_message_codec.h"

// Maps Flutter semantics actions to ATK actions.
typedef struct {
  FlutterSemanticsAction action;
  const gchar* name;
} ActionData;
static ActionData action_mapping[] = {
    {kFlutterSemanticsActionTap, "Tap"},
    {kFlutterSemanticsActionLongPress, "LongPress"},
    {kFlutterSemanticsActionScrollLeft, "ScrollLeft"},
    {kFlutterSemanticsActionScrollRight, "ScrollRight"},
    {kFlutterSemanticsActionScrollUp, "ScrollUp"},
    {kFlutterSemanticsActionScrollDown, "ScrollDown"},
    {kFlutterSemanticsActionIncrease, "Increase"},
    {kFlutterSemanticsActionDecrease, "Decrease"},
    {kFlutterSemanticsActionShowOnScreen, "ShowOnScreen"},
    {kFlutterSemanticsActionMoveCursorForwardByCharacter,
     "MoveCursorForwardByCharacter"},
    {kFlutterSemanticsActionMoveCursorBackwardByCharacter,
     "MoveCursorBackwardByCharacter"},
    {kFlutterSemanticsActionCopy, "Copy"},
    {kFlutterSemanticsActionCut, "Cut"},
    {kFlutterSemanticsActionPaste, "Paste"},
    {kFlutterSemanticsActionDidGainAccessibilityFocus,
     "DidGainAccessibilityFocus"},
    {kFlutterSemanticsActionDidLoseAccessibilityFocus,
     "DidLoseAccessibilityFocus"},
    {kFlutterSemanticsActionDismiss, "Dismiss"},
    {kFlutterSemanticsActionMoveCursorForwardByWord, "MoveCursorForwardByWord"},
    {kFlutterSemanticsActionMoveCursorBackwardByWord,
     "MoveCursorBackwardByWord"},
    {kFlutterSemanticsActionFocus, "Focus"},
    {kFlutterSemanticsActionExpand, "Expand"},
    {kFlutterSemanticsActionCollapse, "Collapse"},
    {static_cast<FlutterSemanticsAction>(0), nullptr}};

// An action this node can perform.
typedef struct {
  // Flutter action to perform.
  FlutterSemanticsAction action;
  // ID of the custom action if action is kFlutterSemanticsActionCustomAction.
  int32_t custom_action_id;
  gchar* name;
  gchar* description;
} NodeAction;

static NodeAction* node_action_new(FlutterSemanticsAction action,
                                   int32_t custom_action_id,
                                   const gchar* name,
                                   const gchar* description) {
  NodeAction* self = g_new0(NodeAction, 1);
  self->action = action;
  self->custom_action_id = custom_action_id;
  self->name = g_strdup(name);
  self->description = g_strdup(description);
  return self;
}

static void node_action_free(gpointer data) {
  NodeAction* self = static_cast<NodeAction*>(data);
  g_free(self->name);
  g_free(self->description);
  g_free(self);
}

struct FlAccessibleNodePrivate {
  AtkObject parent_instance;

  // Weak reference to the engine this node is created for.
  GWeakRef engine;

  /// The unique identifier of the view to which this node belongs.
  FlutterViewId view_id;

  // Weak reference to the parent node of this one or %NULL.
  GWeakRef parent;

  int32_t node_id;
  gchar* name;
  gint index;
  gint x, y, width, height;
  FlutterTransformation transform;
  GPtrArray* actions;
  GPtrArray* children;
  GPtrArray* children_in_hit_test_order;
  FlutterSemanticsFlags flags;
  int32_t heading_level;
  gchar* identifier;
  gboolean defunct;
};

enum { PROP_0, PROP_ENGINE, PROP_VIEW_ID, PROP_ID, PROP_LAST };

#define FL_ACCESSIBLE_NODE_GET_PRIVATE(node)                          \
  ((FlAccessibleNodePrivate*)fl_accessible_node_get_instance_private( \
      FL_ACCESSIBLE_NODE(node)))

static void fl_accessible_node_component_interface_init(
    AtkComponentIface* iface);
static void fl_accessible_node_action_interface_init(AtkActionIface* iface);
static void fl_accessible_node_text_interface_init(AtkTextIface* iface);
static void fl_accessible_node_image_interface_init(AtkImageIface* iface);
static void fl_accessible_node_selection_interface_init(
    AtkSelectionIface* iface);

G_DEFINE_TYPE_WITH_CODE(
    FlAccessibleNode,
    fl_accessible_node,
    ATK_TYPE_OBJECT,
    G_ADD_PRIVATE(FlAccessibleNode) G_IMPLEMENT_INTERFACE(
        ATK_TYPE_COMPONENT,
        fl_accessible_node_component_interface_init)
        G_IMPLEMENT_INTERFACE(ATK_TYPE_ACTION,
                              fl_accessible_node_action_interface_init)
            G_IMPLEMENT_INTERFACE(ATK_TYPE_TEXT,
                                  fl_accessible_node_text_interface_init)
                G_IMPLEMENT_INTERFACE(ATK_TYPE_IMAGE,
                                      fl_accessible_node_image_interface_init)
                    G_IMPLEMENT_INTERFACE(
                        ATK_TYPE_SELECTION,
                        fl_accessible_node_selection_interface_init))

// Returns TRUE if [flags] indicate this element is checkable.
static gboolean is_checkable(FlutterSemanticsFlags flags) {
  return flags.is_checked != kFlutterCheckStateNone ||
         flags.is_toggled != kFlutterTristateNone;
}

// Returns TRUE if [flags] indicate this element is checked.
static gboolean is_checked(FlutterSemanticsFlags flags) {
  return flags.is_checked == kFlutterCheckStateTrue ||
         flags.is_toggled == kFlutterTristateTrue;
}

static gboolean is_indeterminate(FlutterSemanticsFlags flags) {
  return flags.is_checked == kFlutterCheckStateMixed;
}

// Returns TRUE if [flags] indicate this element is focusable.
static gboolean is_focusable(FlutterSemanticsFlags flags) {
  return flags.is_focused != kFlutterTristateNone;
}

// Returns TRUE if [flags] indicate this element is focused.
static gboolean is_focused(FlutterSemanticsFlags flags) {
  return flags.is_focused == kFlutterTristateTrue;
}

// Returns TRUE if [flags] indicate this element requires input.
static gboolean is_required(FlutterSemanticsFlags flags) {
  return flags.is_required == kFlutterTristateTrue;
}

// Returns TRUE if [flags] indicate this element is a multi-line text field.
static gboolean is_multi_line(FlutterSemanticsFlags flags) {
  return flags.is_text_field && flags.is_multiline;
}

// Returns TRUE if [flags] indicate this element is a single-line text field.
static gboolean is_single_line(FlutterSemanticsFlags flags) {
  return flags.is_text_field && !flags.is_multiline;
}

// Returns TRUE if [flags] indicate this element is selected.
static gboolean is_selected(FlutterSemanticsFlags flags) {
  return flags.is_selected == kFlutterTristateTrue;
}

// Returns TRUE if [flags] indicate this element can be selected.
static gboolean is_selectable(FlutterSemanticsFlags flags) {
  return flags.is_selected != kFlutterTristateNone;
}

// Returns TRUE if [flags] indicate this element is expandable.
static gboolean is_expandable(FlutterSemanticsFlags flags) {
  return flags.is_expanded != kFlutterTristateNone;
}

// Returns TRUE if [flags] indicate this element is expanded.
static gboolean is_expanded(FlutterSemanticsFlags flags) {
  return flags.is_expanded == kFlutterTristateTrue;
}

// Returns TRUE if [flags] indicate this element is enabled.
// Elements that don't declare an enabled state are treated as enabled.
static gboolean is_enabled(FlutterSemanticsFlags flags) {
  return flags.is_enabled != kFlutterTristateFalse;
}

// Returns TRUE if [action] is set in [actions].
static gboolean has_action(FlutterSemanticsAction actions,
                           FlutterSemanticsAction action) {
  return (actions & action) != 0;
}

// Gets the nth action.
static NodeAction* get_action(FlAccessibleNodePrivate* priv, gint index) {
  if (index < 0 || static_cast<guint>(index) >= priv->actions->len) {
    return nullptr;
  }
  return static_cast<NodeAction*>(g_ptr_array_index(priv->actions, index));
}

// Checks if [action] overrides a standard action rather than adding one.
static gboolean is_override(const FlutterSemanticsCustomAction2* action) {
  return action->override_action != static_cast<FlutterSemanticsAction>(-1);
}

// Checks if [object] is in [children].
static gboolean has_child(GPtrArray* children, AtkObject* object) {
  for (guint i = 0; i < children->len; i++) {
    if (g_ptr_array_index(children, i) == object) {
      return TRUE;
    }
  }

  return FALSE;
}

static void fl_accessible_node_set_property(GObject* object,
                                            guint prop_id,
                                            const GValue* value,
                                            GParamSpec* pspec) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(object);
  switch (prop_id) {
    case PROP_ENGINE:
      g_weak_ref_set(&priv->engine, g_value_get_object(value));
      break;
    case PROP_VIEW_ID:
      priv->view_id = g_value_get_int64(value);
      break;
    case PROP_ID:
      priv->node_id = g_value_get_int(value);
      break;
    default:
      G_OBJECT_WARN_INVALID_PROPERTY_ID(object, prop_id, pspec);
      break;
  }
}

static void fl_accessible_node_dispose(GObject* object) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(object);

  g_weak_ref_clear(&priv->engine);
  g_weak_ref_clear(&priv->parent);
  g_clear_pointer(&priv->name, g_free);
  g_clear_pointer(&priv->identifier, g_free);
  g_clear_pointer(&priv->actions, g_ptr_array_unref);
  g_clear_pointer(&priv->children, g_ptr_array_unref);
  g_clear_pointer(&priv->children_in_hit_test_order, g_ptr_array_unref);

  G_OBJECT_CLASS(fl_accessible_node_parent_class)->dispose(object);
}

// Gets the name of the route [self] scopes, from the first descendant that
// names it.
static const gchar* get_route_name(FlAccessibleNode* self) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  for (guint i = 0; i < priv->children->len; i++) {
    FlAccessibleNode* child =
        FL_ACCESSIBLE_NODE(g_ptr_array_index(priv->children, i));
    FlAccessibleNodePrivate* child_priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(child);
    // Nested routes are named separately.
    if (child_priv->flags.scopes_route) {
      continue;
    }
    if (child_priv->flags.names_route && child_priv->name != nullptr &&
        child_priv->name[0] != '\0') {
      return child_priv->name;
    }
    const gchar* name = get_route_name(child);
    if (name != nullptr) {
      return name;
    }
  }
  return nullptr;
}

// Implements AtkObject::get_name.
static const gchar* fl_accessible_node_get_name(AtkObject* accessible) {
  FlAccessibleNode* self = FL_ACCESSIBLE_NODE(accessible);
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  gboolean has_name = priv->name != nullptr && priv->name[0] != '\0';
  // Pages are named by a descendant, e.g. the title in the app bar.
  if (!has_name && priv->flags.scopes_route && !priv->flags.names_route &&
      priv->node_id != 0) {
    const gchar* route_name = get_route_name(self);
    if (route_name != nullptr) {
      return route_name;
    }
  }
  return priv->name;
}

// Implements AtkObject::get_parent.
static AtkObject* fl_accessible_node_get_parent(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  g_autoptr(AtkObject) parent = ATK_OBJECT(g_weak_ref_get(&priv->parent));
  return parent;
}

// Implements AtkObject::get_index_in_parent.
static gint fl_accessible_node_get_index_in_parent(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  return priv->index;
}

// Implements AtkObject::get_n_children.
static gint fl_accessible_node_get_n_children(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  return priv->children->len;
}

// Implements AtkObject::ref_child.
static AtkObject* fl_accessible_node_ref_child(AtkObject* accessible, gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);

  if (i < 0 || static_cast<guint>(i) >= priv->children->len) {
    return nullptr;
  }

  return ATK_OBJECT(g_object_ref(g_ptr_array_index(priv->children, i)));
}

// Implements AtkObject::get_role.
static AtkRole fl_accessible_node_get_role(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  if (priv->flags.is_button) {
    return ATK_ROLE_PUSH_BUTTON;
  }
  if (priv->flags.is_in_mutually_exclusive_group &&
      priv->flags.is_checked != kFlutterCheckStateNone) {
    return ATK_ROLE_RADIO_BUTTON;
  }
  if (priv->flags.is_checked != kFlutterCheckStateNone) {
    return ATK_ROLE_CHECK_BOX;
  }
  if (priv->flags.is_toggled != kFlutterTristateNone) {
    return ATK_ROLE_TOGGLE_BUTTON;
  }
  if (priv->flags.is_slider) {
    return ATK_ROLE_SLIDER;
  }
  if (priv->flags.is_text_field && priv->flags.is_obscured) {
    return ATK_ROLE_PASSWORD_TEXT;
  }
  if (priv->flags.is_text_field) {
    return ATK_ROLE_ENTRY;
  }
  if (priv->heading_level > 0) {
    return ATK_ROLE_HEADING;
  }
  if (priv->flags.is_header) {
    return ATK_ROLE_HEADER;
  }
  if (priv->flags.is_link) {
    return ATK_ROLE_LINK;
  }
  if (priv->flags.is_image) {
    return ATK_ROLE_IMAGE;
  }
  if (priv->flags.scopes_route && priv->flags.names_route) {
    return ATK_ROLE_DIALOG;
  }
  if (priv->flags.has_implicit_scrolling) {
    return ATK_ROLE_SCROLL_PANE;
  }
  // Nodes with only text, e.g. from a Text widget.
  if (priv->children->len == 0 && priv->name != nullptr &&
      priv->name[0] != '\0') {
    return ATK_ROLE_LABEL;
  }

  return ATK_ROLE_PANEL;
}

// Implements AtkObject::get_attributes.
static AtkAttributeSet* fl_accessible_node_get_attributes(
    AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  AtkAttributeSet* attributes = nullptr;

  if (priv->heading_level > 0) {
    AtkAttribute* level = g_new(AtkAttribute, 1);
    level->name = g_strdup("level");
    level->value = g_strdup_printf("%d", priv->heading_level);
    attributes = g_slist_prepend(attributes, level);
  }

  if (priv->flags.is_live_region) {
    AtkAttribute* live = g_new(AtkAttribute, 1);
    live->name = g_strdup("live");
    live->value = g_strdup("polite");
    attributes = g_slist_prepend(attributes, live);
    AtkAttribute* container_live = g_new(AtkAttribute, 1);
    container_live->name = g_strdup("container-live");
    container_live->value = g_strdup("polite");
    attributes = g_slist_prepend(attributes, container_live);
  }

  if (priv->identifier != nullptr && priv->identifier[0] != '\0') {
    AtkAttribute* id = g_new(AtkAttribute, 1);
    id->name = g_strdup("id");
    id->value = g_strdup(priv->identifier);
    attributes = g_slist_prepend(attributes, id);
  }

  return attributes;
}

// Implements AtkObject::ref_state_set.
static AtkStateSet* fl_accessible_node_ref_state_set(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);

  AtkStateSet* state_set = atk_state_set_new();

  if (priv->defunct) {
    atk_state_set_add_state(state_set, ATK_STATE_DEFUNCT);
    return state_set;
  }

  if (!priv->flags.is_obscured) {
    atk_state_set_add_state(state_set, ATK_STATE_SHOWING);
  }
  if (!priv->flags.is_hidden) {
    atk_state_set_add_state(state_set, ATK_STATE_VISIBLE);
  }
  if (is_checkable(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_CHECKABLE);
  }
  if (is_checked(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_CHECKED);
  }
  if (is_indeterminate(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_INDETERMINATE);
  }
  if (is_focusable(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_FOCUSABLE);
  }
  if (is_focused(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_FOCUSED);
  }
  if (is_selectable(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_SELECTABLE);
  }
  if (is_selected(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_SELECTED);
  }
  if (is_expandable(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_EXPANDABLE);
  }
  if (is_expanded(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_EXPANDED);
  }
  // Flutter only has one concept of enabled, so set both ATK states from it.
  // ATK_STATE_ENABLED: the element is not disabled ("grayed out").
  // ATK_STATE_SENSITIVE: the user can interact with the element.
  if (is_enabled(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_ENABLED);
    atk_state_set_add_state(state_set, ATK_STATE_SENSITIVE);
  }
  if (priv->flags.is_read_only) {
    atk_state_set_add_state(state_set, ATK_STATE_READ_ONLY);
  }
  if (priv->flags.is_text_field) {
    atk_state_set_add_state(state_set, ATK_STATE_EDITABLE);
  }
  if (is_required(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_REQUIRED);
  }
  if (is_multi_line(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_MULTI_LINE);
  }
  if (is_single_line(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_SINGLE_LINE);
  }

  return state_set;
}

// Applies 2D projective `transform` to the axis-aligned rectangle `[left, top,
// right, bottom]` and stores the resulting axis-aligned bounding box.
static void transform_rect(gdouble* left,
                           gdouble* top,
                           gdouble* right,
                           gdouble* bottom,
                           const FlutterTransformation& transform) {
  const gdouble xs[4] = {*left, *right, *left, *right};
  const gdouble ys[4] = {*top, *top, *bottom, *bottom};
  gdouble min_x = 0;
  gdouble min_y = 0;
  gdouble max_x = 0;
  gdouble max_y = 0;
  for (int i = 0; i < 4; i++) {
    const gdouble w =
        transform.pers0 * xs[i] + transform.pers1 * ys[i] + transform.pers2;
    const gdouble tx = (transform.scaleX * xs[i] + transform.skewX * ys[i] +
                        transform.transX) /
                       (w != 0 ? w : 1.0);
    const gdouble ty = (transform.skewY * xs[i] + transform.scaleY * ys[i] +
                        transform.transY) /
                       (w != 0 ? w : 1.0);
    if (i == 0) {
      min_x = max_x = tx;
      min_y = max_y = ty;
    } else {
      min_x = std::min(min_x, tx);
      min_y = std::min(min_y, ty);
      max_x = std::max(max_x, tx);
      max_y = std::max(max_y, ty);
    }
  }
  *left = min_x;
  *top = min_y;
  *right = max_x;
  *bottom = max_y;
}

static gint clamp_to_gint(gdouble value) {
  if (std::isnan(value)) {
    return 0;
  }
  const gdouble rounded = std::round(value);
  if (rounded <= static_cast<gdouble>(G_MININT)) {
    return G_MININT;
  }
  if (rounded >= static_cast<gdouble>(G_MAXINT)) {
    return G_MAXINT;
  }
  return static_cast<gint>(rounded);
}

static gint clamp_i64_to_gint(gint64 value) {
  if (value <= G_MININT) {
    return G_MININT;
  }
  if (value >= G_MAXINT) {
    return G_MAXINT;
  }
  return static_cast<gint>(value);
}

// Computes the axis-aligned bounding box of `node` relative to the root view's
// origin in GTK logical coordinates by transforming through ancestor
// `FlAccessibleNode` transforms and dividing by the owning `FlViewAccessible`'s
// scale factor. If `top_parent_out` is non-null and the walk stops at a
// non-`FlAccessibleNode` parent, transfers a reference to it into
// `*top_parent_out`.
static void get_view_extents(FlAccessibleNode* node,
                             gdouble* left_out,
                             gdouble* top_out,
                             gdouble* right_out,
                             gdouble* bottom_out,
                             AtkObject** top_parent_out) {
  if (top_parent_out != nullptr) {
    *top_parent_out = nullptr;
  }

  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(node);

  gdouble left = priv->x;
  gdouble top = priv->y;
  gdouble right = left + priv->width;
  gdouble bottom = top + priv->height;
  gint scale_factor = 1;

  // Walk up the ancestor chain applying each node's transform without adding
  // ancestors' rect origins, since Flutter child coordinates are relative to
  // the parent's (0, 0) origin.
  g_autoptr(AtkObject) current_ref = nullptr;
  FlAccessibleNode* current = node;
  while (current != nullptr) {
    FlAccessibleNodePrivate* current_priv =
        FL_ACCESSIBLE_NODE_GET_PRIVATE(current);
    transform_rect(&left, &top, &right, &bottom, current_priv->transform);

    g_autoptr(AtkObject) parent =
        ATK_OBJECT(g_weak_ref_get(&current_priv->parent));
    if (parent == nullptr) {
      break;
    }
    if (FL_IS_ACCESSIBLE_NODE(parent)) {
      g_clear_object(&current_ref);
      current_ref = static_cast<AtkObject*>(g_steal_pointer(&parent));
      current = FL_ACCESSIBLE_NODE(current_ref);
    } else {
      if (FL_IS_VIEW_ACCESSIBLE(parent)) {
        scale_factor =
            fl_view_accessible_get_scale_factor(FL_VIEW_ACCESSIBLE(parent));
      }
      if (top_parent_out != nullptr) {
        *top_parent_out = static_cast<AtkObject*>(g_steal_pointer(&parent));
      }
      break;
    }
  }

  // Flutter semantics coordinates in root space are in physical pixels, while
  // ATK/GTK reports extents in logical window coordinates.
  if (scale_factor > 1) {
    left /= scale_factor;
    top /= scale_factor;
    right /= scale_factor;
    bottom /= scale_factor;
  }

  *left_out = left;
  *top_out = top;
  *right_out = right;
  *bottom_out = bottom;
}

// Implements AtkComponent::get_extents.
static void fl_accessible_node_get_extents(AtkComponent* component,
                                           gint* x,
                                           gint* y,
                                           gint* width,
                                           gint* height,
                                           AtkCoordType coord_type) {
  FlAccessibleNode* self = FL_ACCESSIBLE_NODE(component);
  gdouble left = 0;
  gdouble top = 0;
  gdouble right = 0;
  gdouble bottom = 0;
  g_autoptr(AtkObject) top_parent = nullptr;
  get_view_extents(self, &left, &top, &right, &bottom,
                   coord_type == ATK_XY_PARENT ? nullptr : &top_parent);

  gint out_x = clamp_to_gint(left);
  gint out_y = clamp_to_gint(top);
  const gint out_width =
      clamp_i64_to_gint(static_cast<gint64>(clamp_to_gint(right)) - out_x);
  const gint out_height =
      clamp_i64_to_gint(static_cast<gint64>(clamp_to_gint(bottom)) - out_y);

  if (coord_type == ATK_XY_PARENT) {
    FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
    g_autoptr(AtkObject) parent = ATK_OBJECT(g_weak_ref_get(&priv->parent));
    if (parent != nullptr && FL_IS_ACCESSIBLE_NODE(parent)) {
      gdouble parent_left = 0;
      gdouble parent_top = 0;
      gdouble parent_right = 0;
      gdouble parent_bottom = 0;
      get_view_extents(FL_ACCESSIBLE_NODE(parent), &parent_left, &parent_top,
                       &parent_right, &parent_bottom, nullptr);
      out_x = clamp_i64_to_gint(static_cast<gint64>(out_x) -
                                clamp_to_gint(parent_left));
      out_y = clamp_i64_to_gint(static_cast<gint64>(out_y) -
                                clamp_to_gint(parent_top));
    }
  } else if (top_parent != nullptr && ATK_IS_COMPONENT(top_parent)) {
    gint parent_x = 0;
    gint parent_y = 0;
    gint parent_width = -1;
    gint parent_height = -1;
    atk_component_get_extents(ATK_COMPONENT(top_parent), &parent_x, &parent_y,
                              &parent_width, &parent_height, coord_type);
    if (parent_x == G_MININT || parent_y == G_MININT) {
      // GTK sets x/y to G_MININT when the widget is offscreen or not drawable.
      out_x = G_MININT;
      out_y = G_MININT;
    } else if (parent_width >= 0 && parent_height >= 0) {
      // ATK sets extents to -1 when they cannot be obtained (for example, an
      // unparented FlViewAccessible).
      out_x = clamp_i64_to_gint(static_cast<gint64>(out_x) + parent_x);
      out_y = clamp_i64_to_gint(static_cast<gint64>(out_y) + parent_y);
    }
  }

  if (x != nullptr) {
    *x = out_x;
  }
  if (y != nullptr) {
    *y = out_y;
  }
  if (width != nullptr) {
    *width = out_width;
  }
  if (height != nullptr) {
    *height = out_height;
  }
}

// Implements AtkComponent::ref_accessible_at_point.
static AtkObject* fl_accessible_node_ref_accessible_at_point(
    AtkComponent* component,
    gint x,
    gint y,
    AtkCoordType coord_type) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(component);

  // Check children in hit test order, so the topmost child is found when
  // children overlap.
  for (guint i = 0; i < priv->children_in_hit_test_order->len; i++) {
    AtkObject* child =
        ATK_OBJECT(g_ptr_array_index(priv->children_in_hit_test_order, i));
    if (atk_component_contains(ATK_COMPONENT(child), x, y, coord_type)) {
      return ATK_OBJECT(g_object_ref(child));
    }
  }

  return nullptr;
}

// Implements AtkComponent::get_layer.
static AtkLayer fl_accessible_node_get_layer(AtkComponent* component) {
  return ATK_LAYER_WIDGET;
}

// Implements AtkAction::do_action.
static gboolean fl_accessible_node_do_action(AtkAction* action, gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(action);

  g_autoptr(FlEngine) engine = FL_ENGINE(g_weak_ref_get(&priv->engine));
  if (engine == nullptr) {
    return FALSE;
  }

  NodeAction* data = get_action(priv, i);
  if (data == nullptr) {
    return FALSE;
  }

  g_autoptr(GBytes) message = nullptr;
  if (data->action == kFlutterSemanticsActionCustomAction) {
    g_autoptr(FlValue) id = fl_value_new_int(data->custom_action_id);
    g_autoptr(FlStandardMessageCodec) codec = fl_standard_message_codec_new();
    message =
        fl_message_codec_encode_message(FL_MESSAGE_CODEC(codec), id, nullptr);
  }
  fl_accessible_node_perform_action(FL_ACCESSIBLE_NODE(action), data->action,
                                    message);
  return TRUE;
}

// Implements AtkAction::get_n_actions.
static gint fl_accessible_node_get_n_actions(AtkAction* action) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(action);
  return priv->actions->len;
}

// Implements AtkAction::get_name.
static const gchar* fl_accessible_node_get_name(AtkAction* action, gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(action);

  NodeAction* data = get_action(priv, i);
  if (data == nullptr) {
    return nullptr;
  }

  return data->name;
}

// Implements AtkAction::get_description.
static const gchar* fl_accessible_node_get_description(AtkAction* action,
                                                       gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(action);

  NodeAction* data = get_action(priv, i);
  if (data == nullptr) {
    return nullptr;
  }

  return data->description;
}

// Implements FlAccessibleNode::set_name.
static void fl_accessible_node_set_name_impl(FlAccessibleNode* self,
                                             const gchar* name) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  if (g_strcmp0(priv->name, name) == 0) {
    return;
  }
  // Like ATK, don't notify when the name is first set.
  gboolean notify = priv->name != nullptr;
  g_free(priv->name);
  priv->name = g_strdup(name);
  if (notify) {
    g_object_notify(G_OBJECT(self), "accessible-name");
  }
}

// Implements FlAccessibleNode::set_extents.
static void fl_accessible_node_set_extents_impl(FlAccessibleNode* self,
                                                gint x,
                                                gint y,
                                                gint width,
                                                gint height) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  priv->x = x;
  priv->y = y;
  priv->width = width;
  priv->height = height;
}

// Implements FlAccessibleNode::set_transform.
static void fl_accessible_node_set_transform_impl(
    FlAccessibleNode* self,
    const FlutterTransformation* transform) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  priv->transform = *transform;
}

// Check two boolean flags are different, in a way that handles true values
// being different (e.g. 1 and 2).
static bool flag_changed(bool old_flag, bool new_flag) {
  return !old_flag != !new_flag;
}

// Implements FlAccessibleNode::set_flags.
static void fl_accessible_node_set_flags_impl(FlAccessibleNode* self,
                                              FlutterSemanticsFlags* flags) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);

  FlutterSemanticsFlags old_flags = priv->flags;
  priv->flags = *flags;

  if (flag_changed(old_flags.is_obscured, flags->is_obscured)) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_SHOWING,
                                   !flags->is_obscured);
  }
  if (flag_changed(old_flags.is_hidden, flags->is_hidden)) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_VISIBLE,
                                   !flags->is_hidden);
  }
  if (flag_changed(is_checkable(old_flags), is_checkable(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_CHECKABLE,
                                   is_checkable(priv->flags));
  }
  if (flag_changed(is_checked(old_flags), is_checked(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_CHECKED,
                                   is_checked(priv->flags));
  }
  if (flag_changed(is_indeterminate(old_flags),
                   is_indeterminate(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_INDETERMINATE,
                                   is_indeterminate(priv->flags));
  }
  if (flag_changed(is_focusable(old_flags), is_focusable(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_FOCUSABLE,
                                   is_focusable(priv->flags));
  }
  if (flag_changed(is_focused(old_flags), is_focused(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_FOCUSED,
                                   is_focused(priv->flags));
  }
  if (flag_changed(is_selectable(old_flags), is_selectable(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_SELECTABLE,
                                   is_selectable(priv->flags));
  }
  if (flag_changed(is_selected(old_flags), is_selected(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_SELECTED,
                                   is_selected(priv->flags));
    g_autoptr(AtkObject) parent = ATK_OBJECT(g_weak_ref_get(&priv->parent));
    if (parent != nullptr) {
      g_signal_emit_by_name(parent, "selection-changed");
    }
  }
  if (flag_changed(is_expandable(old_flags), is_expandable(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_EXPANDABLE,
                                   is_expandable(priv->flags));
  }
  if (flag_changed(is_expanded(old_flags), is_expanded(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_EXPANDED,
                                   is_expanded(priv->flags));
  }
  if (flag_changed(is_enabled(old_flags), is_enabled(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_SENSITIVE,
                                   is_enabled(priv->flags));
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_ENABLED,
                                   is_enabled(priv->flags));
  }
  if (flag_changed(old_flags.is_read_only, flags->is_read_only)) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_READ_ONLY,
                                   flags->is_read_only);
  }
  if (flag_changed(old_flags.is_text_field, flags->is_text_field)) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_EDITABLE,
                                   flags->is_text_field);
  }
  if (flag_changed(is_required(old_flags), is_required(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_REQUIRED,
                                   is_required(priv->flags));
  }
  if (flag_changed(is_multi_line(old_flags), is_multi_line(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_MULTI_LINE,
                                   is_multi_line(priv->flags));
  }
  if (flag_changed(is_single_line(old_flags), is_single_line(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_SINGLE_LINE,
                                   is_single_line(priv->flags));
  }
}

// Implements FlAccessibleNode::set_actions.
static void fl_accessible_node_set_actions_impl(
    FlAccessibleNode* self,
    FlutterSemanticsAction actions,
    const FlutterSemanticsCustomAction2* const* custom_actions,
    size_t custom_actions_length) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);

  // NOTE(robert-ancell): It appears that AtkAction doesn't have a method of
  // notifying that actions have changed, and even if it did an ATK client
  // might access the old IDs before checking for new ones. Keep an eye
  // out for a case where Flutter changes the actions on an item and see
  // if we can resolve this in another way.
  g_ptr_array_remove_range(priv->actions, 0, priv->actions->len);
  for (int i = 0; action_mapping[i].name != nullptr; i++) {
    if (!has_action(actions, action_mapping[i].action)) {
      continue;
    }

    // Overrides describe a standard action.
    const gchar* description = nullptr;
    for (size_t j = 0; j < custom_actions_length; j++) {
      if (is_override(custom_actions[j]) &&
          custom_actions[j]->override_action == action_mapping[i].action) {
        description = custom_actions[j]->hint;
      }
    }

    g_ptr_array_add(priv->actions,
                    node_action_new(action_mapping[i].action, 0,
                                    action_mapping[i].name, description));
  }

  for (size_t i = 0; i < custom_actions_length; i++) {
    if (is_override(custom_actions[i])) {
      continue;
    }

    const gchar* label =
        custom_actions[i]->label != nullptr ? custom_actions[i]->label : "";
    g_ptr_array_add(priv->actions,
                    node_action_new(kFlutterSemanticsActionCustomAction,
                                    custom_actions[i]->id, label, label));
  }
}

// Implements FlAccessibleNode::set_value.
static void fl_accessible_node_set_value_impl(FlAccessibleNode* self,
                                              const gchar* value) {}

// Implements FlAccessibleNode::set_text_selection.
static void fl_accessible_node_set_text_selection_impl(FlAccessibleNode* self,
                                                       gint base,
                                                       gint extent) {}

// Implements FlAccessibleNode::set_text_direction.
static void fl_accessible_node_set_text_direction_impl(
    FlAccessibleNode* self,
    FlutterTextDirection direction) {}

// Implements FlAccessibleNode::perform_action.
static void fl_accessible_node_perform_action_impl(
    FlAccessibleNode* self,
    FlutterSemanticsAction action,
    GBytes* data) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_autoptr(FlEngine) engine = FL_ENGINE(g_weak_ref_get(&priv->engine));
  if (engine == nullptr) {
    return;
  }
  fl_engine_dispatch_semantics_action(engine, priv->view_id, priv->node_id,
                                      action, data);
}

static void fl_accessible_node_class_init(FlAccessibleNodeClass* klass) {
  G_OBJECT_CLASS(klass)->set_property = fl_accessible_node_set_property;
  G_OBJECT_CLASS(klass)->dispose = fl_accessible_node_dispose;
  ATK_OBJECT_CLASS(klass)->get_name = fl_accessible_node_get_name;
  ATK_OBJECT_CLASS(klass)->get_parent = fl_accessible_node_get_parent;
  ATK_OBJECT_CLASS(klass)->get_index_in_parent =
      fl_accessible_node_get_index_in_parent;
  ATK_OBJECT_CLASS(klass)->get_n_children = fl_accessible_node_get_n_children;
  ATK_OBJECT_CLASS(klass)->ref_child = fl_accessible_node_ref_child;
  ATK_OBJECT_CLASS(klass)->get_role = fl_accessible_node_get_role;
  ATK_OBJECT_CLASS(klass)->ref_state_set = fl_accessible_node_ref_state_set;
  ATK_OBJECT_CLASS(klass)->get_attributes = fl_accessible_node_get_attributes;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_name = fl_accessible_node_set_name_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_extents =
      fl_accessible_node_set_extents_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_transform =
      fl_accessible_node_set_transform_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_flags =
      fl_accessible_node_set_flags_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_actions =
      fl_accessible_node_set_actions_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_value =
      fl_accessible_node_set_value_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_text_selection =
      fl_accessible_node_set_text_selection_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_text_direction =
      fl_accessible_node_set_text_direction_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->perform_action =
      fl_accessible_node_perform_action_impl;

  g_object_class_install_property(
      G_OBJECT_CLASS(klass), PROP_ENGINE,
      g_param_spec_object(
          "engine", "engine", "Flutter engine", fl_engine_get_type(),
          static_cast<GParamFlags>(G_PARAM_WRITABLE | G_PARAM_CONSTRUCT_ONLY |
                                   G_PARAM_STATIC_STRINGS)));
  g_object_class_install_property(
      G_OBJECT_CLASS(klass), PROP_VIEW_ID,
      g_param_spec_int64(
          "view-id", "view-id", "View ID that this node belongs to", 0,
          G_MAXINT64, 0,
          static_cast<GParamFlags>(G_PARAM_WRITABLE | G_PARAM_CONSTRUCT_ONLY)));
  g_object_class_install_property(
      G_OBJECT_CLASS(klass), PROP_ID,
      g_param_spec_int(
          "node-id", "node-id", "Accessibility node ID", 0, G_MAXINT, 0,
          static_cast<GParamFlags>(G_PARAM_WRITABLE | G_PARAM_CONSTRUCT_ONLY |
                                   G_PARAM_STATIC_STRINGS)));
}

// Performs [action] if this node supports it.
static gboolean perform_supported_action(FlAccessibleNode* self,
                                         FlutterSemanticsAction action) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  for (guint i = 0; i < priv->actions->len; i++) {
    ActionData* data =
        static_cast<ActionData*>(g_ptr_array_index(priv->actions, i));
    if (data->action == action) {
      fl_accessible_node_perform_action(self, action, nullptr);
      return TRUE;
    }
  }
  return FALSE;
}

// Implements AtkComponent::grab_focus.
static gboolean fl_accessible_node_grab_focus(AtkComponent* component) {
  return perform_supported_action(FL_ACCESSIBLE_NODE(component),
                                  kFlutterSemanticsActionFocus);
}

// Implements AtkComponent::scroll_to.
static gboolean fl_accessible_node_scroll_to(AtkComponent* component,
                                             AtkScrollType type) {
  // Flutter doesn't support positioning, so all types are the same.
  // Flutter handles this action even if the node doesn't advertise it, by
  // forwarding it to a scrollable ancestor.
  fl_accessible_node_perform_action(FL_ACCESSIBLE_NODE(component),
                                    kFlutterSemanticsActionShowOnScreen,
                                    nullptr);
  return TRUE;
}

// Implements AtkImage::get_image_description.
static const gchar* fl_accessible_node_get_image_description(AtkImage* image) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(image);
  return priv->name;
}

// Implements AtkImage::get_image_size.
static void fl_accessible_node_get_image_size(AtkImage* image,
                                              gint* width,
                                              gint* height) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(image);
  *width = priv->width;
  *height = priv->height;
}

// Implements AtkImage::get_image_position.
static void fl_accessible_node_get_image_position(AtkImage* image,
                                                  gint* x,
                                                  gint* y,
                                                  AtkCoordType coord_type) {
  atk_component_get_extents(ATK_COMPONENT(image), x, y, nullptr, nullptr,
                            coord_type);
}

static void fl_accessible_node_image_interface_init(AtkImageIface* iface) {
  iface->get_image_description = fl_accessible_node_get_image_description;
  iface->get_image_size = fl_accessible_node_get_image_size;
  iface->get_image_position = fl_accessible_node_get_image_position;
}

static void fl_accessible_node_component_interface_init(
    AtkComponentIface* iface) {
  iface->get_extents = fl_accessible_node_get_extents;
  iface->get_layer = fl_accessible_node_get_layer;
  iface->grab_focus = fl_accessible_node_grab_focus;
  iface->scroll_to = fl_accessible_node_scroll_to;
  iface->ref_accessible_at_point = fl_accessible_node_ref_accessible_at_point;
}

static void fl_accessible_node_action_interface_init(AtkActionIface* iface) {
  iface->do_action = fl_accessible_node_do_action;
  iface->get_n_actions = fl_accessible_node_get_n_actions;
  iface->get_description = fl_accessible_node_get_description;
  iface->get_name = fl_accessible_node_get_name;
}

// Returns the number of UTF-8 characters in this node's text content. A
// Flutter semantics node's text content is its accessibility name.
static gint fl_accessible_node_get_text_length(FlAccessibleNodePrivate* priv) {
  return priv->name != nullptr
             ? static_cast<gint>(g_utf8_strlen(priv->name, -1))
             : 0;
}

// Implements AtkText::get_character_count.
static gint fl_accessible_node_get_character_count(AtkText* text) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(text);
  return fl_accessible_node_get_text_length(priv);
}

// Implements AtkText::get_text.
static gchar* fl_accessible_node_get_text(AtkText* text,
                                          gint start_offset,
                                          gint end_offset) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(text);
  if (priv->name == nullptr) {
    return g_strdup("");
  }

  gint count = fl_accessible_node_get_text_length(priv);
  start_offset = CLAMP(start_offset, 0, count);
  if (end_offset < 0) {
    end_offset = count;
  }
  end_offset = CLAMP(end_offset, start_offset, count);

  return g_utf8_substring(priv->name, start_offset, end_offset);
}

// Implements AtkText::get_character_at_offset.
static gunichar fl_accessible_node_get_character_at_offset(AtkText* text,
                                                           gint offset) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(text);
  if (priv->name == nullptr || offset < 0 ||
      offset >= fl_accessible_node_get_text_length(priv)) {
    return 0;
  }

  return g_utf8_get_char(g_utf8_offset_to_pointer(priv->name, offset));
}

// Implements AtkText::get_caret_offset.
// Static text such as a heading has no caret.
static gint fl_accessible_node_get_caret_offset(AtkText* text) {
  (void)text;
  return -1;
}

// Implements AtkText::get_n_selections.
// Static text such as a heading cannot be selected, so report no selections.
static gint fl_accessible_node_get_n_selections(AtkText* text) {
  (void)text;
  return 0;
}

// Implements AtkText::get_selection.
static gchar* fl_accessible_node_get_selection(AtkText* text,
                                               gint selection_num,
                                               gint* start_offset,
                                               gint* end_offset) {
  (void)text;
  (void)selection_num;
  if (start_offset != nullptr) {
    *start_offset = 0;
  }
  if (end_offset != nullptr) {
    *end_offset = 0;
  }
  return nullptr;
}

// Implements AtkText::get_string_at_offset.
static gchar* fl_accessible_node_get_string_at_offset(
    AtkText* text,
    gint offset,
    AtkTextGranularity granularity,
    gint* start_offset,
    gint* end_offset) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(text);
  gint count = fl_accessible_node_get_text_length(priv);
  if (offset < 0 || offset >= count) {
    if (start_offset != nullptr) {
      *start_offset = 0;
    }
    if (end_offset != nullptr) {
      *end_offset = 0;
    }
    return nullptr;
  }

  switch (granularity) {
    case ATK_TEXT_GRANULARITY_CHAR:
      if (start_offset != nullptr) {
        *start_offset = offset;
      }
      if (end_offset != nullptr) {
        *end_offset = offset + 1;
      }
      return g_utf8_substring(priv->name, offset, offset + 1);
    case ATK_TEXT_GRANULARITY_WORD:
    case ATK_TEXT_GRANULARITY_SENTENCE:
    case ATK_TEXT_GRANULARITY_LINE:
    case ATK_TEXT_GRANULARITY_PARAGRAPH:
      if (start_offset != nullptr) {
        *start_offset = 0;
      }
      if (end_offset != nullptr) {
        *end_offset = count;
      }
      return g_strdup(priv->name != nullptr ? priv->name : "");
    default:
      return nullptr;
  }
}

// Implements AtkText::get_text_at_offset (deprecated, but still used by some
// ATK clients to read the text content of non-editable objects such as
// headings).
static gchar* fl_accessible_node_get_text_at_offset(
    AtkText* text,
    gint offset,
    AtkTextBoundary boundary_type,
    gint* start_offset,
    gint* end_offset) {
  switch (boundary_type) {
    case ATK_TEXT_BOUNDARY_CHAR:
      return fl_accessible_node_get_string_at_offset(
          text, offset, ATK_TEXT_GRANULARITY_CHAR, start_offset, end_offset);
    case ATK_TEXT_BOUNDARY_WORD_START:
    case ATK_TEXT_BOUNDARY_WORD_END:
      return fl_accessible_node_get_string_at_offset(
          text, offset, ATK_TEXT_GRANULARITY_WORD, start_offset, end_offset);
    case ATK_TEXT_BOUNDARY_SENTENCE_START:
    case ATK_TEXT_BOUNDARY_SENTENCE_END:
      return fl_accessible_node_get_string_at_offset(
          text, offset, ATK_TEXT_GRANULARITY_SENTENCE, start_offset,
          end_offset);
    case ATK_TEXT_BOUNDARY_LINE_START:
    case ATK_TEXT_BOUNDARY_LINE_END:
      return fl_accessible_node_get_string_at_offset(
          text, offset, ATK_TEXT_GRANULARITY_LINE, start_offset, end_offset);
    default:
      return nullptr;
  }
}

static void fl_accessible_node_text_interface_init(AtkTextIface* iface) {
  iface->get_character_count = fl_accessible_node_get_character_count;
  iface->get_text = fl_accessible_node_get_text;
  iface->get_character_at_offset = fl_accessible_node_get_character_at_offset;
  iface->get_caret_offset = fl_accessible_node_get_caret_offset;
  iface->get_n_selections = fl_accessible_node_get_n_selections;
  iface->get_selection = fl_accessible_node_get_selection;
  iface->get_text_at_offset = fl_accessible_node_get_text_at_offset;
  iface->get_string_at_offset = fl_accessible_node_get_string_at_offset;
}

// Gets the flags of the nth child.
static FlutterSemanticsFlags* get_child_flags(FlAccessibleNodePrivate* priv,
                                              gint i) {
  if (i < 0 || static_cast<guint>(i) >= priv->children->len) {
    return nullptr;
  }
  gpointer child = g_ptr_array_index(priv->children, i);
  if (!FL_IS_ACCESSIBLE_NODE(child)) {
    return nullptr;
  }
  return &FL_ACCESSIBLE_NODE_GET_PRIVATE(child)->flags;
}

// Gets the index of the nth selected child, or -1.
static gint get_selected_child_index(FlAccessibleNodePrivate* priv, gint n) {
  if (n < 0) {
    return -1;
  }
  for (guint i = 0; i < priv->children->len; i++) {
    FlutterSemanticsFlags* flags = get_child_flags(priv, i);
    if (flags != nullptr && is_selected(*flags)) {
      if (n == 0) {
        return i;
      }
      n--;
    }
  }
  return -1;
}

// Implements AtkSelection::add_selection.
static gboolean fl_accessible_node_add_selection(AtkSelection* selection,
                                                 gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(selection);
  FlutterSemanticsFlags* flags = get_child_flags(priv, i);
  if (flags == nullptr || !is_selectable(*flags)) {
    return FALSE;
  }
  if (is_selected(*flags)) {
    return TRUE;
  }
  // Selectable items, e.g. tabs and chips, are selected by tapping them.
  fl_accessible_node_perform_action(
      FL_ACCESSIBLE_NODE(g_ptr_array_index(priv->children, i)),
      kFlutterSemanticsActionTap, nullptr);
  return TRUE;
}

// Implements AtkSelection::ref_selection.
static AtkObject* fl_accessible_node_ref_selection(AtkSelection* selection,
                                                   gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(selection);
  gint index = get_selected_child_index(priv, i);
  if (index < 0) {
    return nullptr;
  }
  return ATK_OBJECT(g_object_ref(g_ptr_array_index(priv->children, index)));
}

// Implements AtkSelection::get_selection_count.
static gint fl_accessible_node_get_selection_count(AtkSelection* selection) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(selection);
  gint count = 0;
  for (guint i = 0; i < priv->children->len; i++) {
    FlutterSemanticsFlags* flags = get_child_flags(priv, i);
    if (flags != nullptr && is_selected(*flags)) {
      count++;
    }
  }
  return count;
}

// Implements AtkSelection::is_child_selected.
static gboolean fl_accessible_node_is_child_selected(AtkSelection* selection,
                                                     gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(selection);
  FlutterSemanticsFlags* flags = get_child_flags(priv, i);
  return flags != nullptr && is_selected(*flags);
}

static void fl_accessible_node_selection_interface_init(
    AtkSelectionIface* iface) {
  iface->add_selection = fl_accessible_node_add_selection;
  iface->ref_selection = fl_accessible_node_ref_selection;
  iface->get_selection_count = fl_accessible_node_get_selection_count;
  iface->is_child_selected = fl_accessible_node_is_child_selected;
}

static void fl_accessible_node_init(FlAccessibleNode* self) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_weak_ref_init(&priv->engine, nullptr);
  g_weak_ref_init(&priv->parent, nullptr);
  priv->transform = {1, 0, 0, 0, 1, 0, 0, 0, 1};
  priv->actions = g_ptr_array_new_with_free_func(node_action_free);
  priv->children = g_ptr_array_new_with_free_func(g_object_unref);
  priv->children_in_hit_test_order =
      g_ptr_array_new_with_free_func(g_object_unref);
}

FlAccessibleNode* fl_accessible_node_new(FlEngine* engine,
                                         FlutterViewId view_id,
                                         int32_t node_id) {
  FlAccessibleNode* self = FL_ACCESSIBLE_NODE(
      g_object_new(fl_accessible_node_get_type(), "engine", engine, "view-id",
                   view_id, "node-id", node_id, nullptr));
  return self;
}

void fl_accessible_node_set_parent(FlAccessibleNode* self,
                                   AtkObject* parent,
                                   gint index) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_weak_ref_set(&priv->parent, parent);
  priv->index = index;
}

void fl_accessible_node_set_children_in_hit_test_order(FlAccessibleNode* self,
                                                       GPtrArray* children) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);

  g_ptr_array_set_size(priv->children_in_hit_test_order, 0);
  for (guint i = 0; i < children->len; i++) {
    g_ptr_array_add(priv->children_in_hit_test_order,
                    g_object_ref(g_ptr_array_index(children, i)));
  }
}

void fl_accessible_node_set_children(FlAccessibleNode* self,
                                     GPtrArray* children) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);

  // Remove nodes that are no longer required.
  for (guint i = 0; i < priv->children->len;) {
    AtkObject* object = ATK_OBJECT(g_ptr_array_index(priv->children, i));
    if (has_child(children, object)) {
      i++;
    } else {
      g_signal_emit_by_name(self, "children-changed::remove", i, object,
                            nullptr);
      g_ptr_array_remove_index(priv->children, i);
    }
  }

  // Add new nodes and move existing nodes so the order matches.
  for (guint i = 0; i < children->len; i++) {
    AtkObject* object = ATK_OBJECT(g_ptr_array_index(children, i));
    if (i < priv->children->len &&
        g_ptr_array_index(priv->children, i) == object) {
      continue;
    }

    g_object_ref(object);
    guint old_index;
    if (g_ptr_array_find(priv->children, object, &old_index)) {
      g_signal_emit_by_name(self, "children-changed::remove", old_index, object,
                            nullptr);
      g_ptr_array_remove_index(priv->children, old_index);
    }
    g_ptr_array_insert(priv->children, i, object);
    g_signal_emit_by_name(self, "children-changed::add", i, object, nullptr);
  }
}

void fl_accessible_node_set_name(FlAccessibleNode* self, const gchar* name) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_name(self, name);
}

void fl_accessible_node_set_extents(FlAccessibleNode* self,
                                    gint x,
                                    gint y,
                                    gint width,
                                    gint height) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_extents(self, x, y, width,
                                                         height);
}

void fl_accessible_node_set_transform(FlAccessibleNode* self,
                                      const FlutterTransformation* transform) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));
  g_return_if_fail(transform != nullptr);

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_transform(self, transform);
}

void fl_accessible_node_set_flags(FlAccessibleNode* self,
                                  FlutterSemanticsFlags* flags) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_flags(self, flags);
}

void fl_accessible_node_set_actions(
    FlAccessibleNode* self,
    FlutterSemanticsAction actions,
    const FlutterSemanticsCustomAction2* const* custom_actions,
    size_t custom_actions_length) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_actions(
      self, actions, custom_actions, custom_actions_length);
}

void fl_accessible_node_set_value(FlAccessibleNode* self, const gchar* value) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_value(self, value);
}

void fl_accessible_node_set_text_selection(FlAccessibleNode* self,
                                           gint base,
                                           gint extent) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_text_selection(self, base,
                                                                extent);
}

void fl_accessible_node_set_text_direction(FlAccessibleNode* self,
                                           FlutterTextDirection direction) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_text_direction(self,
                                                                direction);
}

void fl_accessible_node_set_heading_level(FlAccessibleNode* self,
                                          int32_t heading_level) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  priv->heading_level = heading_level;
}

void fl_accessible_node_set_identifier(FlAccessibleNode* self,
                                       const gchar* identifier) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_free(priv->identifier);
  priv->identifier = g_strdup(identifier);
}

void fl_accessible_node_set_defunct(FlAccessibleNode* self) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  if (priv->defunct) {
    return;
  }
  priv->defunct = TRUE;
  atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_DEFUNCT, TRUE);
}

void fl_accessible_node_perform_action(FlAccessibleNode* self,
                                       FlutterSemanticsAction action,
                                       GBytes* data) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->perform_action(self, action, data);
}
