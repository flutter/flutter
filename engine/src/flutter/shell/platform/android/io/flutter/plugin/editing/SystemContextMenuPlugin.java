// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.editing;

import android.content.Context;
import android.graphics.Rect;
import android.view.ActionMode;
import android.view.Menu;
import android.view.MenuItem;
import android.view.View;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.VisibleForTesting;
import io.flutter.embedding.engine.systemchannels.PlatformChannel;
import io.flutter.embedding.engine.systemchannels.PlatformChannel.SystemContextMenuItem;
import io.flutter.embedding.engine.systemchannels.PlatformChannel.SystemContextMenuRequest;
import io.flutter.plugin.platform.PlatformPlugin;
import java.util.ArrayList;
import java.util.List;

/**
 * Displays Android's floating text selection toolbar ({@link ActionMode#TYPE_FLOATING}) in response
 * to {@link io.flutter.embedding.engine.systemchannels.PlatformChannel} context menu requests from
 * the Flutter framework.
 *
 * <p>Owned by {@link io.flutter.embedding.android.FlutterView} rather than {@link
 * io.flutter.plugin.platform.PlatformPlugin} because {@link View#startActionMode} requires an
 * attached {@link View} rather than an {@link android.app.Activity}.
 */
public class SystemContextMenuPlugin implements PlatformChannel.SystemContextMenuHandler {
  // Base menu item ID for non-standard items (such as Share or custom actions); offset by position.
  private static final int FIRST_OTHER_ITEM_ID = Menu.FIRST + 100;

  @NonNull private final View view;
  @NonNull private final PlatformChannel platformChannel;
  @NonNull private final Rect contentRect = new Rect();

  @Nullable private ActionMode actionMode;
  @NonNull private List<SystemContextMenuItem> items = new ArrayList<>();

  public SystemContextMenuPlugin(@NonNull View view, @NonNull PlatformChannel platformChannel) {
    this.view = view;
    this.platformChannel = platformChannel;
    platformChannel.setSystemContextMenuHandler(this);
  }

  /**
   * Unregisters this plugin from {@link PlatformChannel} and dismisses any active toolbar. Call
   * when {@link io.flutter.embedding.android.FlutterView} detaches from its engine.
   */
  public void destroy() {
    platformChannel.setSystemContextMenuHandler(null);
    hideSystemContextMenu();
  }

  @Override
  public void showSystemContextMenu(@NonNull SystemContextMenuRequest request) {
    if (!hasDisplayableItem(request.items)) {
      hideSystemContextMenu();
      return;
    }

    // Flutter sends logical coordinates relative to the FlutterView; ActionMode expects physical
    // view coordinates.
    final float density = view.getResources().getDisplayMetrics().density;
    contentRect.set(
        (int) Math.floor(request.x * density),
        (int) Math.floor(request.y * density),
        (int) Math.ceil((request.x + request.width) * density),
        (int) Math.ceil((request.y + request.height) * density));

    final boolean itemsChanged = !request.items.equals(items);
    items = new ArrayList<>(request.items);

    if (actionMode != null) {
      // Update the existing ActionMode in place instead of finishing and restarting to avoid
      // flicker.
      if (itemsChanged) {
        actionMode.invalidate();
      }
      actionMode.invalidateContentRect();
      return;
    }

    // Returns null if the view is detached or onCreateActionMode returns false.
    actionMode = view.startActionMode(callback, ActionMode.TYPE_FLOATING);
  }

  @Override
  public void hideSystemContextMenu() {
    final ActionMode mode = actionMode;
    if (mode == null) {
      return;
    }
    // Clear actionMode before finish() so onDestroyActionMode recognizes this as a
    // framework-initiated hide and does not echo a redundant dismissal back to Dart.
    actionMode = null;
    mode.finish();
  }

  @VisibleForTesting
  final ActionMode.Callback2 callback =
      new ActionMode.Callback2() {
        /**
         * Populates the floating toolbar menu when it is first created.
         *
         * <p>Android calls this once when {@link View#startActionMode} starts a new toolbar;
         * returning {@code false} cancels showing it.
         */
        @Override
        public boolean onCreateActionMode(ActionMode mode, Menu menu) {
          addItemsTo(menu);
          return menu.size() > 0;
        }

        /**
         * Rebuilds the menu items after {@link ActionMode#invalidate()}.
         *
         * <p>Android calls this immediately after {@code onCreateActionMode} and whenever Flutter
         * updates the toolbar items while the menu is already visible.
         */
        @Override
        public boolean onPrepareActionMode(ActionMode mode, Menu menu) {
          menu.clear();
          addItemsTo(menu);
          return menu.size() > 0;
        }

        /**
         * Supplies the target selection rectangle so Android can position the toolbar nearby.
         *
         * <p>Android calls this during initial layout and again after {@link
         * ActionMode#invalidateContentRect()} when the selection bounds move.
         */
        @Override
        public void onGetContentRect(ActionMode mode, View view, Rect outRect) {
          outRect.set(contentRect);
        }

        /**
         * Handles taps on items in the floating toolbar.
         *
         * <p>Android calls this immediately on the UI thread when the user taps any button on the
         * floating bar.
         */
        @Override
        public boolean onActionItemClicked(ActionMode mode, MenuItem menuItem) {
          final SystemContextMenuItem item = itemForMenuId(menuItem.getItemId());
          if (item == null) {
            return false;
          }
          if ("custom".equals(item.type)) {
            if (item.callbackId != null) {
              platformChannel.systemContextMenuCustomActionPerformed(item.callbackId);
            }
            return true;
          }
          // Read clipboard synchronously inside the trusted Paste tap callback so Android's
          // floating toolbar attribution applies without triggering a paste notification.
          final CharSequence pastedText =
              "paste".equals(item.type)
                  ? PlatformPlugin.getClipboardPlainText(view.getContext())
                  : null;
          platformChannel.systemContextMenuActionPerformed(item.type, pastedText);
          return true;
        }

        /**
         * Clears active toolbar state and notifies Dart when the toolbar closes.
         *
         * <p>Android calls this when the toolbar finishes, either from {@link ActionMode#finish()}
         * or when Android finishes it on its own. Android does not finish a floating toolbar on an
         * outside tap or on Back, so the framework hides it in those cases.
         */
        @Override
        public void onDestroyActionMode(ActionMode mode) {
          if (mode != actionMode) {
            return;
          }
          actionMode = null;
          platformChannel.systemContextMenuDismissed();
        }
      };

  private boolean hasDisplayableItem(@NonNull List<SystemContextMenuItem> candidateItems) {
    for (int i = 0; i < candidateItems.size(); i++) {
      if (titleFor(candidateItems.get(i)) != null) {
        return true;
      }
    }
    return false;
  }

  private void addItemsTo(@NonNull Menu menu) {
    for (int i = 0; i < items.size(); i++) {
      final SystemContextMenuItem item = items.get(i);
      final CharSequence title = titleFor(item);
      if (title == null) {
        continue;
      }
      final int id = menuIdFor(item, i);
      final MenuItem menuItem = menu.add(Menu.NONE, id, i, title);
      // Keep Paste on the main floating bar rather than overflow; on Android 17, only taps
      // directly on the system Paste action carry the trusted clipboard exemption.
      menuItem.setShowAsAction(
          "paste".equals(item.type)
              ? MenuItem.SHOW_AS_ACTION_ALWAYS
              : MenuItem.SHOW_AS_ACTION_IF_ROOM);
    }
  }

  private int menuIdFor(@NonNull SystemContextMenuItem item, int position) {
    switch (item.type) {
      case "paste":
        return android.R.id.paste;
      case "cut":
        return android.R.id.cut;
      case "copy":
        return android.R.id.copy;
      case "selectAll":
        return android.R.id.selectAll;
      default:
        return FIRST_OTHER_ITEM_ID + position;
    }
  }

  @Nullable
  private SystemContextMenuItem itemForMenuId(int id) {
    for (int i = 0; i < items.size(); i++) {
      if (menuIdFor(items.get(i), i) == id) {
        return items.get(i);
      }
    }
    return null;
  }

  @Nullable
  private CharSequence titleFor(@NonNull SystemContextMenuItem item) {
    final Context context = view.getContext();
    switch (item.type) {
      case "paste":
        return item.title != null ? item.title : context.getString(android.R.string.paste);
      case "cut":
        return item.title != null ? item.title : context.getString(android.R.string.cut);
      case "copy":
        return item.title != null ? item.title : context.getString(android.R.string.copy);
      case "selectAll":
        return item.title != null ? item.title : context.getString(android.R.string.selectAll);
      case "share":
      case "custom":
        return item.title;
      default:
        return null;
    }
  }
}
