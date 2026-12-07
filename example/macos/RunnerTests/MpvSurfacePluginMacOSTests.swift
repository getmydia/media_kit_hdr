import Cocoa
import FlutterMacOS
import QuartzCore
import XCTest

@testable import media_kit_hdr

/// How the shared MpvSurface tests make and drive a plugin on macOS.
enum MpvSurfaceTestHost {
  static func makePlugin(
    api: MpvApi, queue: DispatchQueue, now: @escaping () -> TimeInterval,
    sleep: @escaping (TimeInterval) -> Void, pollInterval: TimeInterval,
    log: @escaping (String) -> Void,
    displayInfo: (() -> MpvSurfacePlugin.DisplayInfo?)? = nil,
    scheduleTimer: MpvSurfacePlugin.ScheduleTimer? = nil
  ) -> MpvSurfacePlugin {
    MpvSurfacePlugin(
      api: api, queue: queue, now: now, sleep: sleep, pollInterval: pollInterval, log: log,
      displayInfo: displayInfo,
      scheduleTimer: scheduleTimer ?? MpvSurfacePlugin.mainRunLoopTimer)
  }

  static func makeHostView(_ plugin: MpvSurfacePlugin, id: Int64) -> MpvHostView {
    plugin.create(withViewIdentifier: id, arguments: [:]) as! MpvHostView
  }

  static func leaveWindow(_ view: MpvHostView) {
    view.viewWillMove(toWindow: nil)
  }
}

/// The macOS-only parts: the host view's EDR commits, clicks and focus.
final class MpvSurfacePluginMacOSTests: MpvSurfaceTestCase {
  func testWidIsTheHostView() {
    let view = makeView(makePlugin(api: FakeMpvApi()))
    XCTAssertEqual(
      view.mpvWid, String(Int(bitPattern: Unmanaged.passUnretained(view).toOpaque())))
  }

  /// Records every write to `wantsExtendedDynamicRangeContent`.
  private final class RecordingMetalLayer: CAMetalLayer {
    var edrWrites: [Bool] = []
    override var wantsExtendedDynamicRangeContent: Bool {
      didSet { edrWrites.append(wantsExtendedDynamicRangeContent) }
    }
  }

  func testEdrStateIsRecommittedOnMainOncePerChange() {
    let view = makeView(makePlugin(api: FakeMpvApi()))
    let metal = RecordingMetalLayer()
    view.layer?.addSublayer(metal)
    // What MoltenVK does on the VO thread for a PQ swapchain.
    let set = expectation(description: "set off main")
    DispatchQueue.global().async {
      metal.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
      metal.wantsExtendedDynamicRangeContent = true
      set.fulfill()
    }
    wait(for: [set], timeout: 2)
    metal.edrWrites = []

    view.commitEdrState()
    XCTAssertEqual(metal.edrWrites, [false, true], "not toggled to force a commit")
    XCTAssertTrue(metal.wantsExtendedDynamicRangeContent)

    view.commitEdrState()
    XCTAssertEqual(metal.edrWrites, [false, true], "an unchanged state was toggled again")

    // A new swapchain (HLG) is a new state.
    metal.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)
    view.commitEdrState()
    XCTAssertEqual(metal.edrWrites, [false, true, false, true])
  }

  func testEdrStateLeavesAnSdrLayerAlone() {
    let view = makeView(makePlugin(api: FakeMpvApi()))
    let metal = RecordingMetalLayer()
    metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    view.layer?.addSublayer(metal)

    view.commitEdrState()
    XCTAssertEqual(metal.edrWrites, [])
  }

  func testHostViewIsLayerBackedAndBlack() {
    let view = makeView(makePlugin(api: FakeMpvApi()))
    XCTAssertTrue(view.wantsLayer)
    XCTAssertEqual(view.layer?.backgroundColor, NSColor.black.cgColor)
  }

  /// Stands in for mpv's own view: it takes clicks and keyboard focus.
  private final class GreedyView: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  private func makeWindow(holding views: NSView...) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    for view in views {
      view.frame = window.contentView?.bounds ?? .zero
      window.contentView?.addSubview(view)
    }
    return window
  }

  func testHostViewNeverTakesAClickEvenOverMpvsView() {
    let view = makeView(makePlugin(api: FakeMpvApi()))
    view.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
    let mpv = GreedyView(frame: view.bounds)
    view.addSubview(mpv)

    XCTAssertNil(view.hitTest(NSPoint(x: 50, y: 50)))
  }

  func testPluginHandsHostViewsTheFlutterViewForFocus() {
    let plugin = makePlugin(api: FakeMpvApi())
    let flutter = NSView()
    plugin.focusFallback = flutter

    XCTAssertTrue(makeView(plugin).focusFallback === flutter)
  }

  func testFocusInsideTheHostReturnsToFlutterWhenItLeavesTheWindow() {
    let view = makeView(makePlugin(api: FakeMpvApi()))
    let mpv = GreedyView()
    view.addSubview(mpv)
    let flutter = GreedyView()
    view.focusFallback = flutter
    let window = makeWindow(holding: flutter, view)
    defer { window.close() }

    XCTAssertTrue(window.makeFirstResponder(mpv))
    XCTAssertTrue(view.holdsFocus)

    view.removeFromSuperview()

    XCTAssertTrue(window.firstResponder === flutter, "focus was left on the window")
  }

  func testFocusElsewhereIsLeftAloneWhenTheHostLeaves() {
    let view = makeView(makePlugin(api: FakeMpvApi()))
    let flutter = GreedyView()
    let other = GreedyView()
    view.focusFallback = flutter
    let window = makeWindow(holding: flutter, other, view)
    defer { window.close() }

    XCTAssertTrue(window.makeFirstResponder(other))
    view.removeFromSuperview()

    XCTAssertTrue(window.firstResponder === other)
  }

  // MARK: eligibility

  func testEligibilityIsAlwaysEligibleOnMacOS() {
    XCTAssertTrue(MpvSurfacePlugin.osSupportsSurface)
    let reply = call(makePlugin(api: FakeMpvApi()), "eligibility", [:]) as? [String: Any]
    XCTAssertEqual(reply?["eligible"] as? Bool, true)
    XCTAssertNil(reply?["reason"])
  }

  // MARK: registration without a window

  func testHostViewsAskForTheFlutterViewWhenNoneWasSet() {
    let plugin = makePlugin(api: FakeMpvApi())
    let flutter = NSView()
    var asked = 0
    plugin.resolveFocusFallback = {
      asked += 1
      return flutter
    }

    XCTAssertTrue(makeView(plugin).focusFallback === flutter)
    XCTAssertEqual(asked, 1)
  }

  // MARK: display

  /// A plugin whose display info names the window it was read from, so the
  /// tests tell windows apart on a runner with one display.
  private func makeWindowNamingPlugin(
    _ names: [(NSWindow, String)]
  ) -> (plugin: MpvSurfacePlugin, events: () -> [[String: Any]]) {
    let plugin = makePlugin(api: FakeMpvApi())
    plugin.windowScreenInfo = { window in
      let name = names.first { $0.0 === window }?.1 ?? "no window"
      return MpvSurfacePlugin.DisplayInfo(
        edrHeadroom: 1, potentialHeadroom: 1, screenName: name)
    }
    var events: [[String: Any]] = []
    _ = plugin.onListen(withArguments: nil) { event in
      if let event = event as? [String: Any] { events.append(event) }
    }
    return (plugin, { events })
  }

  private func postScreenChange(_ window: NSWindow) {
    NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: window)
  }

  func testDisplayEventsUseHostViewWindow() {
    let hostWindow = makeWindow()
    let otherWindow = makeWindow()
    defer {
      hostWindow.close()
      otherWindow.close()
    }
    let (plugin, events) = makeWindowNamingPlugin([(hostWindow, "host"), (otherWindow, "other")])
    XCTAssertEqual(events().last?["screenName"] as? String, "no window")

    let view = makeView(plugin)
    hostWindow.contentView?.addSubview(view)
    XCTAssertTrue(plugin.hostView === view)
    XCTAssertTrue(plugin.hostWindow === hostWindow)
    // Joining the window reports it, as it differs from the last report.
    XCTAssertEqual(events().last?["screenName"] as? String, "host")

    let before = events().count
    postScreenChange(hostWindow)
    XCTAssertEqual(events().count, before + 1, "the host window's screen change was not reported")
    XCTAssertEqual(events().last?["screenName"] as? String, "host")

    // Another window's screen is not the video's.
    postScreenChange(otherWindow)
    XCTAssertEqual(events().count, before + 1, "another window's screen change was reported")

    // Out of the window, the view stops watching it.
    view.removeFromSuperview()
    XCTAssertNil(plugin.hostWindow)
    postScreenChange(hostWindow)
    XCTAssertEqual(events().count, before + 1, "a window the view left was still watched")
    withExtendedLifetime(view) {}
  }

  func testOnlyTheReportedHostViewForwardsScreenChanges() {
    let attachedWindow = makeWindow()
    let idleWindow = makeWindow()
    defer {
      attachedWindow.close()
      idleWindow.close()
    }
    let (plugin, events) = makeWindowNamingPlugin([
      (attachedWindow, "attached"), (idleWindow, "idle"),
    ])
    let idle = makeView(plugin, id: 7)
    let attached = makeView(plugin, id: 8)
    let sibling = makeView(plugin, id: 9)
    idleWindow.contentView?.addSubview(idle)
    attachedWindow.contentView?.addSubview(attached)
    attachedWindow.contentView?.addSubview(sibling)
    XCTAssertNil(call(plugin, "attach", attachArgs(viewId: 8)))
    XCTAssertTrue(plugin.hostView === attached)

    let before = events().count
    // An unattached view's window is not the reported one.
    postScreenChange(idleWindow)
    XCTAssertEqual(events().count, before, "an unattached view's window was reported")
    // Two host views in the reported window send one event, not two.
    postScreenChange(attachedWindow)
    XCTAssertEqual(events().count, before + 1)
    XCTAssertEqual(events().last?["screenName"] as? String, "attached")

    call(plugin, "detach", ["handle": handle])
    withExtendedLifetime([idle, attached, sibling]) {}
  }

  func testWithoutAHostViewTheFlutterWindowIsReportedAndWatched() {
    let flutterWindow = makeWindow()
    let hostWindow = makeWindow()
    defer {
      flutterWindow.close()
      hostWindow.close()
    }
    let flutter = NSView()
    flutterWindow.contentView?.addSubview(flutter)
    let (plugin, events) = makeWindowNamingPlugin([
      (flutterWindow, "flutter"), (hostWindow, "host"),
    ])
    plugin.resolveFocusFallback = { flutter }
    XCTAssertTrue(plugin.hostWindow === flutterWindow)

    let before = events().count
    postScreenChange(flutterWindow)
    XCTAssertEqual(events().count, before + 1, "Flutter's window was not watched")
    XCTAssertEqual(events().last?["screenName"] as? String, "flutter")

    // Once a host view is in a window, Flutter's window is no longer watched.
    let view = makeView(plugin)
    hostWindow.contentView?.addSubview(view)
    XCTAssertTrue(plugin.hostWindow === hostWindow)
    let afterJoin = events().count
    postScreenChange(flutterWindow)
    XCTAssertEqual(events().count, afterJoin, "Flutter's window was still watched")
    postScreenChange(hostWindow)
    XCTAssertEqual(events().last?["screenName"] as? String, "host")
    withExtendedLifetime(view) {}
  }
}
