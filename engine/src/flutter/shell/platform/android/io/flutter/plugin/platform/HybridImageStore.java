// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.platform;

import static io.flutter.Build.API_LEVELS;

import android.annotation.SuppressLint;
import android.graphics.PixelFormat;
import android.hardware.HardwareBuffer;
import android.hardware.SyncFence;
import android.media.Image;
import android.media.ImageReader;
import android.os.Build;
import android.view.Surface;
import androidx.annotation.DoNotInline;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import androidx.annotation.VisibleForTesting;
import io.flutter.Log;
import io.flutter.embedding.engine.FlutterOverlaySurface;
import io.flutter.util.TraceSection;
import java.io.IOException;
import java.time.Duration;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Thread-safe store of ref-counted {@link ImageReader}s and acquired {@link Image} handles for
 * unmerged Hybrid Composition Frame Packets.
 *
 * <p>Surfaces are allocated, acquired, and retired directly from the raster thread while acquired
 * images are taken and released on the Android UI thread (or released from raster on packet drop),
 * identified by integer/long IDs so native C++ never holds JNI global references to {@link Image}
 * or {@link ImageReader}.
 */
public class HybridImageStore {
  private static final String TAG = "HybridImageStore";

  // 4 concurrent consumer-held slots (displayed + retiring awaiting FrameCommitCallback +
  // in-flight commit + queued mailbox packet) plus 2 free slots for acquireLatestImage/dequeue.
  @VisibleForTesting static final int MAX_ACQUIRED_IMAGES = 6;
  // Minimum pixel dimension accepted by ImageReader.newInstance.
  private static final int MIN_IMAGE_DIMENSION_PX = 1;
  // Bounded SyncFence wait on 1.raster so a stalled GPU fence cannot wedge teardown.
  @VisibleForTesting static final long SYNC_FENCE_TIMEOUT_MS = 250L;

  /** Acquired {@link Image} paired with an idempotent release callback into its reader. */
  public static final class AcquiredImage {
    /** The acquired {@link Image} instance. */
    @NonNull public final Image image;

    @NonNull private final ReaderEntry reader;
    private final AtomicBoolean released = new AtomicBoolean(false);

    AcquiredImage(@NonNull Image image, @NonNull ReaderEntry reader) {
      this.image = image;
      this.reader = reader;
    }

    /** Releases the acquired image back to its reader. This operation is idempotent. */
    public void release() {
      if (released.compareAndSet(false, true)) {
        reader.releaseImage(image);
      }
    }
  }

  @VisibleForTesting
  interface ReaderFactory {
    @NonNull
    ImageReader create(int width, int height);
  }

  static final class ReaderEntry {
    private final Object lock = new Object();
    @NonNull private final ImageReader imageReader;
    private final Set<Image> openImages = Collections.newSetFromMap(new IdentityHashMap<>());
    // Starts at 1 for store ownership until retire() is called.
    private int refCount = 1;
    private boolean retired = false;
    private boolean closed = false;
    private volatile boolean ignoringFence;

    ReaderEntry(@NonNull ImageReader imageReader, boolean disableFence) {
      this.imageReader = imageReader;
      this.ignoringFence = disableFence;
    }

    @Nullable
    Surface getSurface() {
      synchronized (lock) {
        return (retired || closed) ? null : imageReader.getSurface();
      }
    }

    @Nullable
    Image acquireLatestImage() {
      final Image image;
      synchronized (lock) {
        if (retired || closed) {
          return null;
        }
        try {
          image = imageReader.acquireLatestImage();
        } catch (RuntimeException ex) {
          Log.w(TAG, "Failed to acquire latest image from HybridImageStore", ex);
          return null;
        }
        if (image == null) {
          return null;
        }
        if (openImages.add(image)) {
          refCount++;
        }
      }
      if (!ignoringFence) {
        if (Build.VERSION.SDK_INT >= API_LEVELS.API_33) {
          Api33Impl.waitOnFence(image);
        } else {
          ignoringFence = true;
        }
      }
      return image;
    }

    void releaseImage(@NonNull Image image) {
      synchronized (lock) {
        if (!openImages.remove(image)) {
          return;
        }
        try {
          image.close();
        } catch (RuntimeException ex) {
          Log.w(TAG, "Failed closing HybridImageStore Image", ex);
        }
        refCount--;
        closeIfUnreferencedLocked();
      }
    }

    void retire() {
      synchronized (lock) {
        if (retired) {
          return;
        }
        retired = true;
        refCount--;
        closeIfUnreferencedLocked();
      }
    }

    private void closeIfUnreferencedLocked() {
      if (refCount == 0 && !closed) {
        closed = true;
        try {
          imageReader.close();
        } catch (RuntimeException ex) {
          Log.w(TAG, "Failed closing retired ImageReader", ex);
        }
      }
    }
  }

  private final ReaderFactory readerFactory;
  private final boolean disableFence;
  private final AtomicInteger nextReaderId = new AtomicInteger(0);
  private final AtomicLong nextImageId = new AtomicLong(0);
  private final ConcurrentHashMap<Integer, ReaderEntry> readers = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<Long, AcquiredImage> acquiredImages = new ConcurrentHashMap<>();

  /** Creates a store backed by the platform's default {@link ImageReader} factory. */
  public HybridImageStore() {
    this(HybridImageStore::createDefaultImageReader, false);
  }

  @VisibleForTesting
  HybridImageStore(@NonNull ReaderFactory readerFactory, boolean disableFence) {
    this.readerFactory = readerFactory;
    this.disableFence = disableFence;
  }

  @SuppressLint("WrongConstant")
  @NonNull
  private static ImageReader createDefaultImageReader(int width, int height) {
    final int clampedWidth = Math.max(MIN_IMAGE_DIMENSION_PX, width);
    final int clampedHeight = Math.max(MIN_IMAGE_DIMENSION_PX, height);
    if (clampedWidth != width || clampedHeight != height) {
      Log.w(
          TAG,
          String.format(
              Locale.US,
              "Clamping invalid HybridImageStore dimensions %dx%d to %dx%d",
              width,
              height,
              clampedWidth,
              clampedHeight));
    }
    if (Build.VERSION.SDK_INT >= API_LEVELS.API_29) {
      return Api29Impl.createImageReader(clampedWidth, clampedHeight);
    }
    return ImageReader.newInstance(
        clampedWidth, clampedHeight, PixelFormat.RGBA_8888, MAX_ACQUIRED_IMAGES);
  }

  /**
   * Isolates API 29+ {@link ImageReader} usage-flag creation and {@link HardwareBuffer} constants
   * so ART's class verifier does not resolve them when loading {@link HybridImageStore} on older
   * API levels.
   */
  @RequiresApi(API_LEVELS.API_29)
  private static final class Api29Impl {
    @SuppressLint("WrongConstant")
    @DoNotInline
    @NonNull
    static ImageReader createImageReader(int width, int height) {
      return ImageReader.newInstance(
          width,
          height,
          PixelFormat.RGBA_8888,
          MAX_ACQUIRED_IMAGES,
          HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE | HardwareBuffer.USAGE_GPU_COLOR_OUTPUT);
    }
  }

  /**
   * Isolates API 33+ {@link SyncFence} and {@link Duration} references so ART's class verifier does
   * not attempt to resolve them when loading {@link HybridImageStore} or {@link ReaderEntry} on
   * older API levels.
   */
  @RequiresApi(API_LEVELS.API_33)
  private static final class Api33Impl {
    @DoNotInline
    static void waitOnFence(@NonNull Image image) {
      try (TraceSection trace = TraceSection.scoped("HybridImageStore.waitOnFence");
          SyncFence fence = image.getFence()) {
        if (fence != null && fence.isValid()) {
          if (!fence.await(Duration.ofMillis(SYNC_FENCE_TIMEOUT_MS))) {
            Log.w(
                TAG,
                String.format(
                    Locale.US,
                    "Timed out after %dms waiting on HybridImageStore SyncFence",
                    SYNC_FENCE_TIMEOUT_MS));
          }
        }
      } catch (IOException | RuntimeException ex) {
        Log.w(TAG, "Failed waiting on HybridImageStore SyncFence", ex);
      }
    }
  }

  /** Allocates a new ref-counted {@link ImageReader} surface on any thread. */
  @Nullable
  public FlutterOverlaySurface createSurface(int width, int height) {
    final ImageReader imageReader = readerFactory.create(width, height);
    final ReaderEntry entry = new ReaderEntry(imageReader, disableFence);
    final Surface surface = entry.getSurface();
    if (surface == null) {
      entry.retire();
      return null;
    }
    final int id = nextReaderId.incrementAndGet();
    readers.put(id, entry);
    return new FlutterOverlaySurface(id, surface);
  }

  /** Acquires the latest {@link Image} from {@code readerId}, returning a non-zero image ID. */
  public long acquireLatestImage(int readerId) {
    final ReaderEntry entry = readers.get(readerId);
    if (entry == null) {
      return 0L;
    }
    final Image image = entry.acquireLatestImage();
    if (image == null) {
      return 0L;
    }
    final long imageId = nextImageId.incrementAndGet();
    acquiredImages.put(imageId, new AcquiredImage(image, entry));
    return imageId;
  }

  /** Atomically removes and returns an acquired image for presentation, or {@code null}. */
  @Nullable
  public AcquiredImage takeImage(long imageId) {
    return imageId == 0L ? null : acquiredImages.remove(imageId);
  }

  /** Releases an unpresented acquired image by ID (idempotent). */
  public void releaseImage(long imageId) {
    final AcquiredImage entry = takeImage(imageId);
    if (entry != null) {
      entry.release();
    }
  }

  /** Retires a reader by ID, closing it once all acquired images have been released. */
  public void retireSurface(int readerId) {
    final ReaderEntry entry = readers.remove(readerId);
    if (entry != null) {
      entry.retire();
    }
  }

  /** Releases all unpresented images and retires all remaining readers on engine teardown. */
  public void releaseAll() {
    for (Long imageId : acquiredImages.keySet()) {
      releaseImage(imageId);
    }
    for (Integer readerId : readers.keySet()) {
      retireSurface(readerId);
    }
  }

  @VisibleForTesting
  int getActiveReaderCount() {
    return readers.size();
  }

  @VisibleForTesting
  int getPendingImageCount() {
    return acquiredImages.size();
  }
}
