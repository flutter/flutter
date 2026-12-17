// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.platform;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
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
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.List;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.annotation.Config;

@RunWith(AndroidJUnit4.class)
public class HybridLayerViewTest {
  private final Context ctx = ApplicationProvider.getApplicationContext();

  private static final class TestableHybridLayerView extends HybridLayerView {
    // Default stub bitmap dimension in pixels for API 29+ Robolectric tests.
    private static final int DEFAULT_STUB_BITMAP_SIZE_PX = 4;

    final List<Runnable> registeredCallbacks = new ArrayList<>();
    boolean hardwareAccelerated = true;

    TestableHybridLayerView(
        @NonNull Context context, AccessibilityEventsDelegate accessibilityDelegate) {
      super(context, accessibilityDelegate);
      wrappedBitmapOverride =
          Bitmap.createBitmap(
              DEFAULT_STUB_BITMAP_SIZE_PX, DEFAULT_STUB_BITMAP_SIZE_PX, Bitmap.Config.ARGB_8888);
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

  @Test
  @Config(sdk = Build.VERSION_CODES.Q)
  public void setImageWithSameInstancePreservesImageAndUpdatesOffset() {
    final TestableHybridLayerView view = new TestableHybridLayerView(ctx, null);
    final Image image = mock(Image.class);
    final HardwareBuffer hwBuffer = mock(HardwareBuffer.class);
    when(image.getHardwareBuffer()).thenReturn(hwBuffer);
    final Runnable release = mock(Runnable.class);

    // Arbitrary non-zero crop offsets to verify updating offsets without releasing the image.
    final int initialOffsetX = 4;
    final int initialOffsetY = 8;
    final int updatedOffsetX = 16;
    final int updatedOffsetY = 24;

    view.setImage(image, release, initialOffsetX, initialOffsetY);
    final Canvas canvas = mock(Canvas.class);
    when(canvas.isHardwareAccelerated()).thenReturn(true);
    view.onDraw(canvas);
    verify(canvas, times(1))
        .drawBitmap(
            eq(view.wrappedBitmapOverride),
            eq((float) -initialOffsetX),
            eq((float) -initialOffsetY),
            isNull());

    // Re-passing the same Image with updated offsets must not release it or drop the new offset.
    view.setImage(image, release, updatedOffsetX, updatedOffsetY);
    verify(release, never()).run();
    assertEquals(0, view.getPendingCommitReleaseCountForTest());
    view.onDraw(canvas);
    verify(canvas, times(1))
        .drawBitmap(
            eq(view.wrappedBitmapOverride),
            eq((float) -updatedOffsetX),
            eq((float) -updatedOffsetY),
            isNull());

    view.releaseImages();
    verify(release, times(1)).run();
  }

  @Test
  @Config(sdk = Build.VERSION_CODES.P)
  public void preApi29CopiesPlaneAndSkipsShortBuffer() {
    // 2x2 RGBA_8888 image requires 4 bytes per pixel (16 bytes total).
    final int dimensionPx = 2;
    final int bytesPerPixel = 4;
    final int rowStride = dimensionPx * bytesPerPixel;
    final int fullByteCount = rowStride * dimensionPx;
    final int shortByteCount = fullByteCount - 1;

    final HybridLayerView view = new HybridLayerView(ctx, null);
    final Canvas canvas = mock(Canvas.class);

    final Image validImage = mock(Image.class);
    final Image.Plane validPlane = mock(Image.Plane.class);
    when(validImage.getPlanes()).thenReturn(new Image.Plane[] {validPlane});
    when(validImage.getHeight()).thenReturn(dimensionPx);
    when(validPlane.getPixelStride()).thenReturn(bytesPerPixel);
    when(validPlane.getRowStride()).thenReturn(rowStride);
    when(validPlane.getBuffer()).thenReturn(ByteBuffer.allocate(fullByteCount));

    view.setImage(validImage, mock(Runnable.class));
    view.onDraw(canvas);
    assertNotNull(view.getCurrentBitmapForTest());

    final Image shortImage = mock(Image.class);
    final Image.Plane shortPlane = mock(Image.Plane.class);
    when(shortImage.getPlanes()).thenReturn(new Image.Plane[] {shortPlane});
    when(shortImage.getHeight()).thenReturn(dimensionPx);
    when(shortPlane.getPixelStride()).thenReturn(bytesPerPixel);
    when(shortPlane.getRowStride()).thenReturn(rowStride);
    when(shortPlane.getBuffer()).thenReturn(ByteBuffer.allocate(shortByteCount));

    view.setImage(shortImage, mock(Runnable.class));
    view.onDraw(canvas);
    assertNull(view.getCurrentBitmapForTest());
  }

  @Test
  @Config(sdk = Build.VERSION_CODES.N)
  public void api24DeclaredMethodsLoadWithoutPostMinSdkTypes() {
    final HybridLayerView view = new HybridLayerView(ctx);
    assertNotNull(view);
    assertTrue(HybridLayerView.class.getDeclaredMethods().length > 0);
  }
}
