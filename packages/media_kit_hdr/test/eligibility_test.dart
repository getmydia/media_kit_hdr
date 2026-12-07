import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_hdr/src/eligibility.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('media_kit_hdr/surface');
  const unsupported = HdrEligibility(
    eligible: false,
    reason: HdrIneligibleReason.unsupportedPlatform,
  );

  var calls = 0;

  void reply(Future<Object?> Function() answer) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'eligibility');
      calls++;
      return answer();
    });
  }

  setUp(() {
    calls = 0;
    resetHdrSurfaceEligibilityCache();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('eligible reply', () async {
    reply(() async => {'eligible': true});
    expect(
      await hdrSurfaceEligibility(),
      const HdrEligibility(eligible: true),
    );
  });

  test('eligibility is ineligible, not a throw, when the plugin is missing',
      () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    expect(await hdrSurfaceEligibility(), unsupported);
  });

  test(
      'eligibility on web and android is unsupportedPlatform without a '
      'channel call', () async {
    reply(() async => {'eligible': true});
    for (final platform in [TargetPlatform.android, TargetPlatform.fuchsia]) {
      resetHdrSurfaceEligibilityCache();
      debugDefaultTargetPlatformOverride = platform;
      expect(await hdrSurfaceEligibility(), unsupported, reason: '$platform');
    }
    expect(calls, 0);
  });

  test('eligibility maps each reason name', () async {
    for (final reason in [
      HdrIneligibleReason.notWayland,
      HdrIneligibleReason.noColorManagement,
      HdrIneligibleReason.no10BitEgl,
      HdrIneligibleReason.rendererUnavailable,
      HdrIneligibleReason.osTooOld,
    ]) {
      resetHdrSurfaceEligibilityCache();
      reply(() async => {'eligible': false, 'reason': reason.name});
      expect(
        await hdrSurfaceEligibility(),
        HdrEligibility(eligible: false, reason: reason),
        reason: reason.name,
      );
    }
  });

  test(
      'a failing plugin, an unknown reason and a null reply read as '
      'unsupportedPlatform', () async {
    final replies = <Future<Object?> Function()>[
      () async => throw PlatformException(code: 'x'),
      () async => {'eligible': false, 'reason': 'someFutureReason'},
      () async => null,
      () async => 'yes',
    ];
    for (final answer in replies) {
      resetHdrSurfaceEligibilityCache();
      reply(answer);
      expect(await hdrSurfaceEligibility(), unsupported);
    }
  });

  test('the first answer is cached for the process', () async {
    reply(() async => {'eligible': true});
    await hdrSurfaceEligibility();
    reply(() async => {'eligible': false, 'reason': 'notWayland'});
    expect(
      await hdrSurfaceEligibility(),
      const HdrEligibility(eligible: true),
    );
    expect(calls, 1);
    resetHdrSurfaceEligibilityCache();
    expect(
      await hdrSurfaceEligibility(),
      const HdrEligibility(
          eligible: false, reason: HdrIneligibleReason.notWayland),
    );
  });

  test('value classes compare by value', () {
    expect(
      const HdrEligibility(
          eligible: false, reason: HdrIneligibleReason.osTooOld),
      const HdrEligibility(
          eligible: false, reason: HdrIneligibleReason.osTooOld),
    );
    expect(
      const HdrEligibility(eligible: true).hashCode,
      const HdrEligibility(eligible: true).hashCode,
    );
  });
}
