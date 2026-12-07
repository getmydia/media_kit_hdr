import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_hdr/src/attach_options.dart';
import 'package:media_kit_hdr/src/surface_platform.dart';

void main() {
  test('attach options follow wid in the documented order, without vid', () {
    expect(defaultHdrAttachOptions(platform: TargetPlatform.macOS), const [
      ('vo', 'gpu-next'),
      ('gpu-api', 'vulkan'),
      ('gpu-context', 'macvk'),
      ('target-colorspace-hint', 'no'),
      ('hwdec', 'videotoolbox'),
      ('scale', 'lanczos'),
      ('dscale', 'hermite'),
      ('dither', 'fruit'),
      ('correct-downscaling', 'yes'),
      ('linear-downscaling', 'yes'),
      ('sigmoid-upscaling', 'yes'),
      ('hdr-compute-peak', 'auto'),
    ]);
  });

  test('neither wid nor vid is in the list: the plugin owns both', () {
    final names = defaultHdrAttachOptions().map((o) => o.$1);
    expect(names, isNot(contains('wid')));
    expect(names, isNot(contains('vid')));
  });

  test('the colorspace hint is on for PQ and HLG only', () {
    expect(colorspaceHintFor('pq'), 'yes');
    expect(colorspaceHintFor('hlg'), 'yes');
    for (final sdr in ['bt.1886', 'srgb', 'gamma2.2', 'linear']) {
      expect(colorspaceHintFor(sdr), 'no', reason: sdr);
    }
    for (final unknown in [null, '', 'auto']) {
      expect(colorspaceHintFor(unknown), isNull, reason: '$unknown');
    }
  });

  test('panscan is 0 for contain and 1 for cover', () {
    expect(panscanFor(HdrVideoFit.contain), '0.0');
    expect(panscanFor(HdrVideoFit.cover), '1.0');
  });

  test('uses moltenvk on iOS and macvk on macOS', () {
    expect(
      defaultHdrAttachOptions(platform: TargetPlatform.iOS),
      contains(('gpu-context', 'moltenvk')),
    );
    expect(
      defaultHdrAttachOptions(platform: TargetPlatform.macOS),
      contains(('gpu-context', 'macvk')),
    );
  });

  test('linux options select the libmpv vo and no gpu context', () {
    expect(defaultHdrAttachOptions(platform: TargetPlatform.linux), const [
      ('vo', 'libmpv'),
      ('target-colorspace-hint', 'no'),
      ('scale', 'lanczos'),
      ('dscale', 'hermite'),
      ('dither', 'fruit'),
      ('correct-downscaling', 'yes'),
      ('linear-downscaling', 'yes'),
      ('sigmoid-upscaling', 'yes'),
      ('hdr-compute-peak', 'auto'),
    ]);
  });

  test('Windows uses gpu-next over d3d11 with d3d11va decode', () {
    expect(defaultHdrAttachOptions(platform: TargetPlatform.windows), const [
      ('vo', 'gpu-next'),
      ('gpu-api', 'd3d11'),
      ('target-colorspace-hint', 'no'),
      ('hwdec', 'd3d11va'),
      ('scale', 'lanczos'),
      ('dscale', 'hermite'),
      ('dither', 'fruit'),
      ('correct-downscaling', 'yes'),
      ('linear-downscaling', 'yes'),
      ('sigmoid-upscaling', 'yes'),
      ('hdr-compute-peak', 'auto'),
    ]);
  });

  test('Windows names no gpu-context: d3d11 picks its own', () {
    final names = defaultHdrAttachOptions(platform: TargetPlatform.windows)
        .map((o) => o.$1);
    expect(names, isNot(contains('gpu-context')));
  });

  test('Windows and Linux draw without a platform view', () {
    expect(surfaceUsesPlatformView(TargetPlatform.windows), isFalse);
    expect(surfaceUsesPlatformView(TargetPlatform.linux), isFalse);
    expect(surfaceUsesPlatformView(TargetPlatform.macOS), isTrue);
    expect(surfaceUsesPlatformView(TargetPlatform.iOS), isTrue);
  });
}
