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

  func testDisplayEventsUseHostViewWindow() throws {
    let plugin = makePlugin(api: FakeMpvApi())
    var events: [[String: Any]] = []
    _ = plugin.onListen(withArguments: nil) { event in
      if let event = event as? [String: Any] { events.append(event) }
    }
    let view = makeView(plugin)
    let window = makeWindow(holding: view)
    defer { window.close() }
    let screen = try XCTUnwrap(
      window.screen ?? NSScreen.main, "no screen to report on this runner")
    XCTAssertTrue(plugin.hostWindow === window)

    let before = events.count
    NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: window)

    XCTAssertEqual(events.count, before + 1, "the host window's screen change was not reported")
    XCTAssertEqual(events.last?["screenName"] as? String, screen.localizedName)
    XCTAssertEqual(
      events.last?["potentialHeadroom"] as? Double,
      Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue))

    // Another window's screen is not the video's.
    let other = makeWindow()
    defer { other.close() }
    NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: other)
    XCTAssertEqual(events.count, before + 1, "another window's screen change was reported")

    // Out of the window, the view stops watching it.
    view.removeFromSuperview()
    NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: window)
    XCTAssertEqual(events.count, before + 1, "a window the view left was still watched")
    withExtendedLifetime(view) {}
  }
}
