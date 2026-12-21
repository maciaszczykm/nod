import ServiceManagement
import SwiftUI

struct Preferences {
  var showHashes = true
  var fullHashes = false
  var autoOpen = true

  init(defaults: UserDefaults? = nil) {
    guard let defaults else { return }
    showHashes = defaults.object(forKey: "showHashes") as? Bool ?? true
    fullHashes = defaults.bool(forKey: "fullHashes")
    autoOpen = defaults.object(forKey: "autoOpen") as? Bool ?? true
  }

  func save(to defaults: UserDefaults) {
    defaults.set(showHashes, forKey: "showHashes")
    defaults.set(fullHashes, forKey: "fullHashes")
    defaults.set(autoOpen, forKey: "autoOpen")
  }
}

struct SettingRow: View {
  let title: String
  let detail: String
  @Binding var isOn: Bool

  init(_ title: String, _ detail: String, isOn: Binding<Bool>) {
    self.title = title
    self.detail = detail
    _isOn = isOn
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var enabled
  @ViewState private var hovering = false
  private let theme = AyuTheme()

  var body: some View {
    Button {
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { isOn.toggle() }
    } label: {
      HStack(spacing: 14) {
        VStack(alignment: .leading, spacing: 4) {
          Text(title).font(.system(size: 13, weight: .medium))
          Text(detail).font(.system(size: 12)).foregroundStyle(theme.mutedText)
        }
        Spacer(minLength: 0)
        Capsule()
          .fill(isOn ? theme.accentInk : theme.controlHoverFill)
          .frame(width: 34, height: 20)
          .overlay(alignment: isOn ? .trailing : .leading) {
            Circle().fill(isOn ? theme.buttonText : theme.subText).frame(width: 14, height: 14).padding(3)
          }
          .brightness(hovering && enabled ? 0.1 : 0)
      }
      .frame(minHeight: 62)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityRepresentation {
      Toggle(title, isOn: $isOn).toggleStyle(.switch).accessibilityHint(detail)
    }
  }
}

struct LoginSetting: View {
  @ObservedObject var model: AppModel
  @ViewState private var status: SMAppService.Status = .notRegistered
  @ViewState private var error: String?
  @ViewState private var updating = false

  var body: some View {
    if model.demo {
      SettingRow("Launch at login", "Simulated in demo mode. Login items stay unchanged.", isOn: $model.demoLogin)
    } else {
      LoginStatusRow(status: status, error: error, update: update)
        .disabled(updating)
        .onAppear { status = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
          status = SMAppService.mainApp.status
        }

    }
  }

  private func update(_ enabled: Bool) {
    updating = true
    error = nil
    Task { @MainActor in
      do {
        if enabled { try SMAppService.mainApp.register() } else { try await SMAppService.mainApp.unregister() }
      } catch {
        self.error = "Could not change launch at login. " + error.localizedDescription
      }
      status = SMAppService.mainApp.status
      updating = false
    }
  }
}

struct LoginStatusRow: View {
  let status: SMAppService.Status
  let error: String?
  let update: (Bool) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SettingRow(
        "Launch at login",
        status == .requiresApproval ? "Needs approval in System Settings." : "Start Nod when you sign in to your Mac.",
        isOn: Binding(
          get: { status == .enabled || status == .requiresApproval },
          set: update
        )
      )
      if status == .requiresApproval {
        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
          .buttonStyle(ActionStyle(fill: AyuTheme().controlFill, ink: AyuTheme().subText))
          .padding(.bottom, 12)
      }
      if let error {
        Text(error).font(.caption).foregroundStyle(AyuTheme().badInk)
          .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
      }
    }
  }
}
