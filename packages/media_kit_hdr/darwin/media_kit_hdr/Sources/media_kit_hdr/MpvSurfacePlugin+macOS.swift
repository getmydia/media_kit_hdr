#if os(macOS)
import Cocoa
import FlutterMacOS

/// The macOS side of `MpvSurfacePlugin`: registration, `AppKitView`
/// creation, and the host window's screen headroom.
///
/// The serial queue matters most here: mpv's mac video output does
/// `DispatchQueue.main.sync` while it is created and torn down, and Dart can
/// run on the main thread, so a synchronous write from Dart would deadlock.
///
/// The display tick matters here too. macOS moves the current headroom on
/// its own (it rises once EDR content is on screen and follows brightness)
/// without posting any notification, and without the tick's main-thread
/// `MpvHostView.commitEdrState` macOS never sees the EDR layer state.
///
/// The plugin knows no window at registration: the generated registrant
/// may run before Flutter's view is in one. The window whose screen is
/// reported is a host view's (`hostWindow`), and each host view watches
/// its own window's screen changes while it is in one.
extension MpvSurfacePlugin {
  /// Registers the view factory and both channels, and returns the plugin.
  /// `MediaKitHdrPlugin.register(with:)` publishes it, which keeps it alive.
  static func register(with registrar: FlutterPluginRegistrar) -> MpvSurfacePlugin {
    let plugin = MpvSurfacePlugin()
    plugin.resolveFocusFallback = { [weak registrar] in registrar?.view }
    registrar.register(plugin, withId: viewType)
    connectChannels(plugin, messenger: registrar.messenger)
    plugin.observeScreenParameters()
    return plugin
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    let view = MpvHostView(frame: .zero)
    view.focusFallback = focusFallback ?? resolveFocusFallback?()
    view.onScreenChange = { [weak self] onlyIfChanged in
      self?.reportDisplay(onlyIfChanged: onlyIfChanged)
    }
    adopt(view, viewId: viewId)
    return view
  }

  @objc func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    FlutterStandardMessageCodec.sharedInstance()
  }

  // MARK: Display

  /// Screens added, removed or rearranged. A host window moving to
  /// another screen is the host view's to report (`onScreenChange`).
  private func observeScreenParameters() {
    observers.append(
      NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil,
        queue: .main
      ) { [weak self] _ in self?.reportDisplay() })
  }

  /// The window the video is shown in: an attached host view's, else any
  /// host view's. Main only.
  var hostWindow: NSWindow? {
    if let window = attachedViews.compactMap({ $0.window }).first { return window }
    let all = (views.objectEnumerator()?.allObjects ?? []).compactMap { $0 as? MpvHostView }
    return all.compactMap({ $0.window }).first
  }

  /// The host window's screen, else the main screen.
  func currentScreenInfo() -> DisplayInfo? {
    guard let screen = hostWindow?.screen ?? NSScreen.main else { return nil }
    return DisplayInfo(
      edrHeadroom: Double(screen.maximumExtendedDynamicRangeColorComponentValue),
      potentialHeadroom: Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue),
      screenName: screen.localizedName)
  }
}
#endif
