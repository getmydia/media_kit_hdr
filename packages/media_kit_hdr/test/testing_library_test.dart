// The public testing seam: an app can fake the plugin through
// package:media_kit_hdr/testing.dart alone.

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_hdr/media_kit_hdr.dart';
import 'package:media_kit_hdr/testing.dart';

class _FakeSurface implements HdrSurfacePlatform {
  final detached = <int>[];

  @override
  Future<void> attach(
    int handle,
    int viewId, {
    Rect? rect,
    double? devicePixelRatio,
    List<(String, String)>? options,
  }) async {}

  @override
  Future<void> setRect(int handle, Rect rect, double devicePixelRatio) async {}

  @override
  Future<HdrOutputStart> awaitVideoOutput(int handle) async =>
      HdrOutputStart.started;

  @override
  Future<void> setOption(int handle, String name, String value) async {}

  @override
  Future<void> detach(int handle) async => detached.add(handle);

  @override
  Future<HdrEligibility> eligibility() async => HdrEligibility.unsupported;

  @override
  Future<HdrAppliedTarget?> appliedTarget(int handle) async => null;

  @override
  Stream<HdrDisplayInfo> get display => const Stream.empty();

  @override
  Stream<int> get surfaceLost => const Stream.empty();
}

class _FakePlatformPlayer extends PlatformPlayer {
  _FakePlatformPlayer() : super(configuration: const PlayerConfiguration());

  @override
  Future<int> get handle => Future.value(3);

  @override
  // ignore: must_call_super, the fake has no native player to release.
  Future<void> dispose() async {}
}

void main() {
  test('a controller runs against a fake HdrSurfacePlatform', () async {
    final surface = _FakeSurface();
    final controller = HdrVideoController(
      Player(platformPlayer: _FakePlatformPlayer()),
      platform: surface,
    );
    controller.onViewCreated(1);
    expect(await controller.attach(), HdrAttachResult.attached);
    expect(await controller.awaitVideoOutput(), HdrOutputStart.started);
    await controller.detach();
    expect(surface.detached, [3]);
  });
}
