// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ui';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

int _nextViewId = 1;

extension on PipelineOwner {
  // ignore: invalid_use_of_protected_member
  bool get needsPaint => nodesNeedingPaint.isNotEmpty;
}

void main() {
  final RendererBinding binding = RenderingFlutterBinding.ensureInitialized();

  _TextureScene buildScene({required int textureId, bool freeze = false}) {
    final flutterView = FakeFlutterView(viewId: _nextViewId++);
    final renderView = RenderView(view: flutterView);
    final owner = PipelineOwner(
      onFlushedPaint: (bool isDirty) {
        if (isDirty) {
          renderView.markNeedsCompositeFrame();
        }
      },
    )..rootNode = renderView;
    binding.rootPipelineOwner.adoptChild(owner);
    binding.addRenderView(renderView);
    renderView.prepareInitialFrame();

    final textureBox = TextureBox(textureId: textureId, freeze: freeze);
    renderView.child = RenderConstrainedBox(
      additionalConstraints: const BoxConstraints.tightFor(width: 100, height: 100),
      child: textureBox,
    );

    // Flush the initial frame so nothing is dirty.
    binding.handleBeginFrame(Duration.zero);
    binding.handleDrawFrame();

    return _TextureScene(flutterView, renderView, owner, textureBox);
  }

  void tearDownScene(RenderView renderView) {
    final PipelineOwner? owner = renderView.owner;
    if (owner != null) {
      binding.rootPipelineOwner.dropChild(owner);
      owner.rootNode = null;
    }
    renderView.child = null;
    binding.removeRenderView(renderView);
  }

  test('TextureBox marks its RenderView for compositing without scheduling a frame', () {
    final _TextureScene scene = buildScene(textureId: 42);
    addTearDown(() => tearDownScene(scene.renderView));

    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(42);
    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isTrue);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('TextureBox ignores frames for other textures', () {
    final _TextureScene scene = buildScene(textureId: 42);
    addTearDown(() => tearDownScene(scene.renderView));

    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(99);
    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('Changing textureId re-targets the handler', () {
    final _TextureScene scene = buildScene(textureId: 1);
    addTearDown(() => tearDownScene(scene.renderView));

    scene.textureBox.textureId = 2;
    // Setting textureId marks the box for paint — drain that frame.
    binding.handleBeginFrame(Duration.zero);
    binding.handleDrawFrame();
    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(1);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(2);
    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isTrue);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('Multiple TextureBoxes sharing an id mark all RenderViews for compositing', () {
    final _TextureScene scene1 = buildScene(textureId: 99);
    addTearDown(() => tearDownScene(scene1.renderView));
    final _TextureScene scene2 = buildScene(textureId: 99);
    addTearDown(() => tearDownScene(scene2.renderView));

    expect(scene1.renderView.needsCompositeFrame, isFalse);
    expect(scene2.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(99);
    expect(scene1.owner.needsPaint, isFalse);
    expect(scene2.owner.needsPaint, isFalse);
    expect(scene1.renderView.needsCompositeFrame, isTrue);
    expect(scene2.renderView.needsCompositeFrame, isTrue);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('handleTextureFrameAvailable triggers a rendered scene end-to-end', () {
    final _TextureScene scene = buildScene(textureId: 100);
    addTearDown(() => tearDownScene(scene.renderView));

    expect(scene.flutterView.renderedScenes, hasLength(1));

    binding.handleBeginFrame(Duration.zero);
    binding.handleDrawFrame();
    expect(scene.flutterView.renderedScenes, hasLength(1));
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(100);
    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isTrue);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleBeginFrame(Duration.zero);
    binding.handleDrawFrame();
    expect(scene.flutterView.renderedScenes, hasLength(2));
    expect(scene.renderView.needsCompositeFrame, isFalse);
  });

  test('TextureBox falls back to markNeedsPaint when rootNode is not a RenderView', () {
    var visualUpdateRequested = false;
    final owner = PipelineOwner(
      onNeedVisualUpdate: () {
        visualUpdateRequested = true;
      },
    );
    final textureBox = TextureBox(textureId: 55);
    final rootLayer = OffsetLayer()..attach(owner);
    owner.rootNode = textureBox;
    textureBox.layout(const BoxConstraints.tightFor(width: 100, height: 100));
    textureBox.scheduleInitialPaint(rootLayer);
    owner.flushCompositingBits();
    owner.flushPaint();
    visualUpdateRequested = false;
    addTearDown(() {
      owner.rootNode = null;
      textureBox.dispose();
    });

    expect(owner.needsPaint, isFalse);

    binding.handleTextureFrameAvailable(55);
    expect(owner.needsPaint, isTrue);
    expect(visualUpdateRequested, isTrue);
  });

  test('TextureBox ignores texture frames when freeze is true', () {
    final _TextureScene scene = buildScene(textureId: 42, freeze: true);
    addTearDown(() => tearDownScene(scene.renderView));

    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(42);
    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    scene.textureBox.freeze = false;
    binding.handleBeginFrame(Duration.zero);
    binding.handleDrawFrame();
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(42);
    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isTrue);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('TextureBox unregisters texture frame callback on detach', () {
    final _TextureScene scene = buildScene(textureId: 42);
    addTearDown(() => tearDownScene(scene.renderView));

    scene.renderView.child = null;
    binding.handleBeginFrame(Duration.zero);
    binding.handleDrawFrame();
    expect(scene.textureBox.attached, isFalse);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);

    binding.handleTextureFrameAvailable(42);
    expect(scene.textureBox.debugNeedsPaint, isFalse);
    expect(scene.owner.needsPaint, isFalse);
    expect(scene.renderView.needsCompositeFrame, isFalse);
    expect(binding.hasScheduledFrame, isFalse);
  });

  test('addTextureFrameAvailableCallback / removeTextureFrameAvailableCallback', () {
    final received = <int>[];
    void handler(int id) => received.add(id);

    binding.addTextureFrameAvailableCallback(handler);
    binding.handleTextureFrameAvailable(7);
    binding.handleTextureFrameAvailable(11);
    expect(received, <int>[7, 11]);

    binding.removeTextureFrameAvailableCallback(handler);
    binding.handleTextureFrameAvailable(13);
    expect(received, <int>[7, 11]);
  });

  test('PipelineOwner.needsPaint reflects dirty state', () {
    final flutterView = FakeFlutterView(viewId: _nextViewId++);
    final renderView = RenderView(view: flutterView);
    final owner = PipelineOwner()..rootNode = renderView;
    binding.rootPipelineOwner.adoptChild(owner);
    binding.addRenderView(renderView);
    addTearDown(() {
      binding.removeRenderView(renderView);
      binding.rootPipelineOwner.dropChild(owner);
      owner.rootNode = null;
    });
    renderView.prepareInitialFrame();

    expect(owner.needsPaint, isTrue);

    binding.handleBeginFrame(Duration.zero);
    binding.handleDrawFrame();
    expect(owner.needsPaint, isFalse);

    renderView.markNeedsPaint();
    expect(owner.needsPaint, isTrue);

    binding.handleBeginFrame(Duration.zero);
    binding.handleDrawFrame();
    expect(owner.needsPaint, isFalse);
  });
}

class _TextureScene {
  _TextureScene(this.flutterView, this.renderView, this.owner, this.textureBox);
  final FakeFlutterView flutterView;
  final RenderView renderView;
  final PipelineOwner owner;
  final TextureBox textureBox;
}

class FakeFlutterView extends Fake implements FlutterView {
  FakeFlutterView({
    this.viewId = 100,
    this.devicePixelRatio = 2.5,
    this.physicalSize = const Size(400, 600),
    this.padding = FakeViewPadding.zero,
  });

  @override
  final int viewId;
  @override
  double devicePixelRatio;
  @override
  Size physicalSize;
  @override
  ViewConstraints get physicalConstraints => ViewConstraints.tight(physicalSize);
  @override
  ViewPadding padding;
  @override
  PlatformDispatcher get platformDispatcher => PlatformDispatcher.instance;

  List<Scene> renderedScenes = <Scene>[];

  @override
  void render(Scene scene, {Size? size}) {
    renderedScenes.add(scene);
  }
}
