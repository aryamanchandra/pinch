import AppKit

/// Sees trackpad pinches before apps do, and keeps the ones that should zoom the screen.
/// While it's zoomed, scrolling moves around first and reaches the app once there's nothing more to see that way, as in browsers.
@MainActor
final class PinchTap {
    private let zoom: Zoom
    private let appKeepsPinch: (String?) -> Bool
    private var pinches: EventTap?
    /// Only there while zoomed, so that normal scrolling never waits for this app.
    private var scrolls: EventTap?
    private var pinchIsOurs = false
    private var scrollIsOurs = false
    private var stalls: [Date] = []
    private var restsUntil = Date.distantPast
    var resting: Bool { Date() < restsUntil }

    init(zoom: Zoom, appKeepsPinch: @escaping (String?) -> Bool) {
        self.zoom = zoom
        self.appKeepsPinch = appKeepsPinch
    }

    /// Fails without the accessibility permission. Called again now and then, to recover from macOS switching a tap off.
    func start() -> Bool {
        if resting { return true }
        if pinches?.isOn == false || scrolls?.isOn == false {
            stalled() // macOS only mentions it once there's another gesture
            return true
        }
        if pinches == nil { pinches = tap(.gesture) }
        guard pinches?.isOn == true else { stop(); return false }
        watchScrolling()
        return true
    }

    func stop() {
        pinches = nil
        scrolls = nil
        pinchIsOurs = false
        scrollIsOurs = false
    }

    private func watchScrolling() {
        if !zoom.isZoomed { scrolls = nil } else if scrolls == nil { scrolls = tap(.scrollWheel) }
    }

    private func tap(_ events: NSEvent.EventTypeMask) -> EventTap {
        EventTap(events, onStall: { [weak self] in self?.stalled() }) { [weak self] in self?.handle($0) ?? false }
    }

    /// The Mac was too busy for this app to answer in time, and the trackpad had to wait for it. Steps out of the way
    /// for a moment, or for a minute if it keeps happening. `start` picks it up again.
    private func stalled() {
        let now = Date()
        stalls = stalls.filter { now.timeIntervalSince($0) < 60 } + [now]
        restsUntil = now + (stalls.count < 3 ? 2 : 60)
        stop()
        zoom.zoomOut()
    }

    /// Returns whether to keep the event from apps.
    private func handle(_ event: CGEvent) -> Bool {
        guard let gesture = NSEvent(cgEvent: event) else { return false }
        switch gesture.type {
        case .smartMagnify where zoom.isZoomedUnderPointer:
            zoom.zoomOut()
            return true
        case .magnify:
            // Decided once per pinch, so that it never changes hands halfway.
            if gesture.phase.contains(.began) {
                let control = event.flags.union(CGEventSource.flagsState(.combinedSessionState)).contains(.maskControl)
                pinchIsOurs = (zoom.isZoomedUnderPointer || control || !appKeepsPinch(Self.appUnderPointer(event.location))) && zoom.begin()
            }
            guard pinchIsOurs else { return false }
            zoom.zoom(by: 1 + max(gesture.magnification, -0.5))
            watchScrolling()
            if !gesture.phase.isDisjoint(with: [.ended, .cancelled]) { zoom.settle() }
            return true
        case .scrollWheel:
            return scroll(gesture)
        default:
            return false
        }
    }

    private func scroll(_ event: NSEvent) -> Bool {
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 20 // a mouse wheel counts lines
        let delta = CGVector(dx: event.scrollingDeltaX * unit, dy: event.scrollingDeltaY * unit)
        // Like a pinch, a scroll is decided once, when it begins. A mouse wheel has no phases, so there every step counts.
        // The coasting after a scroll has no phase either, and belongs to whoever got the scroll.
        if event.phase.contains(.began) || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            scrollIsOurs = zoom.isZoomedUnderPointer && (zoom.pan(by: delta) || delta == .zero)
            return scrollIsOurs
        }
        if event.phase.contains(.mayBegin) { return zoom.isZoomedUnderPointer }
        if scrollIsOurs { zoom.pan(by: delta) }
        return scrollIsOurs
    }

    /// Pinches go to the window under the pointer, which needn't be the app in front.
    private static func appUnderPointer(_ point: CGPoint) -> String? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let window = windows.first {
            guard $0[kCGWindowLayer as String] as? Int == 0, let bounds = $0[kCGWindowBounds as String] as? NSDictionary else { return false }
            return CGRect(dictionaryRepresentation: bounds)?.contains(point) == true
        }
        return (window?[kCGWindowOwnerPID as String] as? pid_t).flatMap(NSRunningApplication.init(processIdentifier:))?.bundleIdentifier
    }
}

/// Sees events before apps do. This app never switches it on or off, only throws it away: macOS reports a tap being
/// switched off to the tap itself, and answering that by switching it off again never ends.
@MainActor
private final class EventTap {
    private let onStall: () -> Void
    private let handle: (CGEvent) -> Bool
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    init(_ events: NSEvent.EventTypeMask, onStall: @escaping () -> Void, handle: @escaping (CGEvent) -> Bool) {
        self.onStall = onStall
        self.handle = handle
        port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: events.rawValue, callback: { _, type, event, me in
            let me = Unmanaged<EventTap>.fromOpaque(me!).takeUnretainedValue()
            return MainActor.assumeIsolated { me.received(type, event) } ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        source = port.flatMap { CFMachPortCreateRunLoopSource(nil, $0, 0) }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    deinit {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        if let port { CFMachPortInvalidate(port) }
    }

    var isOn: Bool { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    private func received(_ type: CGEventType, _ event: CGEvent) -> Bool {
        // macOS switched it off. Switching it straight back on could make the trackpad wait again, so that's up to `start`.
        if type == .tapDisabledByTimeout { DispatchQueue.main.async { [onStall] in MainActor.assumeIsolated { onStall() } } }
        return type == .tapDisabledByTimeout || type == .tapDisabledByUserInput ? false : handle(event)
    }
}

/// Apps whose own pinch works well. Everything else zooms the screen until told otherwise.
private let pinchesItself = [
    // Browsers, and the web apps they install, such as com.google.Chrome.app.abc
    "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser",
    "com.microsoft.edgemac", "company.thebrowser.Browser", "company.thebrowser.dia", "org.mozilla.firefox", "com.vivaldi.Vivaldi",
    "com.operasoftware.Opera", "com.kagi.kagimacOS", "app.zen-browser.zen",
    "com.apple.Preview", "com.apple.Photos", "com.apple.Maps", "com.apple.freeform", "com.apple.iWork", "com.apple.iphonesimulator",
    "com.apple.FinalCut", "com.apple.logic10", "com.apple.garageband10",
    "com.figma.Desktop", "com.bohemiancoding.sketch3", "com.adobe", "com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint",
    "org.blenderfoundation.blender", "net.sourceforge.skim-app.skim",
]

func pinchesByDefault(_ id: String?) -> Bool {
    guard let id else { return false }
    return pinchesItself.contains { id == $0 || id.hasPrefix($0 + ".") }
}
