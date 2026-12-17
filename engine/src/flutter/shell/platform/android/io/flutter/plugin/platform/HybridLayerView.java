// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.platform;

import static io.flutter.Build.API_LEVELS;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.ColorSpace;
import android.hardware.HardwareBuffer;
import android.media.Image;
import android.os.Build;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewTreeObserver;
import androidx.annotation.DoNotInline;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import androidx.annotation.VisibleForTesting;
import io.flutter.Log;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Display-only {@link View} presenting {@link Image} frames pushed by Hybrid Composition Frame
 * Packets (used for both the synchronized background layer and interleaved overlay layers).
 */
public class HybridLayerView extends View {
  private static final String TAG = "HybridLayerView";

  // Bound how many consecutive ViewRootImpl frame commits may skip onDraw()
  // (e.g. clipped offscreen) before releasing a retiring Image anyway so
  // ImageReader slots cannot stay pinned indefinitely.
  private static final int MAX_RETIRING_FRAME_COMMIT_REARMS = 3;

  private static final class RetiringEntry {
    final Runnable release;
    boolean supersededByDraw = false;
    int rearms = 0;

    RetiringEntry(@NonNull Runnable release) {
      this.release = release;
    }
  }

  @Nullable private final AccessibilityEventsDelegate accessibilityDelegate;
  @Nullable private Image currentImage;
  @Nullable private Runnable currentRelease;
  private boolean currentDrawn = false;
  @Nullable private Bitmap currentBitmap;
  @VisibleForTesting @Nullable Bitmap wrappedBitmapOverride;
  private int srcOffsetX = 0;
  private int srcOffsetY = 0;
  private final List<RetiringEntry> retiringEntries = new ArrayList<>();

  /**
   * Constructs a new {@link HybridLayerView} with the given context.
   *
   * @param context The Android context.
   */
  public HybridLayerView(@NonNull Context context) {
    this(context, null);
  }

  HybridLayerView(
      @NonNull Context context, @Nullable AccessibilityEventsDelegate accessibilityDelegate) {
    super(context);
    this.accessibilityDelegate = accessibilityDelegate;
    setAlpha(1.0f);
  }

  @NonNull
  private static Runnable releaseAction(@NonNull Image image, @Nullable Runnable releaseCallback) {
    return releaseCallback != null ? releaseCallback : image::close;
  }

  /** Presents {@code image} on the next draw, invoking {@code releaseCallback} once safe. */
  public void setImage(@NonNull Image image, @Nullable Runnable releaseCallback) {
    setImage(image, releaseCallback, /* srcOffsetX=*/ 0, /* srcOffsetY=*/ 0);
  }

  /**
   * Presents {@code image} on the next draw cropped from {@code (srcOffsetX, srcOffsetY)} in the
   * image's full-screen coordinate space, invoking {@code releaseCallback} once safe.
   *
   * @param image The image to display.
   * @param releaseCallback Optional callback invoked once the image is safe to release.
   * @param srcOffsetX Horizontal origin of this view inside {@code image}'s coordinate space.
   * @param srcOffsetY Vertical origin of this view inside {@code image}'s coordinate space.
   */
  public void setImage(
      @NonNull Image image, @Nullable Runnable releaseCallback, int srcOffsetX, int srcOffsetY) {
    if (currentImage == image) {
      if (this.srcOffsetX != srcOffsetX || this.srcOffsetY != srcOffsetY) {
        this.srcOffsetX = srcOffsetX;
        this.srcOffsetY = srcOffsetY;
        invalidate();
      }
      return;
    }
    if (currentImage != null) {
      final Runnable prevRelease = releaseAction(currentImage, currentRelease);
      currentImage = null;
      currentRelease = null;
      if (currentDrawn && Build.VERSION.SDK_INT >= API_LEVELS.API_29 && isHardwareAccelerated()) {
        // Arm FrameCommitCallback BEFORE invalidate() so ViewRootImpl.performDraw() captures it
        // for the traversal that draws the replacement Image into our RenderNode.
        deferReleaseUntilCommit(prevRelease);
      } else {
        prevRelease.run();
      }
    }
    currentImage = image;
    currentRelease = releaseAction(image, releaseCallback);
    currentDrawn = false;
    this.srcOffsetX = srcOffsetX;
    this.srcOffsetY = srcOffsetY;
    invalidate();
  }

  /** Immediately releases the current image and any releases awaiting a frame commit. */
  public void releaseImages() {
    currentBitmap = null;
    srcOffsetX = 0;
    srcOffsetY = 0;
    final Image image = currentImage;
    final Runnable release = currentRelease;
    currentImage = null;
    currentRelease = null;
    currentDrawn = false;
    if (release != null) {
      release.run();
    } else if (image != null) {
      image.close();
    }
    flushPendingCommitReleases();
  }

  private void flushPendingCommitReleases() {
    if (retiringEntries.isEmpty()) {
      return;
    }
    final List<RetiringEntry> toRelease = new ArrayList<>(retiringEntries);
    retiringEntries.clear();
    for (RetiringEntry entry : toRelease) {
      entry.release.run();
    }
  }

  @RequiresApi(API_LEVELS.API_29)
  private void deferReleaseUntilCommit(@NonNull Runnable release) {
    final RetiringEntry entry = new RetiringEntry(release);
    retiringEntries.add(entry);
    armRetiringCommitCallback(entry);
  }

  @RequiresApi(API_LEVELS.API_29)
  private void armRetiringCommitCallback(@NonNull RetiringEntry entry) {
    final Runnable callback =
        () -> {
          if (!retiringEntries.contains(entry)) {
            return;
          }
          if (entry.supersededByDraw || entry.rearms >= MAX_RETIRING_FRAME_COMMIT_REARMS) {
            retiringEntries.remove(entry);
            entry.release.run();
            return;
          }
          entry.rearms++;
          armRetiringCommitCallback(entry);
        };
    if (!registerFrameCommitCallback(callback) && retiringEntries.remove(entry)) {
      entry.release.run();
    }
  }

  @RequiresApi(API_LEVELS.API_29)
  @VisibleForTesting
  boolean registerFrameCommitCallback(@NonNull Runnable callback) {
    if (!isHardwareAccelerated()
        || !isAttachedToWindow()
        || getWindowVisibility() != View.VISIBLE) {
      return false;
    }
    final View rootView = getRootView();
    final ViewTreeObserver vto = rootView != null ? rootView.getViewTreeObserver() : null;
    if (vto == null || !vto.isAlive()) {
      return false;
    }
    Api29Impl.registerFrameCommitCallback(vto, callback);
    return true;
  }

  private void updateBitmapFromImage(@NonNull Image image) {
    if (Build.VERSION.SDK_INT >= API_LEVELS.API_29) {
      currentBitmap = Api29Impl.wrapHardwareBuffer(image, wrappedBitmapOverride);
    } else {
      final Image.Plane[] planes = image.getPlanes();
      if (planes == null || planes.length != 1) {
        currentBitmap = null;
        return;
      }
      final Image.Plane plane = planes[0];
      final int pixelStride = plane.getPixelStride();
      if (pixelStride <= 0) {
        currentBitmap = null;
        return;
      }
      final int desiredWidth = plane.getRowStride() / pixelStride;
      final int desiredHeight = image.getHeight();
      if (desiredWidth <= 0 || desiredHeight <= 0) {
        currentBitmap = null;
        return;
      }
      final ByteBuffer buffer = plane.getBuffer();
      if (buffer == null) {
        currentBitmap = null;
        return;
      }
      if (currentBitmap == null
          || currentBitmap.getWidth() != desiredWidth
          || currentBitmap.getHeight() != desiredHeight) {
        currentBitmap = Bitmap.createBitmap(desiredWidth, desiredHeight, Bitmap.Config.ARGB_8888);
      }
      buffer.rewind();
      final int requiredBytes = currentBitmap.getByteCount();
      if (buffer.remaining() < requiredBytes) {
        Log.w(
            TAG,
            String.format(
                Locale.US,
                "Skipping HybridLayerView plane copy: buffer has %d bytes, expected at least %d",
                buffer.remaining(),
                requiredBytes));
        currentBitmap = null;
        return;
      }
      currentBitmap.copyPixelsFromBuffer(buffer);
    }
  }

  @Override
  protected void onDraw(@NonNull Canvas canvas) {
    super.onDraw(canvas);
    if (currentImage != null && !currentDrawn) {
      updateBitmapFromImage(currentImage);
      currentDrawn = true;
      for (RetiringEntry entry : retiringEntries) {
        entry.supersededByDraw = true;
      }
      final boolean softwareWindowOnApi29Plus =
          Build.VERSION.SDK_INT >= API_LEVELS.API_29
              && isAttachedToWindow()
              && !isHardwareAccelerated();
      if (Build.VERSION.SDK_INT < API_LEVELS.API_29 || softwareWindowOnApi29Plus) {
        if (softwareWindowOnApi29Plus
            && currentBitmap != null
            && Api29Impl.isHardwareBitmap(currentBitmap)) {
          currentBitmap = currentBitmap.copy(Bitmap.Config.ARGB_8888, false);
        }
        flushPendingCommitReleases();
        final Runnable release = currentRelease;
        currentImage = null;
        currentRelease = null;
        currentDrawn = false;
        if (release != null) {
          release.run();
        }
      }
    }
    if (currentBitmap != null) {
      if (Build.VERSION.SDK_INT >= API_LEVELS.API_29
          && !canvas.isHardwareAccelerated()
          && Api29Impl.isHardwareBitmap(currentBitmap)) {
        final Bitmap softwareBitmap = currentBitmap.copy(Bitmap.Config.ARGB_8888, false);
        if (softwareBitmap != null) {
          canvas.drawBitmap(softwareBitmap, -srcOffsetX, -srcOffsetY, null);
        }
        return;
      }
      canvas.drawBitmap(currentBitmap, -srcOffsetX, -srcOffsetY, null);
    }
  }

  @Override
  protected void onWindowVisibilityChanged(int visibility) {
    super.onWindowVisibilityChanged(visibility);
    if (visibility != View.VISIBLE) {
      flushPendingCommitReleases();
    }
  }

  @Override
  protected void onDetachedFromWindow() {
    super.onDetachedFromWindow();
    releaseImages();
  }

  @Override
  public boolean onHoverEvent(@NonNull MotionEvent event) {
    if (accessibilityDelegate != null
        && accessibilityDelegate.onAccessibilityHoverEvent(event, true)) {
      return true;
    }
    return super.onHoverEvent(event);
  }

  @VisibleForTesting
  @Nullable
  Bitmap getCurrentBitmapForTest() {
    return currentBitmap;
  }

  @VisibleForTesting
  int getPendingCommitReleaseCountForTest() {
    return retiringEntries.size();
  }

  /**
   * Isolates API 26+/29+ references ({@link HardwareBuffer}, {@link ColorSpace}, {@link
   * Bitmap.Config#HARDWARE}, and {@link ViewTreeObserver#registerFrameCommitCallback}) so ART's
   * class verifier does not attempt to resolve them when loading {@link HybridLayerView} on older
   * API levels.
   */
  @RequiresApi(API_LEVELS.API_29)
  private static final class Api29Impl {
    @DoNotInline
    static void registerFrameCommitCallback(
        @NonNull ViewTreeObserver viewTreeObserver, @NonNull Runnable callback) {
      viewTreeObserver.registerFrameCommitCallback(callback);
    }

    @DoNotInline
    @Nullable
    static Bitmap wrapHardwareBuffer(@NonNull Image image, @Nullable Bitmap wrappedBitmapOverride) {
      final HardwareBuffer buffer = image.getHardwareBuffer();
      if (buffer == null) {
        return null;
      }
      try {
        if (wrappedBitmapOverride != null) {
          return wrappedBitmapOverride;
        }
        return Bitmap.wrapHardwareBuffer(buffer, ColorSpace.get(ColorSpace.Named.SRGB));
      } finally {
        buffer.close();
      }
    }

    @DoNotInline
    static boolean isHardwareBitmap(@NonNull Bitmap bitmap) {
      return bitmap.getConfig() == Bitmap.Config.HARDWARE;
    }
  }
}
