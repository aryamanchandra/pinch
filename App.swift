import ServiceManagement
import SwiftUI

@MainActor
final class Model: ObservableObject {
    enum Status { case off, needsPermission, ready, zoomed, paused, unsupported }

    @AppStorage("enabled") var enabled = true { didSet { sync() } }
    @AppStorage("askedForPermission") private var askedForPermission = false
    @Published private(set) var status = Status.off
    @Published private(set) var loginError: String?
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    /// The app used last, which is the one the settings are about.
    @Published private(set) var app: NSRunningApplication?
    /// What was picked for each app, by bundle identifier. True leaves pinching to the app.
    @Published private var choices = UserDefaults.standard.dictionary(forKey: "choices") as? [String: Bool] ?? [:] {
        didSet { UserDefaults.standard.set(choices, forKey: "choices") }
    }

    private let zoom = Zoom(system: ())
    private lazy var tap = zoom.map { PinchTap(zoom: $0) { [weak self] in self?.appKeepsPinch($0) ?? false } }
    private var retry: Timer?
    private var pauses: Set<String> = []
    private var awake: NSObjectProtocol?

    func start() {
        // macOS slows down apps with no windows, and gestures wait for this one.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Watching for pinches")
        zoom?.onChange = { [weak self] in self?.status = $0 ? .zoomed : self?.enabled == true ? .ready : .off }
        use(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.use(app) }
        }
        // Back to normal size, and hands off, whenever nobody's looking. The password field could be out of view otherwise.
        let lock = DistributedNotificationCenter.default(), workspace = NSWorkspace.shared.notificationCenter
        pause("locked", from: .init("com.apple.screenIsLocked"), until: .init("com.apple.screenIsUnlocked"), lock)
        pause("asleep", from: NSWorkspace.willSleepNotification, until: NSWorkspace.didWakeNotification, workspace)
        pause("dark", from: NSWorkspace.screensDidSleepNotification, until: NSWorkspace.screensDidWakeNotification, workspace)
        pause("switched", from: NSWorkspace.sessionDidResignActiveNotification, until: NSWorkspace.sessionDidBecomeActiveNotification, workspace)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.zoom?.displaysChanged() }
        }
        // Notices the permission being given or taken away, and macOS switching the tap off.
        retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.enabled, self.pauses.isEmpty, let tap = self.tap else { return }
                let working = AXIsProcessTrusted() && tap.start()
                if working == (self.status == .needsPermission) { self.sync() }
            }
        }
        sync()
    }

    private func pause(_ reason: String, from: Notification.Name, until: Notification.Name, _ center: NotificationCenter) {
        for (name, starts) in [(from, true), (until, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if starts { self.pauses.insert(reason) } else { self.pauses.remove(reason) }
                    self.sync()
                }
            }
        }
    }

    private func use(_ app: NSRunningApplication?) {
        if let app, app != .current, app.bundleIdentifier != nil { self.app = app }
    }

    func reset() { if zoom?.isZoomed == true, status == .zoomed { zoom?.reset() } }

    private func sync() {
        guard let tap else { status = .unsupported; return }
        reset()
        if enabled, pauses.isEmpty, AXIsProcessTrusted(), tap.start() {
            status = .ready
        } else {
            tap.stop()
            status = !enabled ? .off : pauses.isEmpty ? .needsPermission : .paused
        }
    }

    func askForPermission() {
        // macOS's prompt has its own button to System Settings, and lists the app there. After that, go straight there.
        if !askedForPermission {
            askedForPermission = true
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        } else {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }

    func appKeepsPinch(_ id: String?) -> Bool { id.flatMap { choices[$0] } ?? pinchesByDefault(id) }

    func setAppKeepsPinch(_ id: String, _ keeps: Bool) { choices[id] = keeps }

    func setOpensAtLogin(_ on: Bool) {
        loginError = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { loginError = error.localizedDescription }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    var statusText: String {
        switch status {
        case .off: "Off"
        case .needsPermission: "Needs permission to notice pinches"
        case .ready: "Pinch to zoom in"
        case .zoomed: "Scroll to move around. Pinch or double-tap with two fingers to zoom out."
        case .paused: "Paused while the screen is locked or asleep"
        case .unsupported: "Can't zoom the screen on this version of macOS"
        }
    }

    var icon: String {
        switch status {
        case .ready: "plus.magnifyingglass"
        case .zoomed, .off, .paused: "minus.magnifyingglass"
        case .needsPermission, .unsupported: "exclamationmark.triangle"
        }
    }
}

struct Panel: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pinch").font(.headline)
                    Text(model.statusText).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Pinch to zoom", isOn: $model.enabled).toggleStyle(.switch).labelsHidden()
            }
            if model.status == .needsPermission {
                Text("macOS calls this accessibility. Pinch only looks at trackpad gestures, never at what you type.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Allow Accessibility…") { model.askForPermission() }.buttonStyle(.borderedProminent)
            }
            if let app = model.app, let id = app.bundleIdentifier {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Pinching in \(app.localizedName ?? id)")
                    Picker("Pinching in \(app.localizedName ?? id)", selection: Binding(get: { model.appKeepsPinch(id) }, set: { model.setAppKeepsPinch(id, $0) })) {
                        Text("Zooms the screen").tag(false)
                        Text("Zooms the app").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    Text("Hold Control while pinching to zoom the screen in any app.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!model.enabled)
            }
            Divider()
            Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: model.setOpensAtLogin))
            if let error = model.loginError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let model = Model()
    private var terminated: DispatchSourceSignal?
    @MainActor private lazy var window: NSWindow = {
        let window = NSWindow(contentViewController: NSHostingController(rootView: Panel(model: Self.model)))
        window.title = "Pinch"
        window.titleVisibility = .hidden // the panel shows the name already
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }()

    func applicationDidFinishLaunching(_: Notification) {
        MainActor.assumeIsolated {
            Self.model.start()
            if Self.model.status == .needsPermission { showWindow() }
        }
        // `kill` would otherwise skip applicationWillTerminate and leave the screen zoomed.
        signal(SIGTERM, SIG_IGN)
        terminated = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminated?.setEventHandler { NSApp.terminate(nil) }
        terminated?.resume()
    }

    func applicationWillTerminate(_: Notification) { MainActor.assumeIsolated { Self.model.reset() } }

    /// Opening the app again shows its settings, in case the menu bar is too full for the icon.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        MainActor.assumeIsolated { showWindow() }
        return false
    }

    @MainActor private func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

struct PinchApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @ObservedObject private var model = AppDelegate.model

    var body: some Scene {
        MenuBarExtra { Panel(model: model) } label: {
            Image(systemName: model.icon).accessibilityLabel("Pinch, \(model.statusText)")
        }
        .menuBarExtraStyle(.window)
    }
}
