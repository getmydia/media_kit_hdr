# media_kit_hdr_libs_ios

iOS libmpv for [media_kit_hdr](https://github.com/getmydia/media_kit_hdr):
the `video-hdr` build of https://github.com/getmydia/libmpv-darwin-build. It
takes the place of media_kit's `media_kit_libs_ios_video`. media_kit loads the library
by its usual name (`Mpv.framework/Mpv`), so nothing else changes.

## Do not combine with media_kit's libs package

`media_kit_libs_ios_video` (directly, or through the `media_kit_libs_video` umbrella)
vendors its own `Mpv.xcframework`, and two copies cannot coexist in one app.
The podspec refuses to install when it finds that plugin among the app's
plugins (it reads `.flutter-plugins-dependencies`, falling back to the
`.symlinks/plugins/` directory), with:

    media_kit_hdr_libs_ios and media_kit_libs_ios_video both ship libmpv; depend on only one (see the media_kit_hdr README).

On the other platforms keep media_kit's own libs packages
(`media_kit_libs_android_video`, `media_kit_libs_linux`).

## Where the frameworks come from

`ios/Makefile` downloads `libmpv-xcframeworks_<tag>_ios-universal-video-hdr.tar.gz`
from a release of https://github.com/getmydia/libmpv-darwin-build, verifies its
sha256, unpacks it into `ios/Frameworks/` and runs media_kit's
`create_framework_symlinks.sh`. CocoaPods runs `make` when it evaluates the
podspec. `.cache/` and `Frameworks/` are git-ignored.

The `video-hdr` variant is mpv 0.42 + FFmpeg 8 with libplacebo (static shaderc),
MoltenVK linked directly, VideoToolbox libplacebo interop, and `context_moltenvk.m`
(`gpu-context=moltenvk`) for rendering into a `CAMetalLayer` via `--wid`. It
targets iOS 15.0+ (with EDR enabled at runtime on iOS 16.0+).

## Bumping the version

1. Tag and release a new build in https://github.com/getmydia/libmpv-darwin-build.
2. In `ios/Makefile`, update both `MPV_XCFRAMEWORKS_VERSION` and
   `MPV_XCFRAMEWORKS_SHA256SUM`.
3. Delete `ios/.cache` and `ios/Frameworks`, then `flutter clean` and rebuild.

## License

The package's own files are MIT (see `LICENSE`; the Makefile, podspec and
`create_framework_symlinks.sh` derive from media_kit's MIT-licensed libs
package). The frameworks it downloads (libmpv, FFmpeg and their dependencies)
carry their own licenses, set by the libmpv-darwin-build release; an app that
ships them must meet those terms.

## NOTICE

The libmpv build also contains these Apache-2.0 components; an app that ships
it should show their license text (for example on its licenses page):

- MoltenVK
- shaderc
- SPIRV-Tools
- SPIRV-Cross
