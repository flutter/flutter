// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <atk/atk.h>

#include "flutter/shell/platform/linux/fl_accessible_node.h"
#include "flutter/shell/platform/linux/fl_accessible_text_field.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_view_accessible.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_value.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_view.h"

static constexpr int32_t kRootSemanticsNodeId = 0;

struct _FlViewAccessible {
  AtkPlug parent_instance;

  GWeakRef engine;

  FlutterViewId view_id;

  // Semantics nodes keyed by ID
  GHashTable* semantics_nodes_by_id;

  // Custom actions keyed by ID, as FlutterSemanticsCustomAction2.
  GHashTable* custom_actions_by_id;

  // Flag to track when root node is created.
  gboolean root_node_created;

  // GTK scaling factor associated with the latest semantics update.
  gint scale_factor;
};

static void fl_view_accessible_component_interface_init(
    AtkComponentIface* iface);

G_DEFINE_TYPE_WITH_CODE(
    FlViewAccessible,
    fl_view_accessible,
    ATK_TYPE_PLUG,
    G_IMPLEMENT_INTERFACE(ATK_TYPE_COMPONENT,
                          fl_view_accessible_component_interface_init))

// Enum copied from ATK 2.50, as the version we are building against doesn't
// have this.
typedef enum {
  FL_ATK_LIVE_NONE,
  FL_ATK_LIVE_POLITE,
  FL_ATK_LIVE_ASSERTIVE
} FlAtkLive;

static FlAccessibleNode* create_node(FlViewAccessible* self,
                                     FlutterSemanticsNode2* semantics) {
  g_autoptr(FlEngine) engine = FL_ENGINE(g_weak_ref_get(&self->engine));
  if (engine == nullptr) {
    return nullptr;
  }

  if (semantics->flags2->is_text_field) {
    return fl_accessible_text_field_new(engine, self->view_id, semantics->id);
  }

  return fl_accessible_node_new(engine, self->view_id, semantics->id);
}

// Returns TRUE if updating [node] with [semantics] should be announced, i.e.
// a live region such as a snackbar has appeared or changed.
static gboolean is_live_region_change(FlAccessibleNode* node,
                                      FlutterSemanticsNode2* semantics) {
  return semantics->flags2->is_live_region && semantics->label != nullptr &&
         semantics->label[0] != '\0' &&
         g_strcmp0(atk_object_get_name(ATK_OBJECT(node)), semantics->label) !=
             0;
}

static FlAccessibleNode* lookup_node(FlViewAccessible* self, int32_t id) {
  return FL_ACCESSIBLE_NODE(
      g_hash_table_lookup(self->semantics_nodes_by_id, GINT_TO_POINTER(id)));
}

// Gets the ATK node for the given id.
// If the node doesn't exist it will be created.
static FlAccessibleNode* get_node(FlViewAccessible* self,
                                  FlutterSemanticsNode2* semantics) {
  FlAccessibleNode* node = lookup_node(self, semantics->id);
  if (node != nullptr) {
    return node;
  }

  node = create_node(self, semantics);
  if (semantics->id == kRootSemanticsNodeId) {
    fl_accessible_node_set_parent(node, ATK_OBJECT(self), 0);
  }
  g_hash_table_insert(self->semantics_nodes_by_id,
                      GINT_TO_POINTER(semantics->id),
                      reinterpret_cast<gpointer>(node));

  // Update when root node is created.
  if (!self->root_node_created && semantics->id == kRootSemanticsNodeId) {
    g_signal_emit_by_name(self, "children-changed::add", 0, node, nullptr);
    self->root_node_created = true;
  }

  return node;
}

// Builds semantics once an assistive technology reads the view, for one that
// reads the tree without registering for events, so the AT-SPI registry does
// not show it. get_n_children is not used for this, as the ATK bridge calls it
// when it embeds the view whether or not an assistive technology is running.
static void enable_semantics(FlViewAccessible* self) {
  g_autoptr(FlEngine) engine = FL_ENGINE(g_weak_ref_get(&self->engine));
  if (engine != nullptr) {
    fl_engine_update_semantics_enabled(engine, TRUE);
  }
}

// Returns true if [node] currently has a child that is not in [children].
static gboolean has_removed_children(FlAccessibleNode* node,
                                     GPtrArray* children) {
  gint n_children = atk_object_get_n_accessible_children(ATK_OBJECT(node));
  for (gint i = 0; i < n_children; i++) {
    g_autoptr(AtkObject) child =
        atk_object_ref_accessible_child(ATK_OBJECT(node), i);
    if (!g_ptr_array_find(children, child, nullptr)) {
      return TRUE;
    }
  }
  return FALSE;
}

// Removes nodes that are no longer reachable from the root node.
static void remove_unreachable_nodes(FlViewAccessible* self) {
  FlAccessibleNode* root = lookup_node(self, kRootSemanticsNodeId);
  if (root == nullptr) {
    return;
  }

  g_autoptr(GHashTable) reachable = g_hash_table_new(g_direct_hash, nullptr);
  g_autoptr(GPtrArray) pending = g_ptr_array_new();
  g_hash_table_add(reachable, root);
  g_ptr_array_add(pending, root);
  while (pending->len > 0) {
    AtkObject* node =
        ATK_OBJECT(g_ptr_array_steal_index_fast(pending, pending->len - 1));
    gint n_children = atk_object_get_n_accessible_children(node);
    for (gint i = 0; i < n_children; i++) {
      g_autoptr(AtkObject) child = atk_object_ref_accessible_child(node, i);
      if (g_hash_table_add(reachable, child)) {
        g_ptr_array_add(pending, child);
      }
    }
  }

  g_hash_table_foreach_remove(
      self->semantics_nodes_by_id,
      [](gpointer key, gpointer value, gpointer user_data) -> gboolean {
        GHashTable* reachable = static_cast<GHashTable*>(user_data);
        if (g_hash_table_contains(reachable, value)) {
          return FALSE;
        }
        fl_accessible_node_set_defunct(FL_ACCESSIBLE_NODE(value));
        return TRUE;
      },
      reachable);
}

// Implements AtkObject::get_n_children
static gint fl_view_accessible_get_n_children(AtkObject* accessible) {
  FlViewAccessible* self = FL_VIEW_ACCESSIBLE(accessible);

  // AtkSocket and AtkPlug are designed for embedding accessibles from another
  // process. When the plug is embedded, at-spi2-atk replaces its AtkComponent
  // extents methods with blocking D-Bus calls to get the extents from the
  // socket, and then calls this method. As our socket is served on this thread
  // those calls can never be answered, and would block until they time out.
  // Restore our implementation, which gets the extents from the socket
  // directly.
  fl_view_accessible_component_interface_init(
      ATK_COMPONENT_GET_IFACE(accessible));

  FlAccessibleNode* node = lookup_node(self, 0);

  if (node == nullptr) {
    return 0;
  }

  return 1;
}

// Implements AtkObject::ref_child
static AtkObject* fl_view_accessible_ref_child(AtkObject* accessible, gint i) {
  FlViewAccessible* self = FL_VIEW_ACCESSIBLE(accessible);
  enable_semantics(self);
  FlAccessibleNode* node = lookup_node(self, 0);

  if (i != 0 || node == nullptr) {
    return nullptr;
  }

  return ATK_OBJECT(g_object_ref(node));
}

// Implements AtkObject::get_role
static AtkRole fl_view_accessible_get_role(AtkObject* accessible) {
  enable_semantics(FL_VIEW_ACCESSIBLE(accessible));
  return ATK_ROLE_PANEL;
}

// Implements AtkObject::ref_state_set
static AtkStateSet* fl_view_accessible_ref_state_set(AtkObject* accessible) {
  FlViewAccessible* self = FL_VIEW_ACCESSIBLE(accessible);
  enable_semantics(self);
  FlAccessibleNode* node = lookup_node(self, 0);
  return node != nullptr ? atk_object_ref_state_set(ATK_OBJECT(node)) : nullptr;
}

// Implements AtkComponent::get_extents
static void fl_view_accessible_get_extents(AtkComponent* component,
                                           gint* x,
                                           gint* y,
                                           gint* width,
                                           gint* height,
                                           AtkCoordType coord_type) {
  AtkObject* parent = atk_object_get_parent(ATK_OBJECT(component));
  if (parent == nullptr || !ATK_IS_COMPONENT(parent)) {
    *x = *y = *width = *height = -1;
    return;
  }

  atk_component_get_extents(ATK_COMPONENT(parent), x, y, width, height,
                            coord_type);
}

// Implements AtkComponent::get_position
static void fl_view_accessible_get_position(AtkComponent* component,
                                            gint* x,
                                            gint* y,
                                            AtkCoordType coord_type) {
  atk_component_get_extents(component, x, y, nullptr, nullptr, coord_type);
}

// Implements AtkComponent::get_size
static void fl_view_accessible_get_size(AtkComponent* component,
                                        gint* width,
                                        gint* height) {
  atk_component_get_extents(component, nullptr, nullptr, width, height,
                            ATK_XY_WINDOW);
}

static void fl_view_accessible_component_interface_init(
    AtkComponentIface* iface) {
  iface->get_extents = fl_view_accessible_get_extents;
  iface->get_position = fl_view_accessible_get_position;
  iface->get_size = fl_view_accessible_get_size;
}

static void custom_action_free(FlutterSemanticsCustomAction2* action) {
  g_free(const_cast<gchar*>(action->label));
  g_free(const_cast<gchar*>(action->hint));
  g_free(action);
}

static void fl_view_accessible_dispose(GObject* object) {
  FlViewAccessible* self = FL_VIEW_ACCESSIBLE(object);

  g_clear_pointer(&self->semantics_nodes_by_id, g_hash_table_unref);
  g_clear_pointer(&self->custom_actions_by_id, g_hash_table_unref);

  g_weak_ref_clear(&self->engine);

  G_OBJECT_CLASS(fl_view_accessible_parent_class)->dispose(object);
}

static void fl_view_accessible_class_init(FlViewAccessibleClass* klass) {
  ATK_OBJECT_CLASS(klass)->get_n_children = fl_view_accessible_get_n_children;
  ATK_OBJECT_CLASS(klass)->ref_child = fl_view_accessible_ref_child;
  ATK_OBJECT_CLASS(klass)->get_role = fl_view_accessible_get_role;
  ATK_OBJECT_CLASS(klass)->ref_state_set = fl_view_accessible_ref_state_set;

  G_OBJECT_CLASS(klass)->dispose = fl_view_accessible_dispose;
}

static void fl_view_accessible_init(FlViewAccessible* self) {
  self->semantics_nodes_by_id = g_hash_table_new_full(
      g_direct_hash, g_direct_equal, nullptr, g_object_unref);
  self->custom_actions_by_id = g_hash_table_new_full(
      g_direct_hash, g_direct_equal, nullptr,
      reinterpret_cast<GDestroyNotify>(custom_action_free));
  self->scale_factor = 1;
}

FlViewAccessible* fl_view_accessible_new(FlEngine* engine,
                                         FlutterViewId view_id) {
  FlViewAccessible* self =
      FL_VIEW_ACCESSIBLE(g_object_new(fl_view_accessible_get_type(), nullptr));
  g_weak_ref_init(&self->engine, engine);
  self->view_id = view_id;
  return self;
}

void fl_view_accessible_handle_update_semantics(
    FlViewAccessible* self,
    const FlutterSemanticsUpdate2* update,
    gint scale_factor) {
  g_return_if_fail(FL_IS_VIEW_ACCESSIBLE(self));
  g_return_if_fail(scale_factor > 0);

  self->scale_factor = scale_factor;

  g_autoptr(GHashTable) pending_children =
      g_hash_table_new_full(g_direct_hash, g_direct_equal, nullptr,
                            reinterpret_cast<GDestroyNotify>(fl_value_unref));
  g_autoptr(GHashTable) pending_hit_test_children =
      g_hash_table_new_full(g_direct_hash, g_direct_equal, nullptr,
                            reinterpret_cast<GDestroyNotify>(fl_value_unref));

  // Only new or changed custom actions are sent.
  for (size_t i = 0; i < update->custom_action_count; i++) {
    const FlutterSemanticsCustomAction2* action = update->custom_actions[i];
    FlutterSemanticsCustomAction2* copy =
        g_new0(FlutterSemanticsCustomAction2, 1);
    copy->struct_size = sizeof(FlutterSemanticsCustomAction2);
    copy->id = action->id;
    copy->override_action = action->override_action;
    copy->label = g_strdup(action->label != nullptr ? action->label : "");
    copy->hint = g_strdup(action->hint);
    g_hash_table_insert(self->custom_actions_by_id, GINT_TO_POINTER(copy->id),
                        copy);
  }

  for (size_t i = 0; i < update->node_count; i++) {
    FlutterSemanticsNode2* node = update->nodes[i];
    FlAccessibleNode* atk_node = get_node(self, node);

    if (is_live_region_change(atk_node, node)) {
      fl_view_accessible_send_announcement(self, node->label, FALSE);
    }

    fl_accessible_node_set_flags(atk_node, node->flags2);
    g_autofree const FlutterSemanticsCustomAction2** custom_actions =
        g_new0(const FlutterSemanticsCustomAction2*,
               node->custom_accessibility_actions_count);
    size_t custom_actions_length = 0;
    for (size_t j = 0; j < node->custom_accessibility_actions_count; j++) {
      const FlutterSemanticsCustomAction2* action =
          static_cast<const FlutterSemanticsCustomAction2*>(g_hash_table_lookup(
              self->custom_actions_by_id,
              GINT_TO_POINTER(node->custom_accessibility_actions[j])));
      if (action != nullptr) {
        custom_actions[custom_actions_length++] = action;
      }
    }
    fl_accessible_node_set_actions(atk_node, node->actions, custom_actions,
                                   custom_actions_length);
    // Icon buttons are often only described by their tooltip.
    gboolean has_label = node->label != nullptr && node->label[0] != '\0';
    gboolean has_hint = node->hint != nullptr && node->hint[0] != '\0';
    const gchar* name = has_label ? node->label : node->tooltip;
    fl_accessible_node_set_name(atk_node, name != nullptr ? name : "");
    const gchar* description = has_hint    ? node->hint
                               : has_label ? node->tooltip
                                           : nullptr;
    fl_accessible_node_set_description(
        atk_node, description != nullptr ? description : "");
    fl_accessible_node_set_extents(atk_node, node->rect.left, node->rect.top,
                                   node->rect.right - node->rect.left,
                                   node->rect.bottom - node->rect.top);
    fl_accessible_node_set_transform(atk_node, &node->transform);
    fl_accessible_node_set_value(atk_node, node->value);
    fl_accessible_node_set_text_selection(atk_node, node->text_selection_base,
                                          node->text_selection_extent);
    fl_accessible_node_set_text_direction(atk_node, node->text_direction);
    fl_accessible_node_set_heading_level(atk_node, node->heading_level);
    fl_accessible_node_set_identifier(atk_node, node->identifier);

    FlValue* children = fl_value_new_int32_list(
        node->children_in_traversal_order, node->child_count);
    g_hash_table_insert(pending_children, atk_node, children);
    FlValue* hit_test_children =
        fl_value_new_int32_list(node->children_in_hit_test_order != nullptr
                                    ? node->children_in_hit_test_order
                                    : node->children_in_traversal_order,
                                node->child_count);
    g_hash_table_insert(pending_hit_test_children, atk_node, hit_test_children);
  }

  struct UpdateChildrenData {
    FlViewAccessible* self;
    GHashTable* pending_hit_test_children;
    gboolean children_removed;
  } data = {self, pending_hit_test_children, FALSE};
  g_hash_table_foreach_remove(
      pending_children,
      [](gpointer key, gpointer value, gpointer user_data) -> gboolean {
        UpdateChildrenData* data = static_cast<UpdateChildrenData*>(user_data);
        FlViewAccessible* self = data->self;

        FlAccessibleNode* parent = FL_ACCESSIBLE_NODE(key);

        size_t child_count = fl_value_get_length(static_cast<FlValue*>(value));
        const int32_t* children_in_traversal_order =
            fl_value_get_int32_list(static_cast<FlValue*>(value));

        g_autoptr(GPtrArray) children = g_ptr_array_new();
        for (size_t i = 0; i < child_count; i++) {
          FlAccessibleNode* child =
              lookup_node(self, children_in_traversal_order[i]);
          if (child == nullptr) {
            continue;
          }
          fl_accessible_node_set_parent(child, ATK_OBJECT(parent),
                                        children->len);
          g_ptr_array_add(children, child);
        }
        if (has_removed_children(parent, children)) {
          data->children_removed = TRUE;
        }
        fl_accessible_node_set_children(parent, children);

        FlValue* hit_test_value = static_cast<FlValue*>(
            g_hash_table_lookup(data->pending_hit_test_children, parent));
        const int32_t* children_in_hit_test_order =
            fl_value_get_int32_list(hit_test_value);
        g_autoptr(GPtrArray) hit_test_children = g_ptr_array_new();
        for (size_t i = 0; i < child_count; i++) {
          FlAccessibleNode* child =
              lookup_node(self, children_in_hit_test_order[i]);
          if (child != nullptr) {
            g_ptr_array_add(hit_test_children, child);
          }
        }
        fl_accessible_node_set_children_in_hit_test_order(parent,
                                                          hit_test_children);

        return TRUE;
      },
      &data);

  if (data.children_removed) {
    remove_unreachable_nodes(self);
  }
}

gint fl_view_accessible_get_scale_factor(FlViewAccessible* self) {
  g_return_val_if_fail(FL_IS_VIEW_ACCESSIBLE(self), 1);
  return self->scale_factor;
}

void fl_view_accessible_send_announcement(FlViewAccessible* self,
                                          const char* message,
                                          gboolean assertive) {
  g_return_if_fail(FL_IS_VIEW_ACCESSIBLE(self));
  if (atk_get_major_version() == 2 && atk_get_minor_version() >= 50) {
    g_signal_emit_by_name(
        self, "notification", message,
        assertive ? FL_ATK_LIVE_ASSERTIVE : FL_ATK_LIVE_POLITE);
  } else if (atk_get_major_version() == 2 && atk_get_minor_version() >= 46) {
    g_signal_emit_by_name(self, "announcement", message);
  }
}
