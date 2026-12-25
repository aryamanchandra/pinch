import AppKit

/// Which part of a display is on screen: the point in the middle, and how much it's enlarged.
struct Viewport: Equatable {
    var center: CGPoint
    var factor: CGFloat
    let display: CGRect

    init(_ display: CGRect) {
        center = CGPoint(x: display.midX, y: display.midY)
        factor = 1
        self.display = display
    }

    /// Where the middle can be without showing anything past the display's edges.
    private var xs: ClosedRange<CGFloat> { let half = display.width / 2 / factor; return (display.minX + half)...max(display.maxX - half, display.minX + half) }
    private var ys: ClosedRange<CGFloat> { let half = display.height / 2 / factor; return (display.minY + half)...max(display.maxY - half, display.minY + half) }
    private mutating func clamp() {
        center = CGPoint(x: min(max(center.x, xs.lowerBound), xs.upperBound), y: min(max(center.y, ys.lowerBound), ys.upperBound))
    }

    /// Changes the zoom while whatever is at `glass`, a place on the physical display, stays there.
    mutating func zoom(to new: CGFloat, around glass: CGPoint) {
        center.x += (glass.x - display.midX) * (1 / factor - 1 / new)
        center.y += (glass.y - display.midY) * (1 / factor - 1 / new)
        factor = new
        clamp()
    }

    /// Moves the picture by a distance on the physical display.
    mutating func pan(by delta: CGVector) {
        center.x -= delta.dx / factor
        center.y -= delta.dy / factor
        clamp()
    }

    /// The nearest view macOS can show, as it only takes whole points. Rounding outwards at the edges keeps them in reach.
    var middleInWholePoints: CGPoint {
        func whole(_ value: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
            value <= range.lowerBound ? value.rounded(.down) : value >= range.upperBound ? value.rounded(.up) : value.rounded()
        }
        return CGPoint(x: whole(center.x, xs), y: whole(center.y, ys))
    }
    var shown: Viewport {
        var view = self
        view.center = middleInWholePoints
        view.clamp()
        return view
    }

    /// Where the pointer is on the physical display. While zoomed, macOS reports the spot in the app that it points at instead.
    func glass(_ reported: CGPoint) -> CGPoint {
        CGPoint(x: min(max((reported.x - center.x) * factor + display.midX, display.minX), display.maxX),
                y: min(max((reported.y - center.y) * factor + display.midY, display.minY), display.maxY))
    }
}

/// Zooms the whole screen the way macOS's own Zoom does, so apps can't tell and clicks land where they should.
@MainActor
final class Zoom: NSObject {
    static let limit: CGFloat = 12

    // ponytail: private calls, as there's no public way to zoom the live screen. If a macOS update removes them,
    // `init` returns nil and the app says so. The fallback would be magnifying a ScreenCaptureKit stream in a window.
    private typealias Connection = @convention(c) () -> Int32
    // The versions without "ForDisplay" zoom every display at once, and get the edges wrong if there's more than one.
    /// Connection, display, and then what comes back: the centre, the factor, and whether the picture is smoothed.
    private typealias Get = @convention(c) (Int32, CGDirectDisplayID, UnsafeMutablePointer<CGPoint>, UnsafeMutablePointer<CGFloat>, UnsafeMutablePointer<Bool>) -> Int32
    /// Connection, display, centre in whole points, whether to smooth the picture, whether the pointer keeps its place
    /// in the app (1) or on the glass (0), factor, and seconds to animate for.
    private typealias Set = @convention(c) (Int32, CGDirectDisplayID, UnsafePointer<CGPoint>, Int32, Int32, CGFloat, CGFloat) -> Int32
    private let connection: Int32, get: Get, set: Set

    private var display = CGMainDisplayID()
    private(set) var view = Viewport(CGDisplayBounds(CGMainDisplayID()))
    /// Smoothing is a setting of macOS's own Zoom, so it's passed on unchanged.
    private var smooth = true
    private var link: CADisplayLink?
    var onChange: (Bool) -> Void = { _ in }

    override init() { fatalError("use init(system:)") }

    init?(system: Void) {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let connection = dlsym(library, "SLSMainConnectionID"),
              let get = dlsym(library, "SLSGetZoomParametersForDisplay"), let set = dlsym(library, "SLSSetZoomParametersForDisplay") else { return nil }
        self.connection = unsafeBitCast(connection, to: Connection.self)()
        self.get = unsafeBitCast(get, to: Get.self)
        self.set = unsafeBitCast(set, to: Set.self)
        super.init()
        // The screen stays zoomed if the app is killed, so put it right next time.
        if UserDefaults.standard.bool(forKey: "zoomed") {
            for display in Self.displays() where current(display).factor > 1 { look(at: display); reset() }
            UserDefaults.standard.set(false, forKey: "zoomed")
        }
    }

    /// What macOS says is on a display.
    private func current(_ display: CGDirectDisplayID) -> (center: CGPoint, factor: CGFloat, smooth: Bool) {
        var center = CGPoint.zero, factor: CGFloat = 1, smooth = true
        return get(connection, display, &center, &factor, &smooth) == 0 ? (center, factor, smooth) : (.zero, 1, true)
    }
    var current: (center: CGPoint, factor: CGFloat, smooth: Bool) { current(display) }
    var isZoomed: Bool { view.factor > 1 }

    /// Whether what's under the pointer is zoomed. It may be on another display.
    var isZoomedUnderPointer: Bool { isZoomed && CGEvent(source: nil).map { view.display.contains($0.location) } == true }

    private func look(at display: CGDirectDisplayID) {
        self.display = display
        view = Viewport(CGDisplayBounds(display))
        smooth = current.smooth
    }

    /// Gets ready to zoom the display that the pointer is on. Fails if macOS's own Zoom is using it.
    func begin() -> Bool {
        if isZoomedUnderPointer { return true }
        guard let pointer = CGEvent(source: nil)?.location,
              let display = Self.displays().first(where: { CGDisplayBounds($0).contains(pointer) }) else { return false }
        if isZoomed { reset() } // one display at a time
        guard current(display).factor == 1 else { return false }
        look(at: display)
        return true
    }

    /// Multiplies the zoom, keeping whatever is under the pointer in place.
    func zoom(by change: CGFloat) {
        stopGliding()
        zoom(to: view.factor * change)
    }

    /// Moves the view, and returns whether there was anything left to see that way.
    @discardableResult
    func pan(by delta: CGVector) -> Bool {
        let before = view
        view.pan(by: delta)
        if view.middleInWholePoints != before.middleInWholePoints { show() }
        let moved = CGVector(dx: view.center.x - before.center.x, dy: view.center.y - before.center.y)
        return abs(abs(delta.dx) > abs(delta.dy) ? moved.dx : moved.dy) > 0.001
    }

    /// Glides back to normal.
    func zoomOut() {
        guard isZoomed, link == nil else { return }
        link = NSScreen.main?.displayLink(target: self, selector: #selector(glide))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func glide() { zoom(to: view.factor < 1.01 ? 1 : 1 + (view.factor - 1) * 0.8) }

    private func stopGliding() {
        link?.invalidate()
        link = nil
    }

    /// Fingers rarely stop at exactly 1×, so close enough counts.
    func settle() { if view.factor < 1.03 { zoomOut() } }

    /// Also called when only the brightness changes, which is no reason to zoom out.
    func displaysChanged() {
        if isZoomed, !Self.displays().contains(display) || CGDisplayBounds(display) != view.display { reset() }
    }

    func reset() {
        view = Viewport(view.display)
        show()
        changed(to: false)
    }

    private func zoom(to wanted: CGFloat) {
        guard let pointer = CGEvent(source: nil)?.location else { return }
        let was = isZoomed
        view.zoom(to: min(max(wanted, 1), Self.limit), around: view.shown.glass(pointer))
        show()
        if was != isZoomed { changed(to: isZoomed) }
    }

    private func show() {
        var middle = view.middleInWholePoints
        _ = set(connection, display, &middle, smooth ? 1 : 0, 0, view.factor, 0)
    }

    private func changed(to zoomed: Bool) {
        if !zoomed { stopGliding() }
        UserDefaults.standard.set(zoomed, forKey: "zoomed")
        onChange(zoomed)
    }

    private static func displays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }
}
