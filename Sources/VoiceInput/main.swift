import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())

if let first = arguments.first, first.hasPrefix("--") {
    Task { @MainActor in
        exit(await CommandLineTool.run(arguments))
    }
    dispatchMain()
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
