// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// NOTE: originally from package:devtools_app_shared

import 'url.dart';

Map<String, String> loadQueryParams() => <String, String>{};

/// Gets the URL from the browser.
///
/// Returns null for non-web platforms.
String? getWebUrl() => null;

/// Performs a web redirect using window.location.replace().
///
/// No-op for non-web platforms.
void webRedirect(String url) {}

/// Updates the query parameter with [key] to the new [value], and optionally
/// reloads the page when [reload] is true.
///
/// No-op for non-web platforms.
void updateQueryParameter(String key, String? value, {bool reload = false}) {}

String readPlatformUrlFragment() => Uri.base.fragment;

Uri readPlatformBaseUri() => Uri.base;

Stream<String>? get platformUrlFragmentChanges => null;

void reloadPlatformWindow() {}

bool replacePlatformUrl(Uri updatedUri) => false;

int? readPlatformInitialLiveRevision() => null;

Future<int?> hotReloadPlatformLiveModules({
  required String expectedScaffoldStream,
  required int sinceRevision,
}) async => null;

Future<LiveSyncResult> triggerPlatformLiveSync() async =>
    (compileSuccess: true, errorMessage: null);
