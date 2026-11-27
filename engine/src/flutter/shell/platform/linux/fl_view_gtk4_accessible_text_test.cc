// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility_test.h"

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility.h"

#include <cstring>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_gtk4_runtime_api.h"
#include "flutter/shell/platform/linux/fl_view_private.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_standard_message_codec.h"
#include "flutter/testing/testing.h"

#include "gtest/gtest.h"

namespace {

TEST_F(FlViewGtk4AccessibilityTest, TextSelectionUsesCharacterOffsets) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing() ||
      !fl_gtk_runtime_supports_native_accessibility_text()) {
    GTEST_SKIP() << "Native accessible text requires GTK 4.14+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  flags.is_text_field = true;
  FlutterSemanticsNode2 root = {};
  // A, an emoji (two UTF-16 code units), e, and a combining acute accent.
  root.value =
      "A\xF0\x9F\x98\x80"
      "e\xCC\x81";
  root.flags2 = &flags;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;

  struct SelectionCase {
    gint base;
    gint extent;
    guint caret;
    gsize start;
    gsize length;
  };
  const SelectionCase cases[] = {
      {1, 3, 2, 1, 1}, {3, 1, 1, 1, 1},   {3, 3, 2, 0, 0},   {0, 5, 4, 0, 4},
      {4, 5, 4, 3, 1}, {-1, -1, 0, 0, 0}, {0, 100, 4, 0, 4}, {2, 3, 2, 1, 1},
  };
  for (const SelectionCase& selection : cases) {
    SCOPED_TRACE(testing::Message()
                 << selection.base << ":" << selection.extent);
    root.text_selection_base = selection.base;
    root.text_selection_extent = selection.extent;
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    auto* iface = static_cast<FlGtkAccessibleTextInterface4_14*>(
        g_type_interface_peek(G_OBJECT_GET_CLASS(native),
                              fl_gtk_runtime_accessible_text_get_type()));
    ASSERT_NE(iface, nullptr);
    EXPECT_EQ(iface->get_caret_position(native), selection.caret);
    gsize n_ranges = 0;
    FlGtkAccessibleTextRange4_14* ranges = nullptr;
    EXPECT_EQ(iface->get_selection(native, &n_ranges, &ranges),
              selection.length != 0);
    g_autofree FlGtkAccessibleTextRange4_14* owned_ranges = ranges;
    if (selection.length != 0) {
      ASSERT_EQ(n_ranges, 1u);
      ASSERT_NE(ranges, nullptr);
      EXPECT_EQ(ranges[0].start, selection.start);
      EXPECT_EQ(ranges[0].length, selection.length);
      g_autoptr(GBytes) contents = iface->get_contents(
          native, ranges[0].start, ranges[0].start + ranges[0].length);
      g_autofree gchar* expected = g_utf8_substring(
          root.value, selection.start, selection.start + selection.length);
      EXPECT_EQ(g_bytes_get_size(contents), strlen(expected));
      EXPECT_EQ(memcmp(g_bytes_get_data(contents, nullptr), expected,
                       strlen(expected)),
                0);
    }
  }
}

TEST_F(FlViewGtk4AccessibilityTest, CharacterQueriesRespectTextEnd) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing() ||
      !fl_gtk_runtime_supports_native_accessibility_text()) {
    GTEST_SKIP() << "Native accessible text requires GTK 4.14+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  flags.is_text_field = true;
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;

  const gchar* texts[] = {"",
                          "A\xF0\x9F\x98\x80"
                          "e\xCC\x81"};
  for (const gchar* text : texts) {
    root.value = text;
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    auto* iface = static_cast<FlGtkAccessibleTextInterface4_14*>(
        g_type_interface_peek(G_OBJECT_GET_CLASS(native),
                              fl_gtk_runtime_accessible_text_get_type()));
    ASSERT_NE(iface, nullptr);
    const guint length = g_utf8_strlen(text, -1);
    for (guint offset = 0; offset <= length + 1; offset++) {
      SCOPED_TRACE(testing::Message() << text << ":" << offset);
      guint start = G_MAXUINT;
      guint end = G_MAXUINT;
      g_autoptr(GBytes) contents = iface->get_contents_at(
          native, offset, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_CHARACTER, &start,
          &end);
      ASSERT_NE(contents, nullptr);
      EXPECT_EQ(start, MIN(offset, length));
      EXPECT_EQ(end, MIN(offset + 1, length));
      g_autofree gchar* actual = g_strndup(
          static_cast<const gchar*>(g_bytes_get_data(contents, nullptr)),
          g_bytes_get_size(contents));
      g_autofree gchar* expected =
          g_utf8_substring(text, MIN(offset, length), MIN(offset + 1, length));
      EXPECT_STREQ(actual, expected);
    }
    g_autoptr(GBytes) terminal = iface->get_contents_at(
        native, G_MAXUINT, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_CHARACTER,
        nullptr, nullptr);
    ASSERT_NE(terminal, nullptr);
    EXPECT_EQ(*static_cast<const gchar*>(g_bytes_get_data(terminal, nullptr)),
              '\0');
  }
}

TEST_F(FlViewGtk4AccessibilityTest, TextQueriesUseLinguisticBoundaries) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing() ||
      !fl_gtk_runtime_supports_native_accessibility_text()) {
    GTEST_SKIP() << "Native accessible text requires GTK 4.14+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  flags.is_text_field = true;
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;

  struct BoundaryCase {
    const gchar* text;
    guint offset;
    FlGtkAccessibleTextGranularity4_14 granularity;
    guint start;
    guint end;
    const gchar* expected;
  };
  const BoundaryCase cases[] = {
      {"Hello world. Next sentence!", 7,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD, 6, 13, "world. "},
      {"Hello world. Next sentence!", 5,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD, 0, 6, "Hello "},
      {"Hello world. Next sentence!", 6,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD, 6, 13, "world. "},
      {"Hello world. Next sentence!", 12,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD, 6, 13, "world. "},
      {"Hello world. Next sentence!", 15,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_SENTENCE, 13, 27, "Next sentence!"},
      {"Hello world. Next sentence!", 2,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_SENTENCE, 0, 13, "Hello world. "},
      {"Hello world. Next sentence!", 12,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_SENTENCE, 0, 13, "Hello world. "},
      {"Hello world. Next sentence!", 13,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_SENTENCE, 13, 27, "Next sentence!"},
      {"caf\xC3\xA9 noir", 6, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD, 5, 9,
       "noir"},
      {"e\xCC\x81lan noir", 1, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD, 0, 6,
       "e\xCC\x81lan "},
      {"", 0, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_WORD, 0, 0, ""},
      {"", G_MAXUINT, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_SENTENCE, 0, 0, ""},
      {"one\ntwo", 0, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 0, 4,
       "one\n"},
      {"one\ntwo", 3, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 0, 4,
       "one\n"},
      {"one\ntwo", 4, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 4, 7,
       "two"},
      {"one\ntwo", G_MAXUINT, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 4,
       7, "two"},
      {"one\r\ntwo", 4, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 0, 5,
       "one\r\n"},
      {"one\r\ntwo", 5, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 5, 8,
       "two"},
      {"one\rtwo", 4, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 4, 7,
       "two"},
      {"caf\xC3\xA9\xE2\x80\xA9next", 4,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 0, 5,
       "caf\xC3\xA9\xE2\x80\xA9"},
      {"caf\xC3\xA9\xE2\x80\xA9next", 5,
       FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 5, 9, "next"},
      {"one\n\ntwo", 4, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 4, 5,
       "\n"},
      {"one\n", 4, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 4, 4, ""},
      {"", 0, FL_GTK_ACCESSIBLE_TEXT_GRANULARITY_PARAGRAPH, 0, 0, ""},
  };
  for (const BoundaryCase& test : cases) {
    SCOPED_TRACE(testing::Message() << test.text << ":" << test.offset);
    root.value = test.text;
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    auto* iface = static_cast<FlGtkAccessibleTextInterface4_14*>(
        g_type_interface_peek(G_OBJECT_GET_CLASS(native),
                              fl_gtk_runtime_accessible_text_get_type()));
    ASSERT_NE(iface, nullptr);
    guint start = G_MAXUINT;
    guint end = G_MAXUINT;
    g_autoptr(GBytes) contents = iface->get_contents_at(
        native, test.offset, test.granularity, &start, &end);
    ASSERT_NE(contents, nullptr);
    EXPECT_EQ(start, test.start);
    EXPECT_EQ(end, test.end);
    g_autofree gchar* actual = g_strndup(
        static_cast<const gchar*>(g_bytes_get_data(contents, nullptr)),
        g_bytes_get_size(contents));
    EXPECT_STREQ(actual, test.expected);
  }
}

TEST_F(FlViewGtk4AccessibilityTest, CursorActionsEncodeCollapsedSelection) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing() ||
      !fl_gtk_runtime_supports_native_accessibility_text()) {
    GTEST_SKIP() << "Native accessible text requires GTK 4.14+";
  }
  g_autoptr(FlView) primary = fl_view_new(project);
  g_object_ref_sink(primary);
  FlEngine* engine = fl_view_get_engine(primary);
  StartEngine(engine);
  g_autoptr(FlView) view = fl_view_new_for_engine(engine);
  g_object_ref_sink(view);
  ASSERT_NE(fl_view_get_id(view), 0);
  const struct {
    const char* name;
    FlutterSemanticsAction action;
  } actions[] = {
      {"flutter.move-cursor-forward-by-character",
       kFlutterSemanticsActionMoveCursorForwardByCharacter},
      {"flutter.move-cursor-backward-by-character",
       kFlutterSemanticsActionMoveCursorBackwardByCharacter},
      {"flutter.move-cursor-forward-by-word",
       kFlutterSemanticsActionMoveCursorForwardByWord},
      {"flutter.move-cursor-backward-by-word",
       kFlutterSemanticsActionMoveCursorBackwardByWord},
  };
  size_t calls = 0;
  FlutterSemanticsAction expected = actions[0].action;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&](auto, const FlutterSendSemanticsActionInfo* info) {
        EXPECT_EQ(info->view_id, fl_view_get_id(view));
        EXPECT_EQ(info->node_id, 0u);
        EXPECT_EQ(info->action, expected);
        g_autoptr(GBytes) bytes = g_bytes_new(info->data, info->data_length);
        g_autoptr(FlStandardMessageCodec) codec =
            fl_standard_message_codec_new();
        g_autoptr(FlValue) value = fl_message_codec_decode_message(
            FL_MESSAGE_CODEC(codec), bytes, nullptr);
        EXPECT_NE(value, nullptr);
        if (value != nullptr) {
          EXPECT_EQ(fl_value_get_type(value), FL_VALUE_TYPE_BOOL);
          if (fl_value_get_type(value) == FL_VALUE_TYPE_BOOL) {
            EXPECT_FALSE(fl_value_get_bool(value));
          }
        }
        calls++;
        return kSuccess;
      }));
  FlutterSemanticsFlags flags = {};
  flags.is_text_field = true;
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.value = "A\xF0\x9F\x98\x80 word";
  root.text_selection_base = root.text_selection_extent = 1;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  const auto apply_update = [&]() {
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
  };
  apply_update();
  g_autoptr(GtkAccessible) native =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_TRUE(GTK_IS_WIDGET(native));
  GtkWidget* widget = GTK_WIDGET(native);
  auto* iface = static_cast<FlGtkAccessibleTextInterface4_14*>(
      g_type_interface_peek(G_OBJECT_GET_CLASS(native),
                            fl_gtk_runtime_accessible_text_get_type()));
  ASSERT_NE(iface, nullptr);
  for (const auto& action : actions) {
    SCOPED_TRACE(action.name);
    expected = action.action;
    root.actions = action.action;
    apply_update();
    const size_t before = calls;
    EXPECT_TRUE(gtk_widget_activate_action(widget, action.name, nullptr));
    EXPECT_EQ(calls, before + 1);
    // Flutter decides the new position and supplies authoritative semantics.
    EXPECT_EQ(iface->get_caret_position(native), 1u);
    for (const auto& other : actions) {
      if (other.action != action.action) {
        gtk_widget_activate_action(widget, other.name, nullptr);
      }
    }
    root.actions = static_cast<FlutterSemanticsAction>(0);
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    root.actions = action.action;
    flags.is_enabled = kFlutterTristateFalse;
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    flags.is_enabled = kFlutterTristateTrue;
    flags.is_hidden = true;
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    flags.is_hidden = false;
    flags.is_obscured = true;
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    EXPECT_EQ(calls, before + 2);
    flags.is_obscured = false;
  }
  for (const auto& action : actions) {
    root.actions =
        static_cast<FlutterSemanticsAction>(root.actions | action.action);
  }
  // Even an inconsistent non-text semantics node must not expose cursor
  // actions.
  flags.is_text_field = false;
  apply_update();
  g_autoptr(GtkAccessible) non_text =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_TRUE(GTK_IS_WIDGET(non_text));
  const size_t before = calls;
  for (const auto& action : actions) {
    gtk_widget_activate_action(GTK_WIDGET(non_text), action.name, nullptr);
    gtk_widget_activate_action(widget, action.name, nullptr);
  }
  EXPECT_EQ(calls, before);
  flags.is_text_field = true;
  apply_update();
  g_autoptr(GtkAccessible) restored =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_TRUE(GTK_IS_WIDGET(restored));
  expected = actions[0].action;
  EXPECT_TRUE(gtk_widget_activate_action(GTK_WIDGET(restored), actions[0].name,
                                         nullptr));
  EXPECT_EQ(calls, before + 1);
  g_object_run_dispose(G_OBJECT(view));
  for (const auto& action : actions) {
    gtk_widget_activate_action(GTK_WIDGET(restored), action.name, nullptr);
  }
  EXPECT_EQ(calls, before + 1);
}

TEST_F(FlViewGtk4AccessibilityTest, ClipboardActionsRespectProtection) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) primary = fl_view_new(project);
  g_object_ref_sink(primary);
  FlEngine* engine = fl_view_get_engine(primary);
  StartEngine(engine);
  g_autoptr(FlView) view = fl_view_new_for_engine(engine);
  g_object_ref_sink(view);
  ASSERT_NE(fl_view_get_id(view), 0);
  const struct {
    const char* name;
    FlutterSemanticsAction action;
  } actions[] = {
      {"flutter.copy", kFlutterSemanticsActionCopy},
      {"flutter.cut", kFlutterSemanticsActionCut},
      {"flutter.paste", kFlutterSemanticsActionPaste},
  };
  size_t calls = 0;
  FlutterSemanticsAction expected = kFlutterSemanticsActionCopy;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction =
      MOCK_ENGINE_PROC(SendSemanticsAction,
                       ([&](auto, const FlutterSendSemanticsActionInfo* info) {
                         EXPECT_EQ(info->view_id, fl_view_get_id(view));
                         EXPECT_EQ(info->node_id, 0u);
                         EXPECT_EQ(info->action, expected);
                         EXPECT_EQ(info->data_length, 0u);
                         calls++;
                         return kSuccess;
                       }));
  FlutterSemanticsFlags flags = {};
  flags.is_text_field = true;
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.value = "Selected text";
  root.text_selection_base = 0;
  root.text_selection_extent = 8;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  const auto apply_update = [&]() {
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
  };
  apply_update();
  g_autoptr(GtkAccessible) native =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_TRUE(GTK_IS_WIDGET(native));
  GtkWidget* widget = GTK_WIDGET(native);
  for (const auto& action : actions) {
    SCOPED_TRACE(action.name);
    root.actions = action.action;
    expected = action.action;
    apply_update();
    const size_t before = calls;
    EXPECT_TRUE(gtk_widget_activate_action(widget, action.name, nullptr));
    EXPECT_EQ(calls, before + 1);
    for (const auto& other : actions) {
      if (other.action != action.action) {
        gtk_widget_activate_action(widget, other.name, nullptr);
      }
    }
    root.actions = static_cast<FlutterSemanticsAction>(0);
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    root.actions = action.action;
    flags.is_enabled = kFlutterTristateFalse;
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    flags.is_enabled = kFlutterTristateTrue;
    flags.is_hidden = true;
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    EXPECT_EQ(calls, before + 1);
    flags.is_hidden = false;
  }
  root.actions = static_cast<FlutterSemanticsAction>(
      kFlutterSemanticsActionCopy | kFlutterSemanticsActionCut |
      kFlutterSemanticsActionPaste);
  const struct {
    bool obscured;
    bool read_only;
    FlutterSemanticsAction allowed;
  } cases[] = {
      {false, true, kFlutterSemanticsActionCopy},
      {true, false, kFlutterSemanticsActionPaste},
      {true, true, static_cast<FlutterSemanticsAction>(0)},
      {false, false, root.actions},
  };
  for (const auto& test : cases) {
    SCOPED_TRACE(testing::Message() << "obscured=" << test.obscured
                                    << " read_only=" << test.read_only);
    flags.is_obscured = test.obscured;
    flags.is_read_only = test.read_only;
    apply_update();
    for (const auto& action : actions) {
      SCOPED_TRACE(action.name);
      const size_t before = calls;
      expected = action.action;
      gtk_widget_activate_action(widget, action.name, nullptr);
      EXPECT_EQ(calls, before + ((test.allowed & action.action) != 0 ? 1 : 0));
    }
  }
  const size_t before = calls;
  g_object_run_dispose(G_OBJECT(view));
  for (const auto& action : actions) {
    gtk_widget_activate_action(widget, action.name, nullptr);
  }
  EXPECT_EQ(calls, before);
}

TEST_F(FlViewGtk4AccessibilityTest, TextSelectionActionsUseUtf16Offsets) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing() ||
      gtk_check_version(4, 22, 0) != nullptr) {
    GTEST_SKIP() << "Native text selection actions require GTK 4.22+";
  }
  g_autoptr(FlView) primary = fl_view_new(project);
  g_object_ref_sink(primary);
  FlEngine* engine = fl_view_get_engine(primary);
  StartEngine(engine);
  g_autoptr(FlView) view = fl_view_new_for_engine(engine);
  g_object_ref_sink(view);
  ASSERT_NE(fl_view_get_id(view), 0);
  int calls = 0;
  gint64 expected_base = 1;
  gint64 expected_extent = 3;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&](auto, const FlutterSendSemanticsActionInfo* info) {
        EXPECT_EQ(info->view_id, fl_view_get_id(view));
        EXPECT_EQ(info->node_id, 0u);
        EXPECT_EQ(info->action, kFlutterSemanticsActionSetSelection);
        g_autoptr(GBytes) bytes = g_bytes_new(info->data, info->data_length);
        g_autoptr(FlStandardMessageCodec) codec =
            fl_standard_message_codec_new();
        g_autoptr(FlValue) value = fl_message_codec_decode_message(
            FL_MESSAGE_CODEC(codec), bytes, nullptr);
        EXPECT_NE(value, nullptr);
        if (value != nullptr) {
          EXPECT_EQ(fl_value_get_int(fl_value_lookup_string(value, "base")),
                    expected_base);
          EXPECT_EQ(fl_value_get_int(fl_value_lookup_string(value, "extent")),
                    expected_extent);
        }
        calls++;
        return kSuccess;
      }));
  FlutterSemanticsFlags flags = {};
  flags.is_text_field = true;
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.value =
      "A\xF0\x9F\x98\x80"
      "e\xCC\x81";
  root.actions = kFlutterSemanticsActionSetSelection;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) native =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_NE(native, nullptr);
  auto* iface = static_cast<FlGtkAccessibleTextInterface4_22*>(
      g_type_interface_peek(G_OBJECT_GET_CLASS(native),
                            fl_gtk_runtime_accessible_text_get_type()));
  ASSERT_NE(iface, nullptr);
  ASSERT_NE(iface->set_selection, nullptr);
  ASSERT_NE(iface->set_caret_position, nullptr);
  FlGtkAccessibleTextRange4_14 range = {1, 1};
  EXPECT_TRUE(iface->set_selection(native, 0, &range));
  EXPECT_EQ(calls, 1);
  EXPECT_EQ(iface->base.get_caret_position(native), 0u);
  expected_base = expected_extent = 5;
  EXPECT_TRUE(iface->set_caret_position(native, 4));
  EXPECT_EQ(calls, 2);
  EXPECT_FALSE(iface->set_caret_position(native, 5));
  EXPECT_FALSE(iface->set_selection(native, 1, &range));
  EXPECT_FALSE(iface->set_selection(native, 0, nullptr));
  range.length = G_MAXSIZE;
  EXPECT_FALSE(iface->set_selection(native, 0, &range));
  range = {G_MAXSIZE, 0};
  EXPECT_FALSE(iface->set_selection(native, 0, &range));
  EXPECT_EQ(calls, 2);

  range = {1, 1};
  root.actions = static_cast<FlutterSemanticsAction>(0);
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  EXPECT_FALSE(iface->set_caret_position(native, 0));
  EXPECT_FALSE(iface->set_selection(native, 0, &range));
  root.actions = kFlutterSemanticsActionSetSelection;
  flags.is_enabled = kFlutterTristateFalse;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  EXPECT_FALSE(iface->set_caret_position(native, 0));
  EXPECT_FALSE(iface->set_selection(native, 0, &range));
  flags.is_enabled = kFlutterTristateNone;
  flags.is_obscured = true;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GBytes) masked =
      fl_view_gtk4_accessibility_ref_native_text_for_testing(native);
  ASSERT_NE(masked, nullptr);
  EXPECT_EQ(g_bytes_get_size(masked), 4u);
  EXPECT_EQ(memcmp(g_bytes_get_data(masked, nullptr), "****", 4), 0);
  expected_base = expected_extent = 3;
  EXPECT_TRUE(iface->set_caret_position(native, 2));
  expected_base = 1;
  expected_extent = 3;
  EXPECT_TRUE(iface->set_selection(native, 0, &range));
  EXPECT_EQ(calls, 4);
  EXPECT_EQ(iface->base.get_caret_position(native), 0u);
  // Identical masks may represent different UTF-16 boundaries. A partial
  // update must refresh the mapping even when no text notification is needed.
  const char* original = root.value;
  root.value = "Abcd";
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  expected_base = expected_extent = 2;
  EXPECT_TRUE(iface->set_caret_position(native, 2));
  EXPECT_EQ(calls, 5);
  root.value = original;
  flags.is_obscured = false;
  flags.is_hidden = true;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  EXPECT_FALSE(iface->set_caret_position(native, 0));
  EXPECT_FALSE(iface->set_selection(native, 0, &range));
  flags.is_hidden = false;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  expected_base = 1;
  expected_extent = 3;
  EXPECT_TRUE(iface->set_selection(native, 0, &range));
  EXPECT_EQ(calls, 6);
  g_object_run_dispose(G_OBJECT(view));
  EXPECT_FALSE(iface->set_caret_position(native, 0));
  EXPECT_FALSE(iface->set_selection(native, 0, &range));
  EXPECT_EQ(calls, 6);
}

TEST_F(FlViewGtk4AccessibilityTest, ObscuredValueIsNotExported) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  flags.is_text_field = true;
  flags.is_obscured = true;
  FlutterSemanticsNode2 root = {};
  root.value = "private value";
  root.flags2 = &flags;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) native =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  EXPECT_FALSE(
      gtk_test_accessible_has_property(native, GTK_ACCESSIBLE_PROPERTY_LABEL));
  EXPECT_FALSE(gtk_test_accessible_has_property(
      native, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT));

  if (!fl_gtk_runtime_supports_native_accessibility_text()) {
    return;
  }
  g_autoptr(GBytes) initial_mask =
      fl_view_gtk4_accessibility_ref_native_text_for_testing(native);
  ASSERT_NE(initial_mask, nullptr);
  EXPECT_EQ(g_bytes_get_size(initial_mask), strlen(root.value));
  g_autofree gchar* expected_mask = g_strnfill(strlen(root.value), '*');
  EXPECT_EQ(memcmp(g_bytes_get_data(initial_mask, nullptr), expected_mask,
                   strlen(root.value)),
            0);
  flags.is_obscured = false;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) readable =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_EQ(readable, native);
  g_autoptr(GBytes) before =
      fl_view_gtk4_accessibility_ref_native_text_for_testing(readable);
  ASSERT_NE(before, nullptr);
  EXPECT_EQ(g_bytes_get_size(before), strlen(root.value));

  flags.is_obscured = true;
  root.label = "Password";
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autofree gchar* mismatch = gtk_test_accessible_check_property(
      readable, GTK_ACCESSIBLE_PROPERTY_LABEL, "Password");
  EXPECT_EQ(mismatch, nullptr);
  EXPECT_FALSE(gtk_test_accessible_has_property(
      readable, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT));
  g_autoptr(GBytes) after =
      fl_view_gtk4_accessibility_ref_native_text_for_testing(readable);
  ASSERT_NE(after, nullptr);
  ASSERT_EQ(g_bytes_get_size(after), strlen(root.value));
  EXPECT_EQ(memcmp(g_bytes_get_data(after, nullptr), expected_mask,
                   strlen(root.value)),
            0);

  // A role change replaces the native object. Clients holding the old text
  // object must not be able to read its former value after protection changes.
  flags.is_obscured = false;
  root.label = nullptr;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  flags.is_obscured = true;
  flags.is_text_field = false;
  flags.is_button = true;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) replacement =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_NE(replacement, readable);
  EXPECT_FALSE(gtk_test_accessible_has_property(readable,
                                                GTK_ACCESSIBLE_PROPERTY_LABEL));
  EXPECT_FALSE(gtk_test_accessible_has_property(
      readable, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT));
  g_autoptr(GBytes) detached =
      fl_view_gtk4_accessibility_ref_native_text_for_testing(readable);
  ASSERT_NE(detached, nullptr);
  ASSERT_EQ(g_bytes_get_size(detached), 1u);
  EXPECT_EQ(*static_cast<const char*>(g_bytes_get_data(detached, nullptr)),
            '\0');
}

}  // namespace
