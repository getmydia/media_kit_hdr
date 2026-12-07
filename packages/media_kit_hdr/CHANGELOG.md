# Changelog

## 0.1.0-dev

- Initial release: `HdrVideo` and `HdrVideoController` put mpv's gpu-next output on a native HDR surface on macOS, iOS, Windows and Linux (Wayland).
- `hdrSurfaceEligibility()` reports whether the machine can host the surface, with the reason when it cannot.
- `PlaybackSessionPolicy` holds the screen wakelock during playback and pauses on `AppLifecycleState.paused` and `detached`. Desktop minimize reports `hidden`, so playback continues.
