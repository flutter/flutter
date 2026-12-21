// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// The SDK package allowlist for the flutter, flutter_test, flutter_driver, flutter_localizations,
/// and integration_test packages.
///
/// The goal of the allowlist is to make it more difficult to accidentally add new dependencies
/// to the core SDK packages that users depend on. Any dependencies added to this set can have a
/// large impact on the allowed version solving of a given flutter application because of how
/// the SDK pins to an exact version.
///
/// Before adding a new Dart Team owned dependency to this set, please clear with natebosch@
/// or jakemac53@. For other packages please contact hixie@ or zanderso@.
///
/// You may remove entries from this list at any time, but once removed they must stay removed
/// unless the additions are cleared as described above.
const Set<String> kCorePackageAllowList = <String>{
  // Please keep this list in alphabetical order.
  'async',
  'boolean_selector',
  'characters',
  'clock',
  'code_assets',
  'collection',
  'crypto',
  'fake_async',
  'ffi',
  'file',
  'flutter',
  'flutter_driver',
  'flutter_localizations',
  'flutter_test',
  'fuchsia_remote_debug_protocol',
  'glob',
  'hooks',
  'http',
  'http_parser',
  'icu4x',
  'integration_test',
  'intl4x',
  'leak_tracker',
  'leak_tracker_flutter_testing',
  'leak_tracker_testing',
  'listen',
  'logging',
  'matcher',
  'material_color_utilities',
  'meta',
  'native_toolchain_c',
  'path',
  'platform',
  'process',
  'pub_semver',
  'record_use',
  'sky_engine',
  'source_span',
  'stack_trace',
  'stream_channel',
  'string_scanner',
  'sync_http',
  'term_glyph',
  'test_api',
  'timezone',
  'typed_data',
  'vector_math',
  'vm_service',
  'web',
  'webdriver',
  'yaml',
};
