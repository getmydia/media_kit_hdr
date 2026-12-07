// HdrVideoController's attach and detach against a scripted plugin: a detach
// must cancel whatever attach is still waiting, and must not wait forever on
// a native reply. The Linux cases drive the controller's rect and the
// plugin's `surfaceLost` directly, with no widget.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_hdr/media_kit_hdr.dart';
import 'package:media_kit_hdr/src/surface_platform.dart';

class _Surface implements HdrSurfacePlatform {
  /// Completes [attach] when set; otherwise it returns at once.
  Completer<void>? attachGate;

  /// Completes [detach] when set; otherwise it returns at once.
  Completer<void>? detachGate;

  /// Thrown by [attach] when set, after recording the call.
  Object? attachError;

  /// What [awaitVideoOutput] answers.
  HdrOutputStart start = HdrOutputStart.started;

  final setOptions = <(int, String, String)>[];
  final detached = <int>[];
  final attached = <int>[];
  final attaches = <(int, int, Rect?, double?)>[];
  final attachOptionLists = <List<(String, String)>?>[];
  final rects = <(int, Rect, double)>[];

  /// Live subscriptions to [surfaceLost].
  int lostListeners = 0;

  // ignore: close_sinks
  final lostEvents = StreamController<int>.broadcast();

  @override
  Future<void> attach(
    int handle,
    int viewId, {
    Rect? rect,
    double? devicePixelRatio,
    List<(String, String)>? options,
  }) async {
    attached.add(handle);
    attaches.add((handle, viewId, rect, devicePixelRatio));
    attachOptionLists.add(options);
    await attachGate?.future;
    final error = attachError;
    if (error != null) throw error;
  }

  @override
  Future<HdrOutputStart> awaitVideoOutput(int handle) async => start;

  @override
  Future<void> setOption(int handle, String name, String value) async {
    setOptions.add((handle, name, value));
  }

  @override
  Future<void> detach(int handle) async {
    detached.add(handle);
    await detachGate?.future;
  }

  @override
  Future<HdrEligibility> eligibility() async => HdrEligibility.unsupported;

  @override
  Stream<HdrDisplayInfo> get display => const Stream.empty();

  @override
  Future<void> setRect(int handle, Rect rect, double devicePixelRatio) async {
    rects.add((handle, rect, devicePixelRatio));
  }

  @override
  Future<HdrAppliedTarget?> appliedTarget(int handle) async => null;

  @override
  Stream<int> get surfaceLost => Stream<int>.multi((controller) {
        lostListeners++;
        final sub = lostEvents.stream.listen(controller.add);
        controller.onCancel = () {
          lostListeners--;
          return sub.cancel();
        };
      }, isBroadcast: true);
}

class _Player extends PlatformPlayer {
  _Player({int? handle}) : super(configuration: const PlayerConfiguration()) {
    if (handle != null) _handle.complete(handle);
  }

  final _handle = Completer<int>();

  /// Set once something asked for the handle.
  bool handleRequested = false;

  @override
  Future<int> get handle {
    handleRequested = true;
    return _handle.future;
  }

  /// Reports [params] the way mpv's `video-params` observer would.
  void emitVideoParams(VideoParams params) => videoParamsController.add(params);

  @override
  // ignore: must_call_super, the fake has no native player to release.
  Future<void> dispose() async {}
}

HdrVideoController _controller(
  _Surface surface, {
  int? handle,
  List<(String, String)>? attachOptions,
}) =>
    HdrVideoController(
      Player(platformPlayer: _Player(handle: handle)),
      attachOptions: attachOptions,
      platform: surface,
    );

/// The view the controller waits for: macOS and iOS get a platform view id.
void _viewCreated(HdrVideoController controller) => controller.onViewCreated(1);

/// Linux, with no platform view: the box's first rect stands in for it.
void _onLinux() {
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

_Player _playerOf(HdrVideoController c) => c.player.platform! as _Player;

void main() {
  testWidgets('detach cancels an attach still waiting for the player handle', (
    tester,
  ) async {
    final surface = _Surface();
    final controller = _controller(surface);
    _viewCreated(controller);

    HdrAttachResult? attached;
    unawaited(controller.attach().then((v) => attached = v));
    await tester.pump();
    expect(attached, isNull, reason: 'the handle has not resolved');
    expect(
      _playerOf(controller).handleRequested,
      isTrue,
      reason: 'attach is past the view and waiting on the handle',
    );

    await controller.detach();
    await tester.pump();

    expect(attached, HdrAttachResult.cancelled);
    expect(surface.detached, isEmpty, reason: 'nothing was attached');
  });

  testWidgets('a detach during the native attach sends no panscan', (
    tester,
  ) async {
    final surface = _Surface()..attachGate = Completer<void>();
    final controller = _controller(surface, handle: 5);
    _viewCreated(controller);

    HdrAttachResult? attached;
    unawaited(controller.attach().then((v) => attached = v));
    await tester.pump();
    final detaching = controller.detach();
    await tester.pump();
    surface.attachGate!.complete();
    await tester.pump();
    await detaching;

    expect(attached, HdrAttachResult.cancelled);
    expect(surface.detached, [5]);
    expect(
      surface.setOptions,
      isEmpty,
      reason: 'panscan must not follow a detach to a handle on its way out',
    );
  });

  testWidgets('an attach that completes sends the initial panscan', (
    tester,
  ) async {
    final surface = _Surface();
    final controller = _controller(surface, handle: 6);
    _viewCreated(controller);
    controller.setFit(HdrVideoFit.contain);

    expect(await controller.attach(), HdrAttachResult.attached);
    await tester.pump();

    expect(surface.setOptions, [(6, 'panscan', '0.0')]);
  });

  testWidgets('setFit after attach sends panscan once per change', (
    tester,
  ) async {
    final surface = _Surface();
    final controller = _controller(surface, handle: 6);
    _viewCreated(controller);
    expect(await controller.attach(), HdrAttachResult.attached);
    await tester.pump();
    surface.setOptions.clear();

    controller.setFit(HdrVideoFit.cover);
    controller.setFit(HdrVideoFit.cover);
    await tester.pump();

    expect(surface.setOptions, [(6, 'panscan', '1.0')]);
  });

  testWidgets('detach completes when the native reply never arrives', (
    tester,
  ) async {
    final surface = _Surface()..detachGate = Completer<void>();
    final controller = _controller(surface, handle: 7);
    _viewCreated(controller);
    expect(await controller.attach(), HdrAttachResult.attached);

    var done = false;
    unawaited(controller.detach().then((_) => done = true));
    // The plugin's queue may hold an awaitVideoOutput (2 s) ahead of the
    // detach's own poll (3 s): giving up sooner would let the player be
    // disposed while the queue still reads its handle.
    await tester.pump(const Duration(seconds: 6));
    expect(done, isFalse, reason: 'the queue may take its full 2 + 3 s');

    await tester.pump(const Duration(seconds: 2));
    expect(done, isTrue);
  });

  group('target-colorspace-hint follows the source gamma', () {
    Future<(HdrVideoController, _Surface, _Player)> attached(
      WidgetTester tester,
    ) async {
      final surface = _Surface();
      final controller = _controller(surface, handle: 9);
      _viewCreated(controller);
      expect(await controller.attach(), HdrAttachResult.attached);
      await tester.pump();
      surface.setOptions.clear();
      return (controller, surface, _playerOf(controller));
    }

    Future<void> report(WidgetTester tester, _Player p, String gamma) async {
      p.emitVideoParams(VideoParams(gamma: gamma));
      await tester.pump();
    }

    testWidgets('SDR keeps the attach value and sends nothing', (tester) async {
      final (_, surface, p) = await attached(tester);
      await report(tester, p, 'bt.1886');
      expect(surface.setOptions, isEmpty);
    });

    testWidgets('pq -> yes, bt.1886 -> no, auto ignored', (tester) async {
      final (_, surface, p) = await attached(tester);
      await report(tester, p, 'pq');
      await report(tester, p, 'auto');
      await report(tester, p, 'bt.1886');
      expect(surface.setOptions, [
        (9, 'target-colorspace-hint', 'yes'),
        (9, 'target-colorspace-hint', 'no'),
      ]);
    });

    testWidgets('PQ turns it on once, and SDR after it turns it off', (
      tester,
    ) async {
      final (_, surface, p) = await attached(tester);
      await report(tester, p, 'pq');
      await report(tester, p, 'pq');
      await report(tester, p, 'srgb');
      expect(surface.setOptions, [
        (9, 'target-colorspace-hint', 'yes'),
        (9, 'target-colorspace-hint', 'no'),
      ]);
    });

    testWidgets('an unknown gamma changes nothing', (tester) async {
      final (_, surface, p) = await attached(tester);
      await report(tester, p, 'auto');
      expect(surface.setOptions, isEmpty);
    });

    testWidgets('nothing is sent after a detach', (tester) async {
      final (controller, surface, p) = await attached(tester);
      await controller.detach();
      await report(tester, p, 'hlg');
      expect(surface.setOptions, isEmpty);
    });
  });

  testWidgets(
      'an attach with no native reply gives up, so playback can fall '
      'back', (tester) async {
    final surface = _Surface()..attachGate = Completer<void>();
    final controller = _controller(surface, handle: 8);
    _viewCreated(controller);

    HdrAttachResult? attached;
    unawaited(controller.attach().then((v) => attached = v));
    await tester.pump(const Duration(seconds: 4));
    expect(attached, isNull);
    expect(surface.attached, [8], reason: 'the native attach was sent');

    await tester.pump(const Duration(seconds: 2));
    expect(attached, HdrAttachResult.unavailable);
    expect(surface.setOptions, isEmpty);
  });

  testWidgets('a write mpv refused reads as refused', (tester) async {
    final surface = _Surface()
      ..attachError = PlatformException(
        code: attachRefusedCode,
        message: 'attach: mpv refused gpu-api=nonexistent (error -7)',
      );
    final controller = _controller(surface, handle: 10);
    _viewCreated(controller);

    expect(await controller.attach(), HdrAttachResult.refused);
  });

  testWidgets(
    'attach returns refused when attach-failed arrives after a racing detach',
    (tester) async {
      final surface = _Surface()
        ..attachGate = Completer<void>()
        ..attachError = PlatformException(code: attachRefusedCode);
      final controller = _controller(surface, handle: 5);
      _viewCreated(controller);

      HdrAttachResult? attached;
      unawaited(controller.attach().then((v) => attached = v));
      await tester.pump();
      final detaching = controller.detach();
      await tester.pump();
      surface.attachGate!.complete();
      await tester.pump();
      await detaching;

      expect(attached, HdrAttachResult.refused);
    },
  );

  testWidgets('a plugin failure outside mpv is not a refusal', (tester) async {
    for (final code in [hostFailedCode, windowGoneCode, 'unavailable', 'bad']) {
      final surface = _Surface()..attachError = PlatformException(code: code);
      final controller = _controller(surface, handle: 11);
      _viewCreated(controller);

      expect(
        await controller.attach(),
        HdrAttachResult.unavailable,
        reason: code,
      );
    }
  });

  testWidgets('a MissingPluginException reads as unavailable', (tester) async {
    final surface = _Surface()..attachError = MissingPluginException();
    final controller = _controller(surface, handle: 14);
    _viewCreated(controller);

    expect(await controller.attach(), HdrAttachResult.unavailable);
  });

  testWidgets('a missing plugin reads as unavailable, not as an escape', (
    tester,
  ) async {
    // The real channel with no native handler registered, as on a platform
    // whose runner has no plugin: invokeMethod throws MissingPluginException.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('media_kit_hdr/surface'),
      null,
    );
    final controller = HdrVideoController(
      Player(platformPlayer: _Player(handle: 13)),
    );
    _viewCreated(controller);

    // Real async: the method channel's round trip does not complete under
    // the test's fake clock.
    final attached = await tester.runAsync(controller.attach);
    expect(attached, HdrAttachResult.unavailable);
  });

  testWidgets('a platform view that never appears reads as unavailable', (
    tester,
  ) async {
    final controller = _controller(_Surface(), handle: 12);

    HdrAttachResult? attached;
    unawaited(controller.attach().then((v) => attached = v));
    await tester.pump(const Duration(seconds: 6));
    expect(attached, HdrAttachResult.unavailable);
  });

  testWidgets('on Windows an attach needs no surface widget on screen', (
    tester,
  ) async {
    // A playback started while minimized never builds the surface; there is
    // no view to wait for anyway.
    final surface = _Surface();
    final controller = _controller(surface, handle: 13);

    expect(await controller.attach(), HdrAttachResult.attached);
    expect(surface.attached, [13]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('attachOptions override is sent verbatim', (tester) async {
    const options = [('vo', 'gpu-next'), ('dither', 'no')];
    final surface = _Surface();
    final controller = _controller(surface, handle: 3, attachOptions: options);
    _viewCreated(controller);

    expect(await controller.attach(), HdrAttachResult.attached);
    expect(surface.attachOptionLists.single, options);
  });

  testWidgets('without an override the platform picks its own options', (
    tester,
  ) async {
    final surface = _Surface();
    final controller = _controller(surface, handle: 3);
    _viewCreated(controller);

    expect(await controller.attach(), HdrAttachResult.attached);
    expect(surface.attachOptionLists.single, isNull);
  });

  group('Linux', () {
    testWidgets('attach waits for the first rect', (tester) async {
      _onLinux();
      final surface = _Surface();
      final controller = _controller(surface, handle: 4);

      HdrAttachResult? attached;
      unawaited(controller.attach().then((v) => attached = v));
      await tester.pump();
      expect(surface.attaches, isEmpty, reason: 'no box has been laid out');
      expect(attached, isNull);

      controller.onRect(const Rect.fromLTWH(5, 6, 320, 180), 1);
      await tester.pump();

      expect(attached, HdrAttachResult.attached);
      expect(surface.attaches.single, (
        4,
        0,
        const Rect.fromLTWH(5, 6, 320, 180),
        1.0,
      ));
    });

    testWidgets('a rect that differs from the last one is sent once', (
      tester,
    ) async {
      _onLinux();
      final surface = _Surface();
      final controller = _controller(surface, handle: 4);
      controller.onRect(const Rect.fromLTWH(0, 0, 400, 300), 1);
      expect(await controller.attach(), HdrAttachResult.attached);
      expect(surface.rects, isEmpty, reason: 'the attach carried the rect');

      controller.onRect(const Rect.fromLTWH(0, 0, 400, 300), 1);
      expect(surface.rects, isEmpty, reason: 'nothing moved');

      controller.onRect(const Rect.fromLTWH(20, 30, 640, 360), 1);
      controller.onRect(const Rect.fromLTWH(20, 30, 640, 360), 1);
      await tester.pump();
      expect(surface.rects, [(4, const Rect.fromLTWH(20, 30, 640, 360), 1.0)]);

      controller.onRect(const Rect.fromLTWH(20, 30, 640, 360), 1.25);
      await tester.pump();
      expect(surface.rects, hasLength(2), reason: 'the ratio changed');
    });

    testWidgets('a second attach does not leak the first loss subscription', (
      tester,
    ) async {
      _onLinux();
      final surface = _Surface();
      final controller = _controller(surface, handle: 8);
      controller.onRect(const Rect.fromLTWH(0, 0, 400, 300), 1);
      expect(await controller.attach(), HdrAttachResult.attached);
      expect(await controller.attach(), HdrAttachResult.attached);
      await tester.pump();
      expect(surface.lostListeners, 1);

      await controller.detach();
      await tester.pump();
      expect(surface.lostListeners, 0);
    });

    testWidgets('surfaceLost falls back without recording', (tester) async {
      _onLinux();
      final surface = _Surface();
      final controller = _controller(surface, handle: 8);
      controller.onRect(const Rect.fromLTWH(0, 0, 400, 300), 1);
      expect(await controller.attach(), HdrAttachResult.attached);

      var lost = false;
      unawaited(controller.lost.then((_) => lost = true));
      surface.lostEvents.add(9);
      await tester.pump();
      expect(lost, isFalse, reason: 'another handle lost its surface');

      surface.lostEvents.add(8);
      await tester.pump();
      expect(lost, isTrue);
      expect(controller.isLost, isTrue);

      // With nothing attached the plugin answers `failed`, which would be
      // recorded as a failure; the controller reports the loss instead.
      surface.start = HdrOutputStart.failed;
      expect(await controller.awaitVideoOutput(), HdrOutputStart.lost);

      controller.onRect(const Rect.fromLTWH(0, 0, 800, 450), 1);
      await tester.pump();
      expect(surface.rects, isEmpty, reason: 'the surface is gone');
      expect(await controller.appliedTarget(), isNull);
    });

    testWidgets(
      'attach returns lost when surfaceLost for the handle arrives before the '
      'attach reply',
      (tester) async {
        _onLinux();
        final surface = _Surface()..attachGate = Completer<void>();
        final controller = _controller(surface, handle: 8);
        controller.onRect(const Rect.fromLTWH(0, 0, 400, 300), 1);

        HdrAttachResult? attached;
        unawaited(controller.attach().then((v) => attached = v));
        await tester.pump();
        expect(surface.attached, [8]);

        surface.lostEvents.add(8);
        await tester.pump();
        surface.attachGate!.complete();
        await tester.pump();

        expect(attached, HdrAttachResult.lost);
        expect(controller.isLost, isTrue);
      },
    );

    testWidgets(
      'attach returns lost when a PlatformException arrives after surfaceLost',
      (tester) async {
        _onLinux();
        final surface = _Surface()
          ..attachGate = Completer<void>()
          ..attachError = PlatformException(code: attachRefusedCode);
        final controller = _controller(surface, handle: 8);
        controller.onRect(const Rect.fromLTWH(0, 0, 400, 300), 1);

        HdrAttachResult? attached;
        unawaited(controller.attach().then((v) => attached = v));
        await tester.pump();
        surface.lostEvents.add(8);
        await tester.pump();
        surface.attachGate!.complete();
        await tester.pump();

        expect(attached, HdrAttachResult.lost);
      },
    );

    testWidgets('detach after lost sends no detach to the platform', (
      tester,
    ) async {
      _onLinux();
      final surface = _Surface();
      final controller = _controller(surface, handle: 8);
      controller.onRect(const Rect.fromLTWH(0, 0, 400, 300), 1);
      expect(await controller.attach(), HdrAttachResult.attached);

      surface.lostEvents.add(8);
      await tester.pump();
      await controller.detach();

      expect(surface.detached, isEmpty);
    });
  });
}
