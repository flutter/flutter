// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@Tags(<String>['flutter-test-driver'])
library;

import 'package:file/file.dart';

import '../src/common.dart';
import 'test_data/project.dart';
import 'test_driver.dart';
import 'test_utils.dart';

void main() {
  test('hot restart refreshes the asset manifest after renaming and deleting assets', () async {
    final Directory tempDir = createResolvedTempDirectorySync('hot_restart_assets.');
    final flutter = FlutterRunTestDriver(tempDir);
    addTearDown(() async {
      await flutter.stop();
      tryToDelete(tempDir);
    });
    final Directory assets = tempDir.childDirectory('assets')..createSync();
    final File asset = assets.childFile('original.txt')..writeAsStringSync('hello');
    await _WildcardAssetProject().setUpIn(tempDir);

    flutter.stdout.listen(printOnFailure);
    Future<String> waitForAssetState(Future<void> Function() action) async {
      const marker = 'ASSET STATE: ';
      final Future<String> state = flutter.stdout.firstWhere(
        (String line) => line.contains(marker),
        orElse: () => '',
      );
      await action();
      final String line = await state;
      final int index = line.indexOf(marker);
      return index == -1 ? '' : line.substring(index + marker.length).trim();
    }

    expect(await waitForAssetState(flutter.run), 'original.txt=hello');

    final DateTime modified = asset.lastModifiedSync();
    final File replacement = asset.renameSync(assets.childFile('renamed.txt').path)
      ..writeAsStringSync('updated')
      ..setLastModifiedSync(modified);
    expect(await waitForAssetState(flutter.hotRestart), 'renamed.txt=updated');

    // Move through a distinct path so this works on case-insensitive hosts.
    final File capitalized =
        replacement
            .renameSync(assets.childFile('temp.txt').path)
            .renameSync(assets.childFile('Renamed.txt').path)
          ..setLastModifiedSync(modified);
    expect(await waitForAssetState(flutter.hotRestart), 'Renamed.txt=updated');

    capitalized.deleteSync();
    expect(await waitForAssetState(flutter.hotRestart), 'empty');
  });
}

class _WildcardAssetProject extends Project {
  @override
  final pubspec = '''
name: test
environment:
  sdk: ^3.7.0-0
dependencies:
  flutter:
    sdk: flutter
flutter:
  assets:
    - assets/
''';

  @override
  final main = r'''
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final AssetManifest manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
  final List<String> keys = manifest
      .listAssets()
      .where((String key) => key.startsWith('assets/'))
      .toList()
    ..sort();
  final entries = <String>[
    for (final String key in keys)
      '${key.split('/').last}=${await rootBundle.loadString(key, cache: false)}',
  ];
  print('ASSET STATE: ${entries.isEmpty ? 'empty' : entries.join(', ')}');
  runApp(const SizedBox.shrink());
}
''';
}
