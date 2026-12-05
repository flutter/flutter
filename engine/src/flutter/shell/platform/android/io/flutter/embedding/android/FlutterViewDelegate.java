// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.android;

import android.app.Activity;
import android.content.Context;
import android.graphics.Rect;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import androidx.annotation.RequiresApi;
import androidx.annotation.VisibleForTesting;
import io.flutter.Build;
import io.flutter.util.ViewUtils;
import java.util.Collections;
import java.util.List;

/**
 * A delegate class that performs the task of retrieving the bounding rect values. Logic that is
 * independent of the engine, or that tests must access in the absence of an engine, shall reside
 * within this class.
 */
public class FlutterViewDelegate {
  /**
   * Return the WindowInsets object for the provided Context. A Context will only have a window if
   * it is an instance of Activity. If context does not have a window, or it is not an activity,
   * this method will return null. Otherwise, this method will return the WindowInsets for the
   * provided activity's window.
   */
  @VisibleForTesting
  public WindowInsets getWindowInsets(Context context) {
    Activity activity = ViewUtils.getActivity(context);
    if (activity == null) {
      return null;
    }
    Window window = activity.getWindow();
    if (window == null) {
      return null;
    }
    return window.getDecorView().getRootWindowInsets();
  }

  @RequiresApi(api = Build.API_LEVELS.API_35)
  public List<Rect> getCaptionBarInsets(Context context) {
    WindowInsets insets = getWindowInsets(context);
    if (insets == null) {
      return Collections.emptyList();
    }
    return insets.getBoundingRects(WindowInsets.Type.captionBar());
  }

  /** Returns the top padding needed for the caption bar in the view's coordinates. */
  @RequiresApi(api = Build.API_LEVELS.API_35)
  int getCaptionBarTopPadding(View view) {
    List<Rect> boundingRects = getCaptionBarInsets(view.getContext());
    if (boundingRects.isEmpty()) {
      return 0;
    }

    // The root insets are in window coordinates. A freeform window can already lay out
    // the view below the caption bar.
    int[] locationInWindow = new int[2];
    view.getLocationInWindow(locationInWindow);
    int topPadding = 0;
    for (Rect rect : boundingRects) {
      topPadding = Math.max(topPadding, rect.bottom - locationInWindow[1]);
    }
    return topPadding;
  }
}
