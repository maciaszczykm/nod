import AppKit
import Combine
import SwiftUI

/// A popover without the system arrow and frame, so NodPopover draws the only visible edge.
@MainActor
final class ReviewPanel: NSPanel {
  /// Keeps the panel open while an approval is running.
  var staysOpen = false
  var onClose: (() -> Void)?

  private weak var anchor: NSStatusBarButton?
  private var controller: NSHostingController<NodPopover>?
  private var sizeObservation: AnyCancellable?
  private var observations = Set<AnyCancellable>()
  private var clickMonitor: Any?

  var hasContent: Bool { controller != nil }

  init() {
    super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    title = "Nod"
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    // Touch ID can deactivate Nod while the batch still needs to stay visible.
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    level = .floating
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    appearance = NSAppearance(named: .darkAqua)
    animationBehavior = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .none : .utilityWindow
    NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification).sink { [weak self] _ in
      self?.dismissUnlessBusy()
    }.store(in: &observations)
    // The status item moves when its count changes or other menu bar items appear.
    NotificationCenter.default.publisher(for: NSWindow.didMoveNotification).sink { [weak self] notification in
      guard let self, self.isVisible, let window = notification.object as? NSWindow, window === self.anchor?.window
      else { return }
      self.place(self.frame.size)
    }.store(in: &observations)
  }

  override var canBecomeKey: Bool { true }

  override func cancelOperation(_ sender: Any?) { dismissUnlessBusy() }

  func setContent(_ view: NodPopover) {
    let controller = NSHostingController(rootView: view)
    controller.sizingOptions = .preferredContentSize
    self.controller = controller
    contentView = controller.view
    // Wait for the current layout pass before resizing its window.
    sizeObservation = controller.publisher(for: \.preferredContentSize)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] size in
        guard let self, self.isVisible else { return }
        self.place(size)
      }
  }

  func show(below button: NSStatusBarButton) {
    guard let controller else { return }
    anchor = button
    place(controller.sizeThatFits(in: CGSize(width: NodPopover.width, height: 640)))
    makeKeyAndOrderFront(nil)
    if clickMonitor == nil {
      clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
        MainActor.assumeIsolated {
          // The status item action handles its own click. Closing here would reopen the panel.
          guard let self, self.anchorFrame?.contains(NSEvent.mouseLocation) != true else { return }
          self.dismissUnlessBusy()
        }
      }
    }
  }

  func dismiss() {
    guard isVisible else { return }
    if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    clickMonitor = nil
    orderOut(nil)
    onClose?()
  }

  private func dismissUnlessBusy() {
    if !staysOpen { dismiss() }
  }

  private var anchorFrame: NSRect? {
    guard let anchor, let window = anchor.window else { return nil }
    return window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
  }

  /// Centers the panel under the status item. Its top edge stays put as the height changes.
  private func place(_ size: NSSize) {
    guard size.width > 0, size.height > 0, let anchorFrame else { return }
    var x = anchorFrame.midX - size.width / 2
    if let bounds = (anchor?.window?.screen ?? NSScreen.main)?.visibleFrame {
      x = max(bounds.minX + 8, min(x, bounds.maxX - size.width - 8))
    }
    let target = NSRect(x: x.rounded(), y: anchorFrame.minY - 6 - size.height, width: size.width, height: size.height)
    guard target != frame else { return }
    setFrame(target, display: true)
    invalidateShadow()
  }
}
