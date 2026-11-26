import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let controller = DetailsWindowController(onSync: {}, onGrant: {})
controller.activityOverride = [
    "14:48  [sync] launch     safari=167 chrome=0    +167",
    "14:50  [sync] Chrome quit  safari=167 chrome=167",
    "14:52  [sync] manual     safari=166 chrome=167  -1",
    "14:53  [sync] Chrome quit  safari=166 chrome=166",
    "14:56  [sync] extension  safari=167 chrome=167  +1",
    "15:02  [sync] extension  safari=167 chrome=167"
]

func pngData(_ image: NSImage) -> Data? {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else { return nil }
    return rep.representation(using: .png, properties: [:])
}

func save(_ image: NSImage, _ name: String) {
    guard let data = pngData(image) else { return }
    let url = URL(fileURLWithPath: "docs/\(name)")
    try? data.write(to: url)
    print("wrote", url.path)
}

var synced = SyncOutcome()
synced.at = Date().addingTimeInterval(-120)
synced.safariCount = 167
synced.chromeCount = 167
synced.extensionConnected = true
controller.refresh(synced)
if let image = controller.snapshotImage() { save(image, "screenshot-synced.png") }

var waiting = SyncOutcome()
waiting.at = Date().addingTimeInterval(-90)
waiting.safariCount = 167
waiting.chromeCount = 164
waiting.pending[.chrome] = 3
waiting.chromeSyncActive = false
controller.refresh(waiting)
if let image = controller.snapshotImage() { save(image, "screenshot-waiting.png") }
