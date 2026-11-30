// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.editing;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Rect;
import android.net.Uri;
import android.view.ActionMode;
import android.view.Menu;
import android.view.View;
import android.widget.PopupMenu;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.embedding.engine.systemchannels.PlatformChannel;
import io.flutter.embedding.engine.systemchannels.PlatformChannel.SystemContextMenuItem;
import io.flutter.embedding.engine.systemchannels.PlatformChannel.SystemContextMenuRequest;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;

@RunWith(AndroidJUnit4.class)
public class SystemContextMenuPluginTest {
  private Context ctx;
  private View spiedView;
  private PlatformChannel mockPlatformChannel;
  private ActionMode mockActionMode;
  private SystemContextMenuPlugin plugin;

  @Before
  public void setUp() {
    ctx = ApplicationProvider.getApplicationContext();
    ctx.getResources().getDisplayMetrics().density = 2.0f;
    spiedView = spy(new View(ctx));
    mockPlatformChannel = mock(PlatformChannel.class);
    mockActionMode = mock(ActionMode.class);
    when(spiedView.startActionMode(any(ActionMode.Callback.class), eq(ActionMode.TYPE_FLOATING)))
        .thenReturn(mockActionMode);
    plugin = new SystemContextMenuPlugin(spiedView, mockPlatformChannel);
  }

  @Test
  public void constructor_andDestroy_managePlatformChannelHandler() {
    verify(mockPlatformChannel).setSystemContextMenuHandler(plugin);

    plugin.showSystemContextMenu(
        new SystemContextMenuRequest(
            10,
            20,
            30,
            40,
            Collections.singletonList(new SystemContextMenuItem("paste", null, null))));
    plugin.destroy();

    verify(mockPlatformChannel).setSystemContextMenuHandler(null);
    verify(mockActionMode).finish();
  }

  @Test
  public void showSystemContextMenu_scalesRectAndPopulatesExpectedItems() {
    List<SystemContextMenuItem> items =
        Arrays.asList(
            new SystemContextMenuItem("cut", null, null),
            new SystemContextMenuItem("copy", null, null),
            new SystemContextMenuItem("paste", null, null),
            new SystemContextMenuItem("share", "Share", null),
            new SystemContextMenuItem("selectAll", null, null),
            new SystemContextMenuItem("lookUp", "Look Up", null),
            new SystemContextMenuItem("custom", "Translate", "7"));

    plugin.showSystemContextMenu(new SystemContextMenuRequest(10.5, 20.25, 30.0, 40.0, items));

    verify(spiedView).startActionMode(plugin.callback, ActionMode.TYPE_FLOATING);

    Rect contentRect = new Rect();
    plugin.callback.onGetContentRect(mockActionMode, spiedView, contentRect);
    assertEquals(new Rect(21, 40, 81, 121), contentRect);

    Menu menu = new PopupMenu(ctx, spiedView).getMenu();
    assertTrue(plugin.callback.onCreateActionMode(mockActionMode, menu));
    // lookUp is omitted on Android; 6 supported items remain.
    assertEquals(6, menu.size());
    assertEquals(android.R.id.cut, menu.getItem(0).getItemId());
    assertEquals(android.R.id.copy, menu.getItem(1).getItemId());
    assertEquals(android.R.id.paste, menu.getItem(2).getItemId());
    assertEquals("Share", menu.getItem(3).getTitle().toString());
    assertEquals(android.R.id.selectAll, menu.getItem(4).getItemId());
    assertEquals("Translate", menu.getItem(5).getTitle().toString());
  }

  @Test
  public void showSystemContextMenu_updatesInPlaceAndSuppressesEchoOnHide() {
    List<SystemContextMenuItem> firstItems =
        Collections.singletonList(new SystemContextMenuItem("paste", null, null));
    plugin.showSystemContextMenu(new SystemContextMenuRequest(10, 20, 30, 40, firstItems));

    // Moving without item changes only invalidates content rect.
    plugin.showSystemContextMenu(new SystemContextMenuRequest(15, 25, 30, 40, firstItems));
    verify(mockActionMode, never()).invalidate();
    verify(mockActionMode, times(1)).invalidateContentRect();

    // Changing items invalidates both menu and content rect.
    List<SystemContextMenuItem> nextItems =
        Arrays.asList(
            new SystemContextMenuItem("copy", null, null),
            new SystemContextMenuItem("paste", null, null));
    plugin.showSystemContextMenu(new SystemContextMenuRequest(15, 25, 50, 40, nextItems));
    verify(mockActionMode, times(1)).invalidate();
    verify(mockActionMode, times(2)).invalidateContentRect();
    verify(spiedView, times(1))
        .startActionMode(any(ActionMode.Callback.class), eq(ActionMode.TYPE_FLOATING));

    // Framework-requested hide clears state before finish().
    plugin.hideSystemContextMenu();
    verify(mockActionMode).finish();
    plugin.hideSystemContextMenu();
    verify(mockActionMode, times(1)).finish();
  }

  @Test
  public void onActionItemClicked_dispatchesActionsAndCustomCallbacks() {
    List<SystemContextMenuItem> items =
        Arrays.asList(
            new SystemContextMenuItem("cut", null, null),
            new SystemContextMenuItem("copy", null, null),
            new SystemContextMenuItem("selectAll", null, null),
            new SystemContextMenuItem("share", "Share", null),
            new SystemContextMenuItem("custom", "Translate", "7"));
    plugin.showSystemContextMenu(new SystemContextMenuRequest(0, 0, 100, 40, items));

    Menu menu = new PopupMenu(ctx, spiedView).getMenu();
    assertTrue(plugin.callback.onCreateActionMode(mockActionMode, menu));

    assertTrue(
        plugin.callback.onActionItemClicked(mockActionMode, menu.findItem(android.R.id.cut)));
    verify(mockPlatformChannel).systemContextMenuActionPerformed("cut", null);

    assertTrue(
        plugin.callback.onActionItemClicked(mockActionMode, menu.findItem(android.R.id.copy)));
    verify(mockPlatformChannel).systemContextMenuActionPerformed("copy", null);

    assertTrue(
        plugin.callback.onActionItemClicked(mockActionMode, menu.findItem(android.R.id.selectAll)));
    verify(mockPlatformChannel).systemContextMenuActionPerformed("selectAll", null);

    // Share (index 3) and custom (index 4).
    assertTrue(plugin.callback.onActionItemClicked(mockActionMode, menu.getItem(3)));
    verify(mockPlatformChannel).systemContextMenuActionPerformed("share", null);

    assertTrue(plugin.callback.onActionItemClicked(mockActionMode, menu.getItem(4)));
    verify(mockPlatformChannel).systemContextMenuCustomActionPerformed("7");
  }

  @Test
  public void onActionItemClicked_pasteReadsPlainTextAndIgnoresNonContentUri() {
    ClipboardManager clipboard = (ClipboardManager) ctx.getSystemService(Context.CLIPBOARD_SERVICE);
    clipboard.setPrimaryClip(ClipData.newPlainText("label", "Copied text"));

    List<SystemContextMenuItem> items =
        Collections.singletonList(new SystemContextMenuItem("paste", null, null));
    plugin.showSystemContextMenu(new SystemContextMenuRequest(0, 0, 100, 40, items));

    Menu menu = new PopupMenu(ctx, spiedView).getMenu();
    assertTrue(plugin.callback.onCreateActionMode(mockActionMode, menu));

    assertTrue(
        plugin.callback.onActionItemClicked(mockActionMode, menu.findItem(android.R.id.paste)));
    verify(mockPlatformChannel).systemContextMenuActionPerformed("paste", "Copied text");

    clipboard.setPrimaryClip(
        ClipData.newUri(ctx.getContentResolver(), "URI", Uri.parse("file:///image.png")));
    assertTrue(
        plugin.callback.onActionItemClicked(mockActionMode, menu.findItem(android.R.id.paste)));
    verify(mockPlatformChannel).systemContextMenuActionPerformed("paste", null);
  }

  @Test
  public void onDestroyActionMode_reportsExternalDismissOnly() {
    plugin.showSystemContextMenu(
        new SystemContextMenuRequest(
            0,
            0,
            50,
            20,
            Collections.singletonList(new SystemContextMenuItem("copy", null, null))));
    plugin.callback.onDestroyActionMode(mockActionMode);
    verify(mockPlatformChannel, times(1)).systemContextMenuDismissed();

    // Framework hide clears active mode before finish(), so onDestroyActionMode does not echo.
    plugin.showSystemContextMenu(
        new SystemContextMenuRequest(
            0,
            0,
            50,
            20,
            Collections.singletonList(new SystemContextMenuItem("copy", null, null))));
    plugin.hideSystemContextMenu();
    plugin.callback.onDestroyActionMode(mockActionMode);
    verify(mockPlatformChannel, times(1)).systemContextMenuDismissed();
  }

  @Test
  public void showSystemContextMenu_hidesWhenOnlyUnmappedItemsProvided() {
    List<SystemContextMenuItem> unmappedOnly =
        Arrays.asList(
            new SystemContextMenuItem("lookUp", "Look Up", null),
            new SystemContextMenuItem("searchWeb", "Search Web", null));
    plugin.showSystemContextMenu(new SystemContextMenuRequest(0, 0, 100, 40, unmappedOnly));
    verify(spiedView, never()).startActionMode(any(), eq(ActionMode.TYPE_FLOATING));

    plugin.showSystemContextMenu(
        new SystemContextMenuRequest(
            0,
            0,
            100,
            40,
            Collections.singletonList(new SystemContextMenuItem("copy", null, null))));
    plugin.showSystemContextMenu(new SystemContextMenuRequest(0, 0, 100, 40, unmappedOnly));
    verify(mockActionMode).finish();
  }
}
