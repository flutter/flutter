// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.platform;

import static org.junit.Assert.assertEquals;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.ArgumentMatchers.isNull;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.hardware.HardwareBuffer;
import android.media.Image;
import android.os.Build;
import android.os.SystemClock;
import android.view.MotionEvent;
import androidx.annotation.NonNull;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import java.util.ArrayList;
import java.util.List;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.annotation.Config;

@RunWith(AndroidJUnit4.class)
public class HybridLayerViewTest {
  private final Context ctx = ApplicationProvider.getApplicationContext();

  private static final class TestableHybridLayerView extends HybridLayerView {
    final List<Runnable> registeredCallbacks = new ArrayList<>();
    boolean hardwareAccelerated = true;
    Bitmap wrappedBitmapOverride = null;

    TestableHybridLayerView(
        @NonNull Context context, AccessibilityEventsDelegate accessibilityDelegate) {
      super(context, accessibilityDelegate);
    }

    @Override
    public boolean isHardwareAccelerated() {
      return hardwareAccelerated;
    }

    @Override
    boolean registerFrameCommitCallback(@NonNull Runnable callback) {
      registeredCallbacks.add(callback);
      return true;
    }

    @Override
    Bitmap wrapHardwareBuffer(@NonNull HardwareBuffer buffer) {
      if (wrappedBitmapOverride != null) {
        return wrappedBitmapOverride;
      }
      return Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888);
    }
  }

  @Test
  @Config(sdk = Build.VERSION_CODES.Q)
  public void setImageReleasesUndrawnImmediatelyAndDefersDrawnUntilCommit() {
    final TestableHybridLayerView view = new TestableHybridLayerView(ctx, null);
    final Image image1 = mock(Image.class);
    final Image image2 = mock(Image.class);
    final Image image3 = mock(Image.class);
    final HardwareBuffer hwBuffer = mock(HardwareBuffer.class);
    when(image1.getHardwareBuffer()).thenReturn(hwBuffer);
    when(image2.getHardwareBuffer()).thenReturn(hwBuffer);
    when(image3.getHardwareBuffer()).thenReturn(hwBuffer);
    final Runnable release1 = mock(Runnable.class);
    final Runnable release2 = mock(Runnable.class);
    final Runnable release3 = mock(Runnable.class);

    // Undrawn image1 is released immediately when superseded by image2.
    view.setImage(image1, release1);
    view.setImage(image2, release2);
    verify(release1, times(1)).run();

    // Draw image2, then replace with image3: release2 waits for onDraw(image3) + commit.
    final Canvas canvas = mock(Canvas.class);
    when(canvas.isHardwareAccelerated()).thenReturn(true);
    view.onDraw(canvas);
    view.setImage(image3, release3);
    verify(release2, never()).run();
    assertEquals(1, view.registeredCallbacks.size());
    assertEquals(1, view.getPendingCommitReleaseCountForTest());

    // A frame commit that skipped onDraw() must re-arm rather than prematurely releasing image2.
    view.registeredCallbacks.get(0).run();
    verify(release2, never()).run();
    assertEquals(2, view.registeredCallbacks.size());

    // Once image3 is drawn, the next frame commit releases image2 exactly once.
    view.onDraw(canvas);
    view.registeredCallbacks.get(1).run();
    verify(release2, times(1)).run();
    assertEquals(0, view.getPendingCommitReleaseCountForTest());

    // releaseImages flushes current image3.
    view.releaseImages();
    verify(release3, times(1)).run();
  }

  @Test
  @Config(sdk = Build.VERSION_CODES.Q)
  public void onWindowVisibilityGoneFlushesRetiringReleases() {
    final TestableHybridLayerView view = new TestableHybridLayerView(ctx, null);
    final Image image1 = mock(Image.class);
    final Image image2 = mock(Image.class);
    final HardwareBuffer hwBuffer = mock(HardwareBuffer.class);
    when(image1.getHardwareBuffer()).thenReturn(hwBuffer);
    when(image2.getHardwareBuffer()).thenReturn(hwBuffer);
    final Runnable release1 = mock(Runnable.class);
    final Runnable release2 = mock(Runnable.class);

    final Canvas canvas = mock(Canvas.class);
    when(canvas.isHardwareAccelerated()).thenReturn(true);
    view.setImage(image1, release1);
    view.onDraw(canvas);
    view.setImage(image2, release2);
    assertEquals(1, view.getPendingCommitReleaseCountForTest());

    view.onWindowVisibilityChanged(android.view.View.GONE);
    verify(release1, times(1)).run();
    assertEquals(0, view.getPendingCommitReleaseCountForTest());
    view.releaseImages();
    verify(release2, times(1)).run();
  }

  @Test
  public void forwardsHoverToAccessibilityDelegate() {
    final AccessibilityEventsDelegate delegate = mock(AccessibilityEventsDelegate.class);
    when(delegate.onAccessibilityHoverEvent(any(), eq(true))).thenReturn(true);
    final HybridLayerView view = new HybridLayerView(ctx, delegate);
    final MotionEvent event =
        MotionEvent.obtain(
            SystemClock.uptimeMillis(),
            SystemClock.uptimeMillis(),
            MotionEvent.ACTION_HOVER_MOVE,
            5,
            5,
            0);
    view.onHoverEvent(event);
    verify(delegate, times(1)).onAccessibilityHoverEvent(event, true);
  }

  @Test
  @Config(sdk = Build.VERSION_CODES.Q)
  public void drawsBitmapAtNegativeSourceOffsetAndResetsOnDefaultSetImage() {
    final TestableHybridLayerView view = new TestableHybridLayerView(ctx, null);
    final Image image1 = mock(Image.class);
    final Image image2 = mock(Image.class);
    final HardwareBuffer hwBuffer = mock(HardwareBuffer.class);
    when(image1.getHardwareBuffer()).thenReturn(hwBuffer);
    when(image2.getHardwareBuffer()).thenReturn(hwBuffer);

    final Bitmap hwBitmap = mock(Bitmap.class);
    // Arbitrary 4x4 software fallback bitmap size for ARGB_8888 copy.
    final int bitmapSizePx = 4;
    final Bitmap swBitmap =
        Bitmap.createBitmap(bitmapSizePx, bitmapSizePx, Bitmap.Config.ARGB_8888);
    when(hwBitmap.getConfig()).thenReturn(Bitmap.Config.HARDWARE);
    when(hwBitmap.copy(Bitmap.Config.ARGB_8888, false)).thenReturn(swBitmap);
    view.wrappedBitmapOverride = hwBitmap;

    view.setImage(image1, mock(Runnable.class), /* srcOffsetX=*/ 12, /* srcOffsetY=*/ 34);

    final Canvas hwCanvas = mock(Canvas.class);
    when(hwCanvas.isHardwareAccelerated()).thenReturn(true);
    view.onDraw(hwCanvas);
    verify(hwCanvas, times(1)).drawBitmap(eq(hwBitmap), eq(-12f), eq(-34f), isNull());

    // Software fallback canvas on API 29+ must apply the same negative source offset.
    final Canvas swCanvas = mock(Canvas.class);
    when(swCanvas.isHardwareAccelerated()).thenReturn(false);
    view.onDraw(swCanvas);
    verify(swCanvas, times(1)).drawBitmap(eq(swBitmap), eq(-12f), eq(-34f), isNull());

    // Default 2-arg setImage resets the source offset back to (0, 0).
    view.setImage(image2, mock(Runnable.class));
    final Canvas resetCanvas = mock(Canvas.class);
    when(resetCanvas.isHardwareAccelerated()).thenReturn(true);
    view.onDraw(resetCanvas);
    verify(resetCanvas, times(1)).drawBitmap(eq(hwBitmap), eq(0f), eq(0f), isNull());
  }
}
