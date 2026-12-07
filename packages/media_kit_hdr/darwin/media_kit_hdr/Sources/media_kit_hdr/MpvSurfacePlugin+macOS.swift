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
/// reported is the host view's (`hostWindow`); with no host view in a
/// window yet, it is Flutter's view's window. The host view watches its own
/// window's screen changes; until there is one, the plugin watches
/// Flutter's.
extension MpvSurfacePlugin {
  /// Registers the view factory and both channels, and returns the plugin.
  /// `MediaKitHdrPlugin.register(with:)` publishes it, which keeps it alive.
  static func register(with registrar: FlutterPluginRegistrar) -> MpvSurfacePlugin {
    let plugin = MpvSurfacePlugin()
    plugin.resolveFocusFallback = { [weak registrar] in registrar?.view }
    registrar.register(plugin, withId: viewType)
    connectChannels(plugin, messenger: registrar.messenger)
    return plugin
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    let view = MpvHostView(frame: .zero)
    view.focusFallback = focusFallback ?? resolveFocusFallback?()
    // Only the host view whose window is reported speaks for it, so a
    // second host view (or one in another window) adds no event.
    view.onScreenChange = { [weak self, weak view] onlyIfChanged in
      guard let self, let view, view === self.hostView else { return }
      self.reportDisplay(onlyIfChanged: onlyIfChanged)
    }
    adopt(view, viewId: viewId)
    return view
  }

  @objc func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    FlutterStandardMessageCodec.sharedInstance()
  }

  // MARK: Display

  /// Screens added, removed or rearranged, and, while no host view is in a
  /// window, Flutter's window moving to another screen. A host window moving
  /// is the host view's to report (`onScreenChange`).
  /// Called once, from `init`.
  func observeScreens() {
    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil,
        queue: .main
      ) { [weak self] _ in self?.reportDisplay() })
    observers.append(
      center.addObserver(
        forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main
      ) { [weak self] note in
        guard let self, self.hostView == nil, let window = note.object as? NSWindow,
          window === self.flutterWindow
        else { return }
        self.reportDisplay()
      })
  }

  /// The host view whose window is reported: an attached one in a window,
  /// else any in a window. Main only.
  var hostView: MpvHostView? {
    if let view = attachedViews.first(where: { $0.window != nil }) { return view }
    let all = (views.objectEnumerator()?.allObjects ?? []).compactMap { $0 as? MpvHostView }
    return all.first { $0.window != nil }
  }

  /// Flutter's view's window, once it is in one. Main only.
  var flutterWindow: NSWindow? {
    (focusFallback ?? resolveFocusFallback?())?.window
  }

  /// The window the video is shown in: the host view's, else Flutter's.
  /// Main only.
  var hostWindow: NSWindow? {
    hostView?.window ?? flutterWindow
  }

  /// The host window's screen, else the main screen.
  func currentScreenInfo() -> DisplayInfo? {
    windowScreenInfo(hostWindow)
  }

  /// What `window`'s screen (else the main screen) offers.
  static func screenInfo(of window: NSWindow?) -> DisplayInfo? {
    guard let screen = window?.screen ?? NSScreen.main else { return nil }
    return DisplayInfo(
      edrHeadroom: Double(screen.maximumExtendedDynamicRangeColorComponentValue),
      potentialHeadroom: Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue),
      screenName: screen.localizedName)
  }
}
#endif
