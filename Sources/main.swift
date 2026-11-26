import AppKit

if CommandLine.arguments.contains("--native-host") {
    NativeHost.run()
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
