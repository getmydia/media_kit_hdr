// The HdrVideo widget: which view each platform builds, the Linux box's rect
// reports, the fit, and the session policy's lifetime.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_hdr/media_kit_hdr.dart';
import 'package:media_kit_hdr/src/surface_platform.dart';

class _Surface implements HdrSurfacePlatform {
  final attaches = <(int, int, Rect?, double?)>[];
  final rects = <(int, Rect, double)>[];
  final setOptions = <(int, String, String)>[];

  @override
  Future<void> attach(
    int handle,
    int viewId, {
    Rect? rect,
    double? devicePixelRatio,
    List<(String, String)>? options,
  }) async {
    attaches.add((handle, viewId, rect, devicePixelRatio));
  }

  @override
  Future<void> setRect(int handle, Rect rect, double devicePixelRatio) async {
    rects.add((handle, rect, devicePixelRatio));
  }

  @override
  Future<HdrOutputStart> awaitVideoOutput(int handle) async =>
      HdrOutputStart.started;

  @override
  Future<void> setOption(int handle, String name, String value) async {
    setOptions.add((handle, name, value));
  }

  @override
  Future<void> detach(int handle) async {}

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
  _FakePlatformPlayer({bool playing = false})
      : super(configuration: const PlayerConfiguration()) {
    state = state.copyWith(playing: playing);
  }

  final int resolvedHandle = 4;

  @override
  Future<int> get handle => Future.value(resolvedHandle);

  @override
  // ignore: must_call_super, the fake has no native player to release.
  Future<void> dispose() async {}
}

late List<bool> _toggles;

HdrVideoController _controller(
  _Surface surface, {
  bool playing = false,
}) =>
    HdrVideoController(
      Player(platformPlayer: _FakePlatformPlayer(playing: playing)),
      platform: surface,
    );

/// Sets the platform, with the platform-view channel answering. Resets
/// through `addTearDown`, which runs before the binding checks that no debug
/// variable was left set.
void _onPlatform(WidgetTester tester, TargetPlatform platform) {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform_views,
    (call) async => null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      null,
    ),
  );
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Widget _app(Widget child) =>
    Directionality(textDirection: TextDirection.ltr, child: child);

Widget _at(Rect rect, Widget child) => _app(
      Stack(children: [Positioned.fromRect(rect: rect, child: child)]),
    );

void main() {
  late ScreenWakelockCounter originalCounter;

  setUp(() {
    _toggles = [];
    originalCounter = ScreenWakelockCounter.shared;
    ScreenWakelockCounter.shared = ScreenWakelockCounter(
      toggle: (enable) async => _toggles.add(enable),
    );
  });
  tearDown(() => ScreenWakelockCounter.shared = originalCounter);

  testWidgets(
      'macOS builds an AppKitView of media_kit_hdr/surface-view, iOS a '
      'UiKitView, on black', (tester) async {
    _onPlatform(tester, TargetPlatform.macOS);
    final controller = _controller(_Surface());
    await tester.pumpWidget(_app(HdrVideo(controller: controller)));
    await tester.pump();

    final mac = find.byType(AppKitView);
    expect(mac, findsOneWidget);
    expect(find.byType(UiKitView), findsNothing);
    expect(tester.widget<AppKitView>(mac).viewType, hdrSurfaceViewType);
    expect(hdrSurfaceViewType, 'media_kit_hdr/surface-view');
    expect(
      tester
          .widget<ColoredBox>(
            find.ancestor(of: mac, matching: find.byType(ColoredBox)).first,
          )
          .color,
      const Color(0xFF000000),
    );

    _onPlatform(tester, TargetPlatform.iOS);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(HdrVideo(controller: controller)));
    await tester.pump();

    final ios = find.byType(UiKitView);
    expect(ios, findsOneWidget);
    expect(find.byType(AppKitView), findsNothing);
    expect(tester.widget<UiKitView>(ios).viewType, hdrSurfaceViewType);
    expect(
      tester
          .widget<ColoredBox>(
            find.ancestor(of: ios, matching: find.byType(ColoredBox)).first,
          )
          .color,
      const Color(0xFF000000),
    );
  });

  testWidgets('Android builds a black box with no platform view', (
    tester,
  ) async {
    _onPlatform(tester, TargetPlatform.android);
    final controller = _controller(_Surface());
    await tester.pumpWidget(_app(HdrVideo(controller: controller)));
    await tester.pump();

    expect(find.byType(AppKitView), findsNothing);
    expect(find.byType(UiKitView), findsNothing);
    final backdrop = tester.widget<ColoredBox>(
      find.descendant(
        of: find.byType(HdrVideo),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(backdrop.color, const Color(0xFF000000));
  });

  testWidgets('Windows and Linux build a transparent box with no platform view',
      (tester) async {
    _onPlatform(tester, TargetPlatform.windows);
    final controller = _controller(_Surface());
    await tester.pumpWidget(_app(HdrVideo(controller: controller)));
    await tester.pump();

    expect(find.byType(AppKitView), findsNothing);
    expect(find.byType(UiKitView), findsNothing);
    final backdrop = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byType(HdrVideo),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(backdrop.color.a, 0);

    _onPlatform(tester, TargetPlatform.linux);
    await tester.pumpWidget(const SizedBox());
    final linux = _controller(_Surface());
    await tester.pumpWidget(_app(HdrVideo(controller: linux)));
    await tester.pump();

    expect(find.byType(AppKitView), findsNothing);
    expect(find.byType(UiKitView), findsNothing);
    expect(find.byType(PlatformViewLink), findsNothing);
    expect(find.byKey(linux.viewKey), findsOneWidget);
    final coloredBoxes = tester.widgetList<ColoredBox>(
      find.descendant(
        of: find.byType(HdrVideo),
        matching: find.byType(ColoredBox),
      ),
    );
    for (final colored in coloredBoxes) {
      expect(colored.color.a, 0, reason: 'a ColoredBox covers the video');
    }
  });

  testWidgets(
      'Linux reports the global rect and dpr after layout, and again only '
      'when it moves', (tester) async {
    _onPlatform(tester, TargetPlatform.linux);
    final surface = _Surface();
    final controller = _controller(surface);
    var rect = const Rect.fromLTWH(0, 0, 400, 300);
    late StateSetter setRect;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          setRect = setState;
          return _at(rect, HdrVideo(controller: controller));
        },
      ),
    );
    await tester.pump();
    expect(await controller.attach(), HdrAttachResult.attached);
    expect(surface.rects, isEmpty, reason: 'the attach carried the rect');
    expect(surface.attaches.single, (
      4,
      0,
      const Rect.fromLTWH(0, 0, 400, 300),
      1.0,
    ));

    // A resize and a move in the same frame.
    setRect(() => rect = const Rect.fromLTWH(0, 0, 640, 360));
    setRect(() => rect = const Rect.fromLTWH(20, 30, 640, 360));
    await tester.pump();
    expect(surface.rects, [(4, const Rect.fromLTWH(20, 30, 640, 360), 1.0)]);

    // A frame that changes nothing sends nothing.
    setRect(() {});
    await tester.pump();
    expect(surface.rects, hasLength(1));
  });

  testWidgets('Linux paints nothing opaque in the HdrVideo subtree', (
    tester,
  ) async {
    _onPlatform(tester, TargetPlatform.linux);
    final controller = _controller(_Surface());
    await tester.pumpWidget(_app(HdrVideo(controller: controller)));
    await tester.pump();

    final subtree = find.descendant(
      of: find.byType(HdrVideo),
      matching: find.byWidgetPredicate(
        (w) => w is ColoredBox || w is DecoratedBox,
      ),
    );
    for (final w in tester.widgetList(subtree)) {
      if (w is ColoredBox) expect(w.color.a, 0);
      if (w is DecoratedBox) {
        final d = w.decoration;
        expect(d is BoxDecoration && d.color == null && d.image == null, true);
      }
    }
  });

  testWidgets('Linux converts with a fractional device pixel ratio', (
    tester,
  ) async {
    _onPlatform(tester, TargetPlatform.linux);
    tester.view.devicePixelRatio = 1.25;
    tester.view.physicalSize = const Size(1280, 800);
    final surface = _Surface();
    final controller = _controller(surface);
    const rect = Rect.fromLTWH(10.4, 20.6, 800.2, 450.4);
    await tester.pumpWidget(_at(rect, HdrVideo(controller: controller)));
    await tester.pump();

    expect(await controller.attach(), HdrAttachResult.attached);
    final (_, viewId, sent, dpr) = surface.attaches.single;
    expect(viewId, 0);
    expect(sent, tester.getRect(find.byKey(controller.viewKey)));
    expect(sent!.left, closeTo(10.4, 1e-9));
    expect(sent.width, closeTo(800.2, 1e-9));
    expect(dpr, 1.25);
  });

  testWidgets('Windows attaches with view id 0 without waiting for a view', (
    tester,
  ) async {
    _onPlatform(tester, TargetPlatform.windows);
    final surface = _Surface();
    final controller = _controller(surface);
    await tester.pumpWidget(_app(HdrVideo(controller: controller)));
    expect(await controller.attach(), HdrAttachResult.attached);
    expect(surface.attaches.single.$2, 0);
  });

  testWidgets('fit change calls setFit', (tester) async {
    _onPlatform(tester, TargetPlatform.windows);
    final surface = _Surface();
    final controller = _controller(surface);
    await tester.pumpWidget(_app(HdrVideo(controller: controller)));
    expect(await controller.attach(), HdrAttachResult.attached);
    surface.setOptions.clear();

    await tester.pumpWidget(
      _app(HdrVideo(controller: controller, fit: HdrVideoFit.cover)),
    );
    await tester.pump();
    expect(surface.setOptions, [(4, 'panscan', '1.0')]);

    await tester.pumpWidget(
      _app(HdrVideo(controller: controller, fit: HdrVideoFit.cover)),
    );
    expect(surface.setOptions, hasLength(1), reason: 'same fit, no write');
  });

  testWidgets('wakelock and pause flags false create no policy', (
    tester,
  ) async {
    _onPlatform(tester, TargetPlatform.windows);
    final controller = _controller(_Surface(), playing: true);
    await tester.pumpWidget(
      _app(
        HdrVideo(
          controller: controller,
          wakelock: false,
          pauseUponEnteringBackgroundMode: false,
        ),
      ),
    );
    await tester.pump();
    expect(ScreenWakelockCounter.shared.held, isFalse);
    expect(_toggles, isEmpty);

    // Turning a flag on creates one, and playing takes the wakelock.
    await tester.pumpWidget(_app(HdrVideo(controller: controller)));
    await tester.pump();
    expect(ScreenWakelockCounter.shared.held, isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(ScreenWakelockCounter.shared.held, isFalse);
    expect(_toggles, [true, false]);
  });

  testWidgets(
      're-parenting via the controller key keeps one view and keeps the '
      'wakelock held', (tester) async {
    // Only the platform view is preserved, through controller.viewKey; the
    // HdrVideo State is new after the move. The wakelock survives because,
    // in one frame, the new policy acquires (initState during build) before
    // the old one releases (dispose in finalizeTree) and the counter is
    // ref-counted. A move across frames would toggle it.
    _onPlatform(tester, TargetPlatform.macOS);
    final controller = _controller(_Surface(), playing: true);
    var created = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async {
        if (call.method == 'create') created++;
        return null;
      },
    );

    await tester.pumpWidget(
      _app(Column(
          children: [Expanded(child: HdrVideo(controller: controller))])),
    );
    await tester.pump();
    expect(find.byType(AppKitView), findsOneWidget);
    final state = tester.state(find.byKey(controller.viewKey));
    final createdBefore = created;
    expect(ScreenWakelockCounter.shared.held, isTrue);
    expect(_toggles, [true]);

    // Another parent, in one pump.
    await tester.pumpWidget(
      _app(
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: HdrVideo(controller: controller),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(AppKitView), findsOneWidget);
    expect(tester.state(find.byKey(controller.viewKey)), same(state));
    expect(created, createdBefore, reason: 'no second native view');
    expect(ScreenWakelockCounter.shared.held, isTrue);
    expect(_toggles, [true], reason: 'the wakelock never dropped');
  });
}
