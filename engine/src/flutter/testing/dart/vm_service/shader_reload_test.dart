// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:developer' as developer;
import 'dart:io' show File, Platform;
import 'dart:typed_data';
import 'dart:ui';

import 'package:path/path.dart' as path;
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart' as vms;
import 'package:vm_service/vm_service_io.dart';

import '../impeller_enabled.dart';

Future<void> _performReload(String assetKey) async {
  final developer.ServiceProtocolInfo info = await developer.Service.getInfo();
  vms.VmService? vmService;

  try {
    if (info.serverUri == null) {
      fail('This test must not be run with --disable-vm-service.');
    }

    vmService = await vmServiceConnectUri(
      'ws://localhost:${info.serverUri!.port}${info.serverUri!.path}ws',
    );
    final vms.VM vm = await vmService.getVM();

    expect(vm.isolates!.isNotEmpty, true);
    for (final vms.IsolateRef isolateRef in vm.isolates!) {
      final vms.Response response = await vmService.callServiceExtension(
        'ext.ui.window.reinitializeShader',
        isolateId: isolateRef.id,
        args: <String, Object>{'assetKey': assetKey},
      );
      expect(response.type == 'Success', true);
    }
  } finally {
    await vmService?.dispose();
  }
}

void main() {
  test('simple iplr shader can be re-initialized', () async {
    if (impellerEnabled) {
      // Needs https://github.com/flutter/flutter/issues/129659
      return;
    }
    FragmentShader? shader;
    try {
      final FragmentProgram program = await FragmentProgram.fromAsset('functions.frag.iplr');
      shader = program.fragmentShader()..setFloat(0, 1.0);
      _use(shader);
      await _performReload('functions.frag.iplr');
    } finally {
      shader?.dispose();
    }
  });

  test('reorder uniforms', () async {
    if (impellerEnabled) {
      // Needs https://github.com/flutter/flutter/issues/129659
      return;
    }
    final testAssetName =
        'test_reorder_uniforms_${DateTime.now().millisecondsSinceEpoch}.frag.iplr';
    final String buildDir = Platform.environment['FLUTTER_BUILD_DIRECTORY']!;
    final String assetsDir = path.join(buildDir, 'gen/flutter/lib/ui/assets');
    final String shaderSrcA = path.join(assetsDir, 'uniforms.frag.iplr');
    final String shaderSrcB = path.join(assetsDir, 'uniforms_reordered.frag.iplr');
    final String shaderSrcC = path.join(assetsDir, testAssetName);

    final fileC = File(shaderSrcC);
    final Uint8List sourceA = File(shaderSrcA).readAsBytesSync();
    final Uint8List sourceB = File(shaderSrcB).readAsBytesSync();

    await _deleteAndWrite(fileC, sourceA);

    try {
      final FragmentProgram program = await FragmentProgram.fromAsset(testAssetName);
      final FragmentShader shader = program.fragmentShader();
      final UniformFloatSlot slot = shader.getUniformFloat('iVec2Uniform');
      expect(slot.shaderIndex, 1);

      await _deleteAndWrite(fileC, sourceB);
      await _performReload(testAssetName);
      expect(slot.shaderIndex, 5);
    } finally {
      if (fileC.existsSync()) {
        fileC.deleteSync();
      }
    }
  });

  test('insert uniforms', () async {
    if (impellerEnabled) {
      // Needs https://github.com/flutter/flutter/issues/129659
      return;
    }
    final testAssetName = 'test_insert_uniforms_${DateTime.now().millisecondsSinceEpoch}.frag.iplr';
    final String buildDir = Platform.environment['FLUTTER_BUILD_DIRECTORY']!;
    final String assetsDir = path.join(buildDir, 'gen/flutter/lib/ui/assets');
    final String shaderSrcA = path.join(assetsDir, 'uniforms.frag.iplr');
    final String shaderSrcB = path.join(assetsDir, 'uniforms_inserted.frag.iplr');
    final String shaderSrcC = path.join(assetsDir, testAssetName);

    final fileC = File(shaderSrcC);
    final Uint8List sourceA = File(shaderSrcA).readAsBytesSync();
    final Uint8List sourceB = File(shaderSrcB).readAsBytesSync();

    await _deleteAndWrite(fileC, sourceA);

    try {
      final FragmentProgram program = await FragmentProgram.fromAsset(testAssetName);
      final FragmentShader shader = program.fragmentShader();
      final UniformFloatSlot slot = shader.getUniformFloat('iMat2Uniform', 3);
      expect(slot.shaderIndex, 6);

      await _deleteAndWrite(fileC, sourceB);
      await _performReload(testAssetName);
      expect(slot.shaderIndex, 7);
      // Make sure there is no crash here.
      slot.set(1.0);
    } finally {
      if (fileC.existsSync()) {
        fileC.deleteSync();
      }
    }
  });

  test('rename uniforms', () async {
    if (impellerEnabled) {
      // Needs https://github.com/flutter/flutter/issues/129659
      return;
    }
    final testAssetName = 'test_rename_uniforms_${DateTime.now().millisecondsSinceEpoch}.frag.iplr';
    final String buildDir = Platform.environment['FLUTTER_BUILD_DIRECTORY']!;
    final String assetsDir = path.join(buildDir, 'gen/flutter/lib/ui/assets');
    final String shaderSrcA = path.join(assetsDir, 'uniforms.frag.iplr');
    final String shaderSrcB = path.join(assetsDir, 'uniforms_renamed.frag.iplr');
    final String shaderSrcC = path.join(assetsDir, testAssetName);

    final fileC = File(shaderSrcC);
    final Uint8List sourceA = File(shaderSrcA).readAsBytesSync();
    final Uint8List sourceB = File(shaderSrcB).readAsBytesSync();

    await _deleteAndWrite(fileC, sourceA);

    try {
      final FragmentProgram program = await FragmentProgram.fromAsset(testAssetName);
      final FragmentShader shader = program.fragmentShader();
      final UniformFloatSlot slotA = shader.getUniformFloat('iFloatUniform');
      slotA.set(1.0);

      await _deleteAndWrite(fileC, sourceB);
      await _performReload(testAssetName);

      // iFloatUniform is gone, so its slot must not write into whichever
      // uniform is at its old index now. Writing to it does nothing.
      expect(slotA.shaderIndex, -1);
      slotA.set(1.0);

      final UniformFloatSlot slotB = shader.getUniformFloat('iFloatUniformRenamed');
      // Make sure this doesn't break.
      slotB.set(0.0);

      // Renaming the uniform back points the old slot at it again.
      await _deleteAndWrite(fileC, sourceA);
      await _performReload(testAssetName);
      expect(slotA.shaderIndex, 0);
      expect(slotB.shaderIndex, -1);
    } finally {
      if (fileC.existsSync()) {
        fileC.deleteSync();
      }
    }
  });

  test('reorder samplers', () async {
    if (impellerEnabled) {
      // Needs https://github.com/flutter/flutter/issues/129659
      return;
    }
    final testAssetName =
        'test_reorder_samplers_${DateTime.now().millisecondsSinceEpoch}.frag.iplr';
    final String buildDir = Platform.environment['FLUTTER_BUILD_DIRECTORY']!;
    final String assetsDir = path.join(buildDir, 'gen/flutter/lib/ui/assets');
    final String shaderSrcA = path.join(assetsDir, 'double_sampler.frag.iplr');
    final String shaderSrcB = path.join(assetsDir, 'double_sampler_swapped.frag.iplr');
    final String shaderSrcC = path.join(assetsDir, testAssetName);

    final fileC = File(shaderSrcC);
    final Uint8List sourceA = File(shaderSrcA).readAsBytesSync();
    final Uint8List sourceB = File(shaderSrcB).readAsBytesSync();

    await _deleteAndWrite(fileC, sourceA);

    try {
      final FragmentProgram program = await FragmentProgram.fromAsset(testAssetName);
      final FragmentShader shader = program.fragmentShader();
      final ImageSamplerSlot slot = shader.getImageSampler('tex_a');
      expect(slot.shaderIndex, 0);

      await _deleteAndWrite(fileC, sourceB);
      await _performReload(testAssetName);
      expect(slot.shaderIndex, 1);
    } finally {
      if (fileC.existsSync()) {
        fileC.deleteSync();
      }
    }
  });

  test('remove samplers', () async {
    if (impellerEnabled) {
      // Needs https://github.com/flutter/flutter/issues/129659
      return;
    }
    final testAssetName = 'test_remove_samplers_${DateTime.now().millisecondsSinceEpoch}.frag.iplr';
    final String buildDir = Platform.environment['FLUTTER_BUILD_DIRECTORY']!;
    final String assetsDir = path.join(buildDir, 'gen/flutter/lib/ui/assets');
    final String shaderSrcA = path.join(assetsDir, 'double_sampler.frag.iplr');
    final String shaderSrcB = path.join(assetsDir, 'blue_green_sampler.frag.iplr');
    final String shaderSrcC = path.join(assetsDir, testAssetName);

    final fileC = File(shaderSrcC);
    final Uint8List sourceA = File(shaderSrcA).readAsBytesSync();
    final Uint8List sourceB = File(shaderSrcB).readAsBytesSync();

    await _deleteAndWrite(fileC, sourceA);

    try {
      final FragmentProgram program = await FragmentProgram.fromAsset(testAssetName);
      final FragmentShader shaderA = program.fragmentShader();
      final FragmentShader shaderB = program.fragmentShader();
      final ImageSamplerSlot slotA = shaderA.getImageSampler('tex_a');
      final ImageSamplerSlot slotB = shaderB.getImageSampler('tex_b');
      expect(slotA.shaderIndex, 0);
      expect(slotB.shaderIndex, 1);

      // The new shader has neither sampler. The reload must not fail, and it
      // must still update the shaders after the first one.
      await _deleteAndWrite(fileC, sourceB);
      await _performReload(testAssetName);
      expect(slotA.shaderIndex, -1);
      expect(slotB.shaderIndex, -1);

      // Setting a removed sampler does nothing.
      final Image image = await _createImage();
      slotA.set(image);
      image.dispose();

      // Bringing the samplers back points the slots at them again.
      await _deleteAndWrite(fileC, sourceA);
      await _performReload(testAssetName);
      expect(slotA.shaderIndex, 0);
      expect(slotB.shaderIndex, 1);
    } finally {
      if (fileC.existsSync()) {
        fileC.deleteSync();
      }
    }
  });

  test('shrink a uniform array', () async {
    if (impellerEnabled) {
      // Needs https://github.com/flutter/flutter/issues/129659
      return;
    }
    final testAssetName =
        'test_shrink_uniform_array_${DateTime.now().millisecondsSinceEpoch}.frag.iplr';
    final String buildDir = Platform.environment['FLUTTER_BUILD_DIRECTORY']!;
    final String assetsDir = path.join(buildDir, 'gen/flutter/lib/ui/assets');
    final String shaderSrcA = path.join(assetsDir, 'hot_reload_uniform_array.frag.iplr');
    final String shaderSrcB = path.join(assetsDir, 'hot_reload_uniform_array_shrunk.frag.iplr');
    final String shaderSrcC = path.join(assetsDir, testAssetName);

    final fileC = File(shaderSrcC);
    final Uint8List sourceA = File(shaderSrcA).readAsBytesSync();
    final Uint8List sourceB = File(shaderSrcB).readAsBytesSync();

    await _deleteAndWrite(fileC, sourceA);

    try {
      final FragmentProgram program = await FragmentProgram.fromAsset(testAssetName);
      final FragmentShader shader = program.fragmentShader();
      final UniformArray<UniformFloatSlot> values = shader.getUniformFloatArray('uValues');
      final UniformFloatSlot after = shader.getUniformFloat('uAfter');
      expect(values[1].shaderIndex, 1);
      expect(values[3].shaderIndex, 3);
      expect(after.shaderIndex, 4);

      await _deleteAndWrite(fileC, sourceB);
      await _performReload(testAssetName);
      expect(values[1].shaderIndex, 1);
      // uValues has no fourth element anymore, and uAfter now starts at 2.
      // The slot must not point into uAfter, and writing to it does nothing.
      expect(values[3].shaderIndex, -1);
      values[3].set(1.0);
      expect(after.shaderIndex, 2);

      // Growing the array back points the slot at its element again.
      await _deleteAndWrite(fileC, sourceA);
      await _performReload(testAssetName);
      expect(values[3].shaderIndex, 3);
      expect(after.shaderIndex, 4);
    } finally {
      if (fileC.existsSync()) {
        fileC.deleteSync();
      }
    }
  });
}

void _use(Shader shader) {}

Future<Image> _createImage() async {
  final recorder = PictureRecorder();
  Canvas(recorder).drawPaint(Paint());
  final Picture picture = recorder.endRecording();
  final Image image = await picture.toImage(1, 1);
  picture.dispose();
  return image;
}

/// Delete the file first, if it exists, to ensure the engine doesn't attempt
/// to read a memory-mapped file that is actively being truncated and written to.
Future<void> _deleteAndWrite(File file, Uint8List bytes) async {
  if (file.existsSync()) {
    file.deleteSync();
  }
  file.writeAsBytesSync(bytes, flush: true);
  // Allow time for the macOS file system metadata caching to settle.
  // Otherwise, the engine's subsequent `fstat` may read a `0` st_size
  // or `openat` may fail entirely due to APFS asynchronous directory updates.
  //
  // renameSync() was tried but it was not sufficient to fix the issue.
  await Future<void>.delayed(const Duration(milliseconds: 100));
}
