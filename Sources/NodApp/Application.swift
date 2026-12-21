import AppKit
import Combine
import LocalAuthentication
import SwiftUI
import NodCore

struct RiseMark: View {
  let nodCount: Int
  @Environment(\.accessibilityReduceMotion) private var reduced

  var body: some View {
    Canvas { context, size in
      let scale = min(size.width / 96, size.height / 64)
      context.translateBy(x: size.width / 2, y: size.height / 2)
      context.scaleBy(x: scale, y: scale)
      context.translateBy(x: -64, y: -64)
      var path = Path()
      path.move(to: CGPoint(x: 26, y: 45))
      path.addLine(to: CGPoint(x: 26, y: 86))
      path.move(to: CGPoint(x: 26, y: 65))
      path.addCurve(to: CGPoint(x: 63, y: 62), control1: CGPoint(x: 26, y: 39), control2: CGPoint(x: 63, y: 36))
      path.addLine(to: CGPoint(x: 63, y: 86))
      path.addLine(to: CGPoint(x: 100, y: 43))
      context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 15, lineCap: .round, lineJoin: .round))
    }
    .keyframeAnimator(initialValue: 0.0, trigger: nodCount) { [reduced] view, angle in
      view.rotationEffect(.degrees(reduced ? 0 : angle), anchor: .leading)
    } keyframes: { _ in
      CubicKeyframe(9, duration: 0.15)
      CubicKeyframe(0, duration: 0.22)
    }
    .accessibilityHidden(true)
  }
}

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate {
  private let panel = ReviewPanel()
  private var item: NSStatusItem!
  private var observations = Set<AnyCancellable>()
  private static let smokeTest = CommandLine.arguments.contains("--smoke-test")
  private let model = AppModel(demo: Application.smokeTest || CommandLine.arguments.contains("--demo"))

  static func main() {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--snapshot" || args.first == "--snapshot-label" {
      do {
        try Snapshots.write(args)
      } catch {
        print("Could not render the sample. \(error.localizedDescription)")
        exit(EXIT_FAILURE)
      }
      return
    }
    if args == ["--version"] {
      print(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development")
      return
    }
    // AppKit aborts during NSApplication initialization without a WindowServer.
    if CGMainDisplayID() == 0 && CGSessionCopyCurrentDictionary() == nil {
      guard smokeTest else {
        print("Nod requires a graphical macOS login. Launch it from Finder.")
        exit(EXIT_FAILURE)
      }
      let model = AppModel(demo: true)
      let renderer = ImageRenderer(content: NodPopover(model: model))
      guard let image = renderer.cgImage, image.width == Int(NodPopover.width), image.height >= 300,
        let resources = Bundle.main.resourceURL,
        FileManager.default.isReadableFile(atPath: resources.appendingPathComponent("NodTemplate.svg").path),
        FileManager.default.isReadableFile(atPath: resources.appendingPathComponent("AppIcon.icns").path)
      else { exit(EXIT_FAILURE) }
      print(
        "Offscreen demo \(image.width)×\(image.height), \(model.queue.pending.count) requests. No GUI session. Menu bar and Touch ID skipped."
      )
      return
    }
    let app = NSApplication.shared
    let delegate = Application()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    if let button = item.button {
      let mark = Bundle.main.url(forResource: "NodTemplate", withExtension: "svg").flatMap { NSImage(contentsOf: $0) }
      mark?.isTemplate = true
      mark?.size = NSSize(width: 20, height: 15)
      button.image = mark
      button.imagePosition = .imageLeading
      button.target = self
      button.action = #selector(toggle)
    }
    panel.onClose = { [weak self] in self?.model.visible = false }
    model.$queue.combineLatest(model.$preparing, model.$status).sink { [weak self] queue, count, status in
      guard let self, let button = self.item.button else { return }
      let pending = queue.pending.count
      let label = pending > 0 ? String(pending) : count > 0 ? "…" : ""
      button.title = (button.image == nil ? "Nod" : "") + (label.isEmpty ? "" : " " + label)
      button.toolTip = status.isEmpty ? "Nod · \(pending) pending" : status
      button.setAccessibilityLabel("Nod, \(pending) pending requests")
    }.store(in: &observations)
    model.$busy.sink { [weak self] busy in
      self?.panel.staysOpen = busy
    }.store(in: &observations)
    model.onReviewReady = { [weak self] in self?.showPopover() }
    model.start()
    if model.demo { showPopover() }
    if Self.smokeTest {
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(750))
        let size = panel.frame.size
        let icon = item.button?.image?.isTemplate == true
        let auth = LAContext()
        let capable =
          auth.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
          && auth.biometryType == .touchID
        print("Menu template \(icon), popover \(panel.isVisible), size \(size), Touch ID available \(capable)")
        let ok =
          model.demo && model.queue.pending.count == 3 && icon && panel.isVisible
          && size.width >= NodPopover.width && size.height >= 300
        if !ok { exit(EXIT_FAILURE) }
        NSApp.terminate(nil)
      }
    }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard model.canQuit else { return .terminateCancel }
    if !model.queue.pending.isEmpty && !Self.smokeTest {
      let alert = NSAlert()
      alert.messageText = "Quit Nod and deny pending requests?"
      alert.informativeText = "All requests still pending when Nod quits will be denied."
      alert.addButton(withTitle: "Keep Reviewing")
      alert.addButton(withTitle: "Quit and Deny").hasDestructiveAction = true
      guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
    }
    guard model.beginShutdown() else { return .terminateCancel }
    if model.demo { return .terminateNow }
    Task { @MainActor in
      await model.finishShutdown()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  func applicationWillTerminate(_ notification: Notification) { model.stopHeartbeat() }

  @objc private func toggle() {
    if panel.isVisible { panel.dismiss(); return }
    showPopover()
  }

  private func showPopover() {
    guard !panel.isVisible, let button = item.button else { return }
    // New arrivals should open Inbox even when the user opted to open the popover manually.
    if model.hasNewReviewsWhileClosed || !panel.hasContent {
      panel.setContent(NodPopover(model: model))
    }
    model.visible = true
    NSApp.activate()
    panel.show(below: button)
  }
}
