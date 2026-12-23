import AppKit

if CommandLine.arguments.contains("--terminal-device-stdio") {
    Task { @MainActor in
        exit(await runCoreTerminalDeviceBridge())
    }
    dispatchMain()
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
