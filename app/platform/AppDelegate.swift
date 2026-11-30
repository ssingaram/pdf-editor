import Cocoa
import FlutterMacOS

// Collects PDFs opened from Finder (double-click / Open With) and hands them to
// Flutter on the "pdf_editor/open" channel.
@main
class AppDelegate: FlutterAppDelegate {
  private var pending: [String] = []
  private var channel: FlutterMethodChannel?
  private var dartReady = false

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    attachChannel()
  }

  private func attachChannel() {
    guard channel == nil,
          let controller = mainFlutterWindow?.contentViewController as? FlutterViewController else { return }
    let ch = FlutterMethodChannel(name: "pdf_editor/open", binaryMessenger: controller.engine.binaryMessenger)
    ch.setMethodCallHandler { [weak self] call, result in
      if call.method == "getPending" {
        self?.dartReady = true
        result(self?.pending.isEmpty == false ? self?.pending : nil)
        self?.pending.removeAll()
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    channel = ch
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    deliver(urls.filter { $0.isFileURL }.map { $0.path })
    super.application(application, open: urls)
  }

  private func deliver(_ paths: [String]) {
    let pdfs = paths.filter { $0.lowercased().hasSuffix(".pdf") }
    if pdfs.isEmpty { return }
    attachChannel()
    if let ch = channel, dartReady {
      ch.invokeMethod("openPaths", arguments: pdfs)
    } else {
      pending.append(contentsOf: pdfs)
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
