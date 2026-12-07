# media_kit_hdr_libs_windows

Windows libmpv for [media_kit_hdr](https://github.com/getmydia/media_kit_hdr):
a current shinchiro/mpv-winbuild-cmake build (mpv 0.42) with gpu-next and
d3d11. It takes the place of media_kit's `media_kit_libs_windows_video`, whose
build ships mpv 0.36 (2023-09-24), too old for `gpu-next` HDR output on d3d11.
It bundles the same file names (`libmpv-2.dll` and the ANGLE DLLs) and sets
the same `MEDIA_KIT_LIBS_AVAILABLE` option, so media_kit and media_kit_video
find it as they find the stock package.

## Do not combine with media_kit's libs package

`media_kit_libs_windows_video` (directly, or through the
`media_kit_libs_video` umbrella) bundles its own `libmpv-2.dll`, and two copies
cannot coexist in one app. The CMake file stops the configure when that plugin
is in the app's `FLUTTER_PLUGIN_LIST`, with:

    media_kit_hdr_libs_windows and media_kit_libs_windows_video both ship libmpv; depend on only one (see the media_kit_hdr README).

On the other platforms keep media_kit's own libs packages
(`media_kit_libs_android_video`, `media_kit_libs_linux`).

## Where the library comes from

`windows/CMakeLists.txt` downloads `mpv-dev-x86_64-<date>-git-<sha>.7z` from a
release of https://github.com/shinchiro/mpv-winbuild-cmake at configure time,
verifies its MD5 and SHA-256, and unpacks it into the build directory. The
current pin is release `20261204`, mpv v0.42.0-248-g97f1d5071 (client API
2.7), the plain `x86_64` build (not `-v3`, which needs AVX2).

The archive layout matches the one media_kit's package used: `include/mpv/*.h`
and `libmpv-2.dll`, so the extract and include-flattening steps are unchanged.
The ANGLE archive (used by media_kit_video's GL path) is media_kit's.

## Bumping the version

1. Pick a release of shinchiro/mpv-winbuild-cmake and its
   `mpv-dev-x86_64-<date>-git-<sha>.7z` asset.
2. Download the asset and hash it: `md5sum` and `sha256sum`.
3. In `windows/CMakeLists.txt` update `LIBMPV`, the release tag in `LIBMPV_URL`,
   `LIBMPV_MD5` and `LIBMPV_SHA256`. Both hashes must match or the build stops.
4. Delete the app's Windows build directory (`build/windows`) and rebuild; the
   old archive is kept in the build directory until a hash stops matching.

## License

The package's own files are MIT (see `LICENSE`; `windows/CMakeLists.txt` and
the plugin stub derive from media_kit's MIT-licensed libs package).

## NOTICE

The downloaded `libmpv-2.dll` is GPL, not LGPL. shinchiro's `ffmpeg.cmake`
configures FFmpeg with `--enable-gpl --enable-version3`, so the combined
`libmpv-2.dll` is distributed under the GPL (version 3). mpv itself is built
without `-Dgpl=true`, but the statically linked FFmpeg decides the effective
license. Distributing an app with this library must follow GPLv3 terms for it
(source offer for the build recipe at the release linked above). The macOS and
iOS builds are separate.
