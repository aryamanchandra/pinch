import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
if CommandLine.arguments.contains("--selftest") {
    NSApplication.shared.setActivationPolicy(.accessory)
    Task { @MainActor in await selfTest() }
    NSApplication.shared.run()
}
PinchApp.main()
