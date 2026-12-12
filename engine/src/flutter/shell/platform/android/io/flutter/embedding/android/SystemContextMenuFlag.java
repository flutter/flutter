// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.android;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.pm.PackageManager.NameNotFoundException;
import android.os.Bundle;
import androidx.annotation.NonNull;
import io.flutter.Log;

/**
 * Checks whether the application manifest opts in to Android's system floating context menu on
 * Android 17 (API level 37) and above.
 */
class SystemContextMenuFlag {
  private static final String TAG = "SystemContextMenuFlag";
  private static final boolean DEFAULT = false;
  private static final String ENABLE_SYSTEM_CONTEXT_MENU =
      "io.flutter.embedding.android.EnableSystemContextMenu";

  static boolean isEnabled(@NonNull Context context) {
    final Context appContext = context.getApplicationContext();
    if (appContext == null) {
      return DEFAULT;
    }
    final PackageManager packageManager = appContext.getPackageManager();
    if (packageManager == null) {
      return DEFAULT;
    }
    Bundle metaData = null;
    try {
      ApplicationInfo applicationInfo =
          packageManager.getApplicationInfo(
              appContext.getPackageName(), PackageManager.GET_META_DATA);
      metaData = applicationInfo != null ? applicationInfo.metaData : null;
    } catch (NameNotFoundException ex) {
      Log.e(TAG, "Could not get metadata", ex);
    }
    return metaData != null ? metaData.getBoolean(ENABLE_SYSTEM_CONTEXT_MENU, DEFAULT) : DEFAULT;
  }
}
