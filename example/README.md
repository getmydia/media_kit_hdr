# media_kit_hdr_example

A minimal media_kit player: `HdrVideo` where `hdrSurfaceEligibility()` says the machine can host it, media_kit_video's `Video` otherwise.

    flutter pub get
    flutter run -d <macos|windows|linux|ios device> [-- <path or URL>]

Type a path or URL into the field and press Open. The status bar shows which output is playing, the screen's headroom, and on Linux the applied colour target. See `RELEASING.md` at the repository root for the manual device checks, and the `media_kit_hdr` README for platform requirements (Linux needs libmpv client API 2.7 and a colour-managed Wayland session).
