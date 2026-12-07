# media_kit_hdr example

A minimal player: `HdrVideo` where `hdrSurfaceEligibility()` says the machine can host it, media_kit_video's `Video` otherwise.

```dart
MediaKit.ensureInitialized();

final eligibility = await hdrSurfaceEligibility(); // never throws
if (eligibility.eligible) {
  final player = Player();
  final controller = HdrVideoController(player);

  // Build HdrVideo(controller: controller) first; attach() waits for the
  // platform view (macOS, iOS) or the widget's first rect (Linux).
  final attach = await controller.attach();
  if (attach == HdrAttachResult.attached) {
    await player.open(Media('/path/to/hdr-clip.mkv'));
    // Once the source's tracks are known:
    final start = await controller.awaitVideoOutput();
    if (start != HdrOutputStart.started) { /* fall back to Video */ }
  }

  // Teardown: detach first, dispose the player after.
  await controller.detach();
  await player.dispose();
}
```

The complete player, with the fallback to `Video`, status bar and Linux applied-target readout, is in the repository: https://github.com/getmydia/media_kit_hdr/tree/main/example
