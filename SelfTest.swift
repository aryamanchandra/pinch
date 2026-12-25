import AppKit

/// `Pinch --selftest`: checks the logic, then sends fake pinches to a small window under the pointer for a few seconds.
@MainActor
func selfTest() async {
    var restore: () -> Void = {}
    func moves() -> UInt32 { [.mouseMoved, .leftMouseDown, .leftMouseDragged].reduce(0) { $0 &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1) } }
    var movesBefore: UInt32?
    func expect(_ ok: Bool, _ what: String) {
        print(ok ? "ok   \(what)" : "FAIL \(what)")
        if ok { return }
        // 75 is "try again later".
        let disturbed = movesBefore.map { moves() != $0 || !NSApp.isActive } ?? false
        restore()
        if disturbed { print("     but the Mac was used meanwhile, so run this again"); exit(75) }
        exit(1)
    }
    func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    let display = CGRect(x: -200, y: 100, width: 1501, height: 901)
    func near(_ a: CGPoint, _ b: CGPoint, _ by: CGFloat) -> Bool { hypot(a.x - b.x, a.y - b.y) <= by }
    /// What macOS would report for a pointer at `glass`.
    func reported(_ glass: CGPoint, _ view: Viewport) -> CGPoint {
        CGPoint(x: view.center.x + (glass.x - display.midX) / view.factor, y: view.center.y + (glass.y - display.midY) / view.factor)
    }
    let fingers = CGPoint(x: 900, y: 300)
    var view = Viewport(display)
    var steady = true
    for step in 1...300 {
        view.zoom(to: 1 + CGFloat(step) / 30, around: view.shown.glass(reported(fingers, view.shown)))
        steady = steady && near(reported(fingers, view), fingers, 0.01) && near(view.shown.center, view.center, 0.71)
    }
    expect(steady, "zooming keeps the spot under the pointer in place, without drifting")
    for (corner, delta) in [(CGPoint(x: display.minX, y: display.minY), 99999.0), (CGPoint(x: display.maxX, y: display.maxY), -99999.0)] {
        view.pan(by: CGVector(dx: delta, dy: delta))
        expect(near(reported(corner, view.shown), corner, 0.001), "scrolling reaches the corner at \(corner) and stops there")
    }
    view.zoom(to: 1, around: fingers)
    expect(view == Viewport(display), "zooming out ends up centred")
    expect(pinchesByDefault("com.brave.Browser") && pinchesByDefault("com.google.Chrome.app.abc"), "browsers and their web apps keep their own pinch")
    expect(!pinchesByDefault("com.anthropic.claudefordesktop") && !pinchesByDefault("com.adobeish.app") && !pinchesByDefault(nil), "other apps don't")

    guard AXIsProcessTrusted() else { print("SKIP screen checks: no accessibility permission"); exit(0) }
    if NSRunningApplication.runningApplications(withBundleIdentifier: "one.aryaman.pinch").contains(where: { $0 != .current }) {
        print("SKIP screen checks: quit Pinch first"); exit(0)
    }
    guard let zoom = Zoom(system: ()) else { expect(false, "macOS has the zoom calls"); return }
    expect(zoom.begin() && zoom.current.factor == 1, "the screen starts at 1×, \(zoom.view.display)")
    restore = { zoom.reset() }

    // Wait for the hands to be off the trackpad, as these checks need the pointer to stay put.
    func idle() -> Double { [.mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel, .keyDown].map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min()! }
    for _ in 0..<300 where idle() < 4 { await pause(0.1) }
    guard idle() >= 4 else { print("SKIP screen checks: the Mac is in use"); exit(0) }

    movesBefore = moves()
    // Fake pinches only reach the active app, so this has to be it for a moment.
    let front = NSWorkspace.shared.frontmostApplication, mouse = NSEvent.mouseLocation
    let window = NSWindow(contentRect: NSRect(x: mouse.x - 60, y: mouse.y - 60, width: 120, height: 120), styleMask: .borderless, backing: .buffered, defer: false)
    window.backgroundColor = .systemGray
    window.makeKeyAndOrderFront(nil)
    for _ in 0..<20 where !NSApp.isActive { NSApp.activate(ignoringOtherApps: true); await pause(0.1) }
    guard NSApp.isActive else { print("SKIP screen checks: another app kept the focus"); exit(0) }
    restore = { zoom.reset(); front?.activate() }
    var received = 0
    var scrolled = 0
    NSEvent.addLocalMonitorForEvents(matching: .magnify) { received += 1; return $0 }
    NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { scrolled += 1; return $0 }

    var appPinches = false
    let tap = PinchTap(zoom: zoom) { _ in appPinches }

    func send(_ amount: Double, phase: Int64, kind: Int64 = 8, flags: CGEventFlags = []) {
        fakeGesture(amount, phase: phase, kind: kind, flags: flags).post(tap: .cghidEventTap)
    }
    func pinch(_ amount: Double, flags: CGEventFlags = []) async {
        send(0, phase: 1, flags: flags)
        for _ in 0..<10 { send(amount / 10, phase: 2, flags: flags); await pause(0.016) }
        send(0, phase: 4, flags: flags)
        await pause(0.2)
    }

    await pause(0.4)
    await pinch(0.2)
    expect(received > 0 && zoom.current.factor == 1, "without Pinch running, the app gets the pinches")
    received = 0
    expect(tap.start(), "can see trackpad gestures")
    let before = CGEvent(source: nil)!.location
    await pinch(0.5)
    let after = CGEvent(source: nil)!.location
    expect(abs(zoom.current.factor - pow(1.05, 10)) < 0.01, "a pinch zooms the screen, to \(zoom.current.factor)×")
    expect(hypot(after.x - before.x, after.y - before.y) < 1.5, "the pointer stays on the same spot, \(after) from \(before)")
    expect(received == 0, "the app doesn't get that pinch")
    /// Scrolls like a trackpad: fingers down, moving, up, then coasting.
    func scroll(x: Int32, y: Int32) async {
        for (phase, coasting) in [(1, 0), (2, 0), (2, 0), (4, 0), (0, 1), (0, 2), (0, 3)] as [(Int64, Int64)] {
            let still = phase == 4 || coasting == 3
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: still ? 0 : y, wheel2: still ? 0 : x, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: coasting)
            event.post(tap: .cghidEventTap)
            await pause(0.016)
        }
        await pause(0.1)
    }
    let settled = zoom.current.center
    for (x, y) in [(40, 0), (0, 40), (-40, -40), (9999, 9999), (-9999, -9999)] as [(CGFloat, CGFloat)] {
        CGWarpMouseCursorPosition(CGPoint(x: before.x + x, y: before.y + y))
        await pause(0.05)
        expect(zoom.current.center == settled, "moving the pointer by \(Int(x)),\(Int(y)) doesn't move the view")
    }
    CGWarpMouseCursorPosition(before)
    await pause(0.05)
    let from = zoom.view.center
    let up: Int32 = from.y > zoom.view.display.midY ? 10 : -10 // towards the side with more room
    await scroll(x: 0, y: up)
    let moved = (from.y - zoom.view.center.y) * zoom.view.factor
    expect(abs(moved - CGFloat(up) * 5) < 0.5 && zoom.view.center.x == from.x, "scrolling moves the view by as much, \(moved)")
    expect(scrolled == 0, "and doesn't scroll the app")
    zoom.pan(by: CGVector(dx: 0, dy: CGFloat(up) * 9999))
    // While zoomed, macOS delivers fake scrolls away from the pointer, so the window has to be everywhere.
    let small = window.frame
    window.setFrame(window.screen!.frame, display: true)
    await pause(0.2)
    await scroll(x: 0, y: up)
    expect(scrolled > 4, "at the end of the screen the app scrolls instead")
    window.setFrame(small, display: true)
    scrolled = 0
    await pinch(-0.7)
    await pause(0.3)
    expect(zoom.current.factor == 1, "pinching back returns to exactly 1×")
    await scroll(x: 0, y: 5)
    await scroll(x: 0, y: 5)
    expect(scrolled > 8, "and scrolling is the app's again")

    await pinch(0.5)
    send(0, phase: 0, kind: 22)
    await pause(0.8)
    expect(zoom.current.factor == 1, "so does a double-tap with two fingers")

    appPinches = true
    await pinch(0.3)
    expect(zoom.current.factor == 1 && received > 0, "an app that pinches by itself still gets its pinches")
    received = 0
    await pinch(0.3, flags: .maskControl)
    expect(zoom.isZoomed && received == 0, "unless Control is held")
    await pinch(-0.6)
    await pause(0.3)
    expect(zoom.current.factor == 1 && received == 0, "and pinching out works there without Control")

    // Being switched off once made it switch itself off over and over, and miss every pinch from then on.
    zoom.displaysChanged()
    let busy = clock()
    await pause(1)
    let load = Double(clock() - busy) / Double(CLOCKS_PER_SEC)
    expect(load < 0.05, "it does nothing while nothing happens, \(load) s of work in 1 s")
    appPinches = false
    await pinch(0.5)
    zoom.displaysChanged()
    expect(zoom.isZoomed, "after all that it still zooms, and stays zoomed when the brightness changes")
    zoom.reset()

    // Too busy to answer: macOS switches the tap off, and Pinch has to stand aside and then recover.
    // macOS only does that if gestures keep coming, so another thread sends them.
    DispatchQueue.global().async { for _ in 0..<6 { usleep(400_000); fakeGesture(0, phase: 2).post(tap: .cghidEventTap) } }
    let stuck = Date()
    while Date().timeIntervalSince(stuck) < 3 { usleep(50_000) } // blocks this app, not the Mac
    await pause(0.8)
    _ = tap.start()
    received = 0
    await pinch(0.3)
    expect(tap.resting && received > 0 && zoom.current.factor == 1, "after being too slow it leaves the trackpad alone")
    await pause(2)
    expect(tap.start(), "and starts again by itself")
    await pinch(0.5)
    expect(zoom.isZoomed, "and zooms as before")
    zoom.reset()
    tap.stop()

    // The whole app, going to sleep while zoomed in. Locking takes the same path.
    let model = Model(), workspace = NSWorkspace.shared.notificationCenter
    model.start()
    let was = model.enabled
    guard was, model.status == .ready else { print("SKIP sleep checks: Pinch is turned off"); restore(); exit(0) }
    await pinch(0.5, flags: .maskControl)
    expect(model.status == .zoomed && zoom.current.factor > 1.4, "the app zooms in")
    workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
    await pause(0.1)
    expect(model.status == .paused && zoom.current.factor == 1, "going to sleep returns the screen to normal")
    await pinch(0.5, flags: .maskControl)
    expect(zoom.current.factor == 1, "pinching does nothing until it's awake")
    workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
    await pause(0.1)
    await pinch(0.5, flags: .maskControl)
    expect(model.status == .zoomed && zoom.current.factor > 1.4, "and works again after")
    model.reset()
    expect(zoom.current.factor == 1, "everything ends at normal size")
    restore()
    exit(0)
}

/// The fields a real trackpad pinch has. They're undocumented, but this is only a test.
private func fakeGesture(_ amount: Double, phase: Int64, kind: Int64 = 8, flags: CGEventFlags = []) -> CGEvent {
    let event = CGEvent(source: nil)!
    event.type = CGEventType(rawValue: UInt32(NSEvent.EventType.gesture.rawValue))!
    event.setIntegerValueField(CGEventField(rawValue: 110)!, value: kind)
    event.setDoubleValueField(CGEventField(rawValue: 113)!, value: amount)
    event.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)
    event.flags = flags
    return event
}
