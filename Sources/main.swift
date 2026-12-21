import AppKit

if CommandLine.arguments.contains("--native-host")
    || CommandLine.arguments.contains(where: { $0.hasPrefix("chrome-extension://") }) {
    NativeHost.run()
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
