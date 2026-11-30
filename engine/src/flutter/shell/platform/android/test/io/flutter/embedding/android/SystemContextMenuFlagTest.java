// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.android;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import org.junit.Test;
import org.junit.runner.RunWith;

@RunWith(AndroidJUnit4.class)
public class SystemContextMenuFlagTest {
  private static final String FLAG_KEY = "io.flutter.embedding.android.EnableSystemContextMenu";

  private Context mockContextWithMetadata(Bundle metaData) throws Exception {
    Context mockContext = mock(Context.class);
    PackageManager mockPackageManager = mock(PackageManager.class);
    when(mockContext.getApplicationContext()).thenReturn(mockContext);
    when(mockContext.getPackageManager()).thenReturn(mockPackageManager);
    when(mockContext.getPackageName()).thenReturn("io.flutter.test");

    ApplicationInfo applicationInfo = new ApplicationInfo();
    applicationInfo.metaData = metaData;
    when(mockPackageManager.getApplicationInfo(
            eq("io.flutter.test"), eq(PackageManager.GET_META_DATA)))
        .thenReturn(applicationInfo);
    return mockContext;
  }

  @Test
  public void isEnabled_defaultsToFalseWhenMetadataMissing() throws Exception {
    assertFalse(SystemContextMenuFlag.isEnabled(mockContextWithMetadata(null)));
    assertFalse(SystemContextMenuFlag.isEnabled(mockContextWithMetadata(new Bundle())));
  }

  @Test
  public void isEnabled_respectsManifestBoolean() throws Exception {
    Bundle disabled = new Bundle();
    disabled.putBoolean(FLAG_KEY, false);
    assertFalse(SystemContextMenuFlag.isEnabled(mockContextWithMetadata(disabled)));

    Bundle enabled = new Bundle();
    enabled.putBoolean(FLAG_KEY, true);
    assertTrue(SystemContextMenuFlag.isEnabled(mockContextWithMetadata(enabled)));
  }
}
