#if os(iOS)
  import Flutter
  import UIKit
#elseif os(macOS)
  import Cocoa
  import FlutterMacOS
#endif

/// The class Flutter's generated plugin registrant calls on macOS and iOS.
///
/// Registration creates the surface plugin (`MpvSurfacePlugin`, with its
/// platform's extension), which registers the `media_kit_hdr/surface-view`
/// view factory and the `media_kit_hdr/surface` and
/// `media_kit_hdr/surface/events` channels. The registrar keeps both alive:
/// it retains the view factory, and `publish` makes that explicit. No app
/// code is needed: no `AppDelegate` or `MainFlutterWindow` reference, no
/// window passed in.
public final class MediaKitHdrPlugin: NSObject, FlutterPlugin {
  /// The surface plugin this registration created.
  let surface: MpvSurfacePlugin

  init(surface: MpvSurfacePlugin) {
    self.surface = surface
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = MediaKitHdrPlugin(surface: MpvSurfacePlugin.register(with: registrar))
    registrar.publish(plugin)
  }
}
