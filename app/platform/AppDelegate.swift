import Cocoa
import FlutterMacOS
import Vision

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
      } else if call.method == "ocr" {
        guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else { result(nil); return }
        DispatchQueue.global(qos: .userInitiated).async {
          let lines = AppDelegate.recognize(path: path)
          DispatchQueue.main.async { result(lines) }
        }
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
    let kinds = ["pdf", "epub", "mobi", "azw", "azw3", "prc", "fb2", "fbz", "cbz", "cbr", "cb7", "cbt", "djvu", "djv", "kfx", "azw8", "txt", "html", "htm", "xhtml", "fb2.zip"]
    let pdfs = paths.filter { p in kinds.contains { p.lowercased().hasSuffix("." + $0) } }
    if pdfs.isEmpty { return }
    attachChannel()
    if let ch = channel, dartReady {
      ch.invokeMethod("openPaths", arguments: pdfs)
    } else {
      pending.append(contentsOf: pdfs)
    }
  }

  /// Apple Vision OCR: lines with word boxes in image pixels (top-left origin).
  static func recognize(path: String) -> [[String: Any]] {
    guard let img = NSImage(contentsOfFile: path),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
    let w = Double(cg.width), h = Double(cg.height)
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = true
    let handler = VNImageRequestHandler(cgImage: cg, options: [:])
    do { try handler.perform([req]) } catch { return [] }
    func box(_ r: CGRect) -> [String: Double] {
      return ["x": Double(r.minX) * w, "y": (1 - Double(r.maxY)) * h, "w": Double(r.width) * w, "h": Double(r.height) * h]
    }
    var out: [[String: Any]] = []
    for obs in req.results ?? [] {
      guard let cand = obs.topCandidates(1).first else { continue }
      let s = cand.string
      var words: [[String: Any]] = []
      s.enumerateSubstrings(in: s.startIndex..<s.endIndex, options: .byWords) { sub, range, _, _ in
        guard let sub = sub, let rect = try? cand.boundingBox(for: range) else { return }
        var m: [String: Any] = ["t": sub]
        for (k, v) in box(rect.boundingBox) { m[k] = v }
        words.append(m)
      }
      var line: [String: Any] = ["t": s, "words": words]
      for (k, v) in box(obs.boundingBox) { line[k] = v }
      out.append(line)
    }
    return out
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
