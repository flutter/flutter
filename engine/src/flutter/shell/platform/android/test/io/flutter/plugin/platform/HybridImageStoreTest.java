// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.platform;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.media.Image;
import android.media.ImageReader;
import android.os.Build;
import android.view.Surface;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.embedding.engine.FlutterOverlaySurface;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.annotation.Config;

@RunWith(AndroidJUnit4.class)
public class HybridImageStoreTest {
  private static final int TEST_WIDTH = 100;
  private static final int TEST_HEIGHT = 200;

  @Test
  public void retireDefersReaderCloseUntilAllAcquiredImagesReleased() {
    final ImageReader reader = mock(ImageReader.class);
    final Surface surface = mock(Surface.class);
    final Image image1 = mock(Image.class);
    final Image image2 = mock(Image.class);
    when(reader.getSurface()).thenReturn(surface);
    when(reader.acquireLatestImage()).thenReturn(image1, image2);

    final HybridImageStore store = new HybridImageStore((w, h) -> reader, /* disableFence= */ true);
    final FlutterOverlaySurface overlay = store.createSurface(TEST_WIDTH, TEST_HEIGHT);
    assertNotNull(overlay);

    final long id1 = store.acquireLatestImage(overlay.getId());
    final long id2 = store.acquireLatestImage(overlay.getId());
    assertTrue(id1 > 0);
    assertTrue(id2 > 0);
    assertEquals(2, store.getPendingImageCount());

    store.retireSurface(overlay.getId());
    assertEquals(0, store.getActiveReaderCount());
    verify(reader, never()).close();

    // Taking and releasing image1 (idempotent double release) still keeps reader open for image2.
    final HybridImageStore.AcquiredImage acquired1 = store.takeImage(id1);
    assertNotNull(acquired1);
    assertNull(store.takeImage(id1));
    acquired1.release();
    acquired1.release();
    verify(image1, times(1)).close();
    verify(reader, never()).close();

    // Releasing image2 via store drops the last reference and closes the reader.
    store.releaseImage(id2);
    verify(image2, times(1)).close();
    verify(reader, times(1)).close();
  }

  @Test
  public void releaseAllClosesPendingImagesAndRetiresReaders() {
    final ImageReader reader = mock(ImageReader.class);
    final Surface surface = mock(Surface.class);
    final Image image = mock(Image.class);
    when(reader.getSurface()).thenReturn(surface);
    when(reader.acquireLatestImage()).thenReturn(image);

    final HybridImageStore store = new HybridImageStore((w, h) -> reader, /* disableFence= */ true);
    final FlutterOverlaySurface overlay = store.createSurface(TEST_WIDTH, TEST_HEIGHT);
    assertNotNull(overlay);
    assertTrue(store.acquireLatestImage(overlay.getId()) > 0);

    store.releaseAll();
    assertEquals(0, store.getActiveReaderCount());
    assertEquals(0, store.getPendingImageCount());
    verify(image, times(1)).close();
    verify(reader, times(1)).close();
  }

  @Test
  @Config(sdk = Build.VERSION_CODES.N)
  public void acquireLatestImageOnApi24SkipsSyncFenceAndLoadsDeclaredMethods() {
    final ImageReader reader = mock(ImageReader.class);
    final Surface surface = mock(Surface.class);
    final Image image = mock(Image.class);
    when(reader.getSurface()).thenReturn(surface);
    when(reader.acquireLatestImage()).thenReturn(image);

    final HybridImageStore store =
        new HybridImageStore((w, h) -> reader, /* disableFence= */ false);
    final FlutterOverlaySurface overlay = store.createSurface(TEST_WIDTH, TEST_HEIGHT);
    assertNotNull(overlay);
    assertTrue(store.acquireLatestImage(overlay.getId()) > 0);
    assertTrue(HybridImageStore.class.getDeclaredMethods().length > 0);
    assertTrue(HybridImageStore.ReaderEntry.class.getDeclaredMethods().length > 0);
    store.releaseAll();
  }
}
