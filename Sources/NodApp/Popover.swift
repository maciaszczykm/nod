import AppKit
import NodCore
import SwiftUI

struct NodPopover: View {
  @ObservedObject var model: AppModel

  static let width: CGFloat = 600
  private let railWidth: CGFloat = 53
  fileprivate static let contentInset: CGFloat = 19
  private let outline = RoundedRectangle(cornerRadius: 16, style: .circular)
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @ViewState private var activeTab: PopoverTab
  @ViewState private var confirmingDeny = false
  @ViewState private var expandedQueueIDs: Set<UUID> = []
  @ViewState private var expandedHistoryIDs: Set<UUID> = []
  @ViewState private var dismissedStatus: String?
  @ViewState private var markGlow = false

  init(model: AppModel, initialTab: PopoverTab = .queue, confirmingDeny: Bool = false) {
    self.model = model
    _confirmingDeny = ViewState(initialValue: confirmingDeny)
    _activeTab = ViewState(initialValue: initialTab)
  }

  private let theme = AyuTheme()

  // Without pending requests, match Settings so switching tabs doesn't resize the panel.
  // Otherwise only reserve space for the rail.
  private var minimumHeight: CGFloat {
    if pendingReviews.isEmpty && !model.busy { return 302 }
    return model.demo ? 258 : 220
  }

  private var minimumListHeight: CGFloat { minimumHeight - 57 }

  private var pendingReviews: [Review] {
    model.queue.pending
  }

  private var activeReviews: [Review] {
    model.queue.active
  }

  private var selectedReviews: [Review] {
    pendingReviews.filter { model.queue.selected.contains($0.id) }
  }

  private var allSelected: Bool {
    !pendingReviews.isEmpty && selectedReviews.count == pendingReviews.count
  }

  private var displayedQueueReviews: [Review] {
    if model.busy {
      return activeReviews.isEmpty ? selectedReviews : activeReviews
    }
    if confirmingDeny {
      return selectedReviews
    }
    return pendingReviews
  }

  private var effectiveTab: PopoverTab {
    model.busy ? .queue : activeTab
  }

  private var visibleStatus: String? {
    let trimmed = model.status.trimmingCharacters(in: .whitespacesAndNewlines)
    if model.statusTone == .success && pendingReviews.isEmpty { return nil }
    guard !model.busy, !trimmed.isEmpty, dismissedStatus != trimmed else {
      return nil
    }
    return trimmed
  }

  private var hasMultipleAccounts: Bool {
    Set(selectedReviews.map { $0.account.lowercased() }).count > 1
  }

  private var showRowAccounts: Bool {
    model.busy || confirmingDeny || Set(pendingReviews.map { $0.account.lowercased() }).count > 1
  }

  private var queueMaxListHeight: CGFloat {
    var reserve: CGFloat = 0
    if visibleStatus != nil { reserve += 50 }
    if model.preparing > 0 { reserve += 38 }
    return max(200, 420 - reserve)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let statusText = visibleStatus {
        StatusNoticeBanner(
          message: statusText,
          tone: model.statusTone,
          theme: theme,
          onDismiss: {
            withMotion {
              dismissedStatus = statusText
            }
          }
        )
        .padding(.top, 10)
        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
      }

      if model.preparing > 0 && (!pendingReviews.isEmpty || model.busy || effectiveTab != .queue) {
        PreparingBanner(count: model.preparing, theme: theme, reduceMotion: reduceMotion)
          .padding(.top, 10)
      }

      // Only the visible tab should contribute to the popover's preferred height.
      switch effectiveTab {
      case .queue: queueContent
      case .history: historyContent.onExitCommand { activeTab = .queue }
      case .settings: settings.onExitCommand { activeTab = .queue }
      }
    }
    .padding(.horizontal, Self.contentInset)
    .padding(.leading, railWidth)
    .frame(width: Self.width - 2)
    // Measure the content before reserving room for the rail. Otherwise a short
    // scroll view can expand to its maximum and push the actions outside the clip.
    .frame(maxHeight: 638, alignment: .top)
    .fixedSize(horizontal: false, vertical: true)
    .frame(minHeight: minimumHeight, alignment: .top)
    .overlay(alignment: .leading) { sidebar }
    .background(theme.cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 15, style: .circular))
    .padding(1)
    .background(theme.outline)
    .clipShape(outline)
    .foregroundStyle(theme.subText)
    .tint(theme.accentInk)
    .environment(\.colorScheme, .dark)
    .onReceive(model.$visible) { visible in
      if !visible { confirmingDeny = false }
    }
    .onChange(of: model.status) { _, newValue in
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty && dismissedStatus != nil && dismissedStatus != trimmed {
        dismissedStatus = nil
      }
      if trimmed.isEmpty {
        dismissedStatus = nil
      }
    }
    .onChange(of: model.busy) { _, isBusy in
      if isBusy {
        confirmingDeny = false
        if activeTab != .queue {
          activeTab = .queue
        }
      }
    }
    .onChange(of: model.queue.selected) { _, _ in
      if confirmingDeny && selectedReviews.isEmpty {
        confirmingDeny = false
      }
    }
    .onChange(of: model.nodCount) { oldCount, newCount in
      guard newCount > oldCount, !reduceMotion else { return }
      withAnimation(.easeOut(duration: 0.22)) {
        markGlow = true
      }
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(520))
        withAnimation(.easeOut(duration: 0.35)) {
          markGlow = false
        }
      }
    }
  }

  private var sidebar: some View {
    VStack(spacing: 4) {
      RiseMark(nodCount: model.nodCount)
        .frame(width: 21, height: 15)
        .foregroundStyle(theme.accentInk)
        .shadow(color: theme.accentInk.opacity(markGlow ? 0.6 : 0), radius: 5)
        .padding(.top, 5)
        .padding(.bottom, 15)
      navigation(.queue, "Inbox", "tray", pendingReviews.count)
        .keyboardShortcut("1", modifiers: .command)
        .overlay(alignment: .topTrailing) {
          if effectiveTab != .queue && !pendingReviews.isEmpty {
            Text("\(pendingReviews.count)")
              .font(.system(size: 10, weight: .bold))
              .foregroundStyle(theme.buttonText)
              .frame(width: 15, height: 15)
              .background(theme.accentInk, in: Circle())
              .allowsHitTesting(false)
              .accessibilityHidden(true)
          }
        }
      navigation(.history, "Activity", "clock.arrow.circlepath", model.queue.history.count)
        .keyboardShortcut("2", modifiers: .command)
      navigation(.settings, "Settings", "gearshape")
        .keyboardShortcut(",", modifiers: .command)
      Spacer(minLength: 4)
      if model.demo {
        railButton("Add a demo request", "plus") {
          model.addDemo()
          activeTab = .queue
          confirmingDeny = false
        }
        .disabled(model.busy || pendingReviews.count >= 8)
      }
      railButton("Quit Nod", "power", destructive: true) { NSApp.terminate(nil) }
        .keyboardShortcut("q", modifiers: .command)
        .disabled(!model.canQuit)
        .help(model.canQuit ? "Quit Nod (⌘Q)" : "Wait for the current operation to finish")
    }
    .padding(.vertical, 12)
    .frame(width: railWidth)
    .frame(maxHeight: .infinity)
    .background(theme.rail)
    .overlay(alignment: .trailing) { Rectangle().fill(theme.hairline).frame(width: 1) }
  }

  private func navigation(_ tab: PopoverTab, _ title: String, _ symbol: String, _ count: Int? = nil) -> some View {
    let selected = effectiveTab == tab
    let label = count.map { "\(title) (\($0))" } ?? title
    return railButton(label, symbol, selected: selected) {
      confirmingDeny = false
      activeTab = tab
    }
    .disabled(model.busy)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func railButton(
    _ label: String, _ symbol: String, selected: Bool = false, destructive: Bool = false,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 15))
        .frame(width: 34, height: 34)
        .contentShape(Rectangle())
    }
    .buttonStyle(RailStyle(selected: selected, destructive: destructive))
    .accessibilityLabel(label)
    .help(label)
  }

  private var settings: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Settings")
        .font(.system(size: 15, weight: .semibold))
        .tracking(-0.35)
        .foregroundStyle(theme.titleText)
        .frame(height: 44)
      settingRule
      SettingRow("Show commit IDs", "Display an ID for each outgoing commit.", isOn: $model.preferences.showHashes)
      settingRule
      SettingRow(
        "Show full commit IDs", "Use all 40 characters instead of the short ID.", isOn: $model.preferences.fullHashes
      )
      .disabled(!model.preferences.showHashes)
      .opacity(model.preferences.showHashes ? 1 : 0.45)
      settingRule
      LoginSetting(model: model)
      settingRule
      SettingRow(
        "Open Inbox automatically", "Show the popover when a new request is ready.", isOn: $model.preferences.autoOpen)
    }
    .padding(.bottom, 6)
  }

  private var settingRule: some View {
    Rectangle().fill(theme.hairline).frame(height: 1)
  }

  @ViewBuilder
  private var queueContent: some View {
    if model.busy || !pendingReviews.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        if confirmingDeny {
          Text("Deny \(requestCount(selectedReviews.count))?").font(.headline).padding(.top, 12)
        }
        if !displayedQueueReviews.isEmpty {
          AdaptiveScrollView(maxHeight: queueMaxListHeight) {
            VStack(spacing: 0) {
              ForEach(Array(displayedQueueReviews.enumerated()), id: \.element.id) { index, review in
                if index > 0 {
                  Rectangle()
                    .fill(theme.hairline)
                    .frame(height: 1)
                }

                ReviewCardRow(
                  preferences: model.preferences,
                  showAccount: showRowAccounts,
                  review: review,
                  mode: .pending(
                    selected: model.queue.selected.contains(review.id),
                    interactive: !model.busy && !confirmingDeny,
                    onToggle: {
                      withMotion {
                        model.toggle(review.id)
                      }
                    }
                  ),
                  isExpanded: expandedQueueIDs.contains(review.id),
                  theme: theme,
                  reduceMotion: reduceMotion,
                  // A lone short request shares the spare height above and below its content.
                  minHeight: displayedQueueReviews.count == 1 ? minimumListHeight : 0,
                  onToggleExpand: {
                    toggleExpanded(review.id, in: &expandedQueueIDs)
                  }
                )
                .transition(
                  reduceMotion
                    ? .opacity
                    : .asymmetric(
                      insertion: .opacity.combined(with: .offset(y: -8)),
                      removal: .opacity
                    )
                )
              }
            }
            .animation(
              reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86),
              value: displayedQueueReviews.map(\.id)
            )
          }
          .frame(minHeight: minimumListHeight, alignment: .top)
        }
        // Keep the action bar pinned even for a single short request.
        // The footer rule runs all the way from the rail to the outer stroke.
        Rectangle().fill(theme.hairline).frame(height: 1).padding(.horizontal, -Self.contentInset)
        queueActionsFooter
          .padding(.horizontal, -1)
          .padding(.vertical, 12)
          .frame(maxWidth: .infinity)
          .background { theme.footer.padding(.horizontal, -Self.contentInset) }
      }
    } else {
      emptyQueueContent
    }
  }

  @ViewBuilder
  private var queueActionsFooter: some View {
    if model.denying {
      ProgressView("Denying selected requests…").controlSize(.small)
    } else if model.busy {
      BusyProgressCard(
        status: model.status,
        queuedOutsideCount: pendingReviews.count - activeReviews.count,
        preparingCount: model.preparing,
        canCancel: model.canCancel,
        theme: theme,
        reduceMotion: reduceMotion,
        onCancel: {
          model.cancel()
        }
      )
      .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
    } else if confirmingDeny {
      VStack(spacing: 8) {
        let remaining = pendingReviews.count - selectedReviews.count
        if remaining > 0 {
          HStack(spacing: 6) {
            Image(systemName: "clock")
              .font(.system(size: 11, weight: .medium))
              .foregroundStyle(theme.accentInk)
            Text("\(requestCount(remaining)) will stay in the queue.")
              .font(.system(size: 11.5))
              .foregroundStyle(theme.mutedText)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }

        HStack(spacing: 8) {
          Spacer(minLength: 0)
          Button("Cancel") {
            withMotion {
              confirmingDeny = false
            }
          }
          .buttonStyle(ActionStyle(fill: theme.controlFill, ink: theme.subText))
          .keyboardShortcut(.cancelAction)

          Button {
            withMotion {
              confirmingDeny = false
            }
            model.deny()
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
              Text("Deny \(requestCount(selectedReviews.count))")
            }
          }
          .buttonStyle(ActionStyle(fill: theme.badInk, ink: theme.buttonText))
          .disabled(selectedReviews.isEmpty)
        }
      }
      .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
    } else {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 3) {
          if hasMultipleAccounts {
            Text("Select one account").foregroundStyle(theme.warnInk)
          } else if showRowAccounts && selectedReviews.isEmpty {
            Text("Multiple accounts")
          } else if let account = selectedReviews.first?.account ?? pendingReviews.first?.account {
            HStack(spacing: 4) {
              Image(systemName: "checkmark.shield").foregroundStyle(theme.okInk)
              Text(formattedAccount(account))
              if model.demo { Text("Demo").foregroundStyle(theme.accentInk) }
            }
          }
          Text(
            "\(selectedReviews.count) of \(pendingReviews.count) selected · \(commitCount(selectedReviews.reduce(0) { $0 + $1.commits.count }))"
          )
          .foregroundStyle(theme.mutedText)
        }
        .font(.system(size: 11.5))
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Button(allSelected ? "Deselect all" : "Select all") { model.toggleAll() }
          .buttonStyle(ActionStyle(fill: .clear, ink: theme.mutedText))
        Button("Deny") {
          confirmingDeny = true
        }
        .buttonStyle(ActionStyle(fill: theme.controlFill, ink: theme.subText))
        .disabled(selectedReviews.isEmpty)
        Button {
          model.approve()
        } label: {
          Label("Approve", systemImage: "touchid")
        }
        .buttonStyle(ActionStyle(fill: theme.accentInk, ink: theme.buttonText))
        .disabled(selectedReviews.isEmpty || hasMultipleAccounts)
        .help("Approve selected requests with Touch ID")
      }
      .font(.system(size: 12, weight: .semibold))
    }
  }

  private func emptyMessage<Icon: View>(_ title: String, _ detail: String, @ViewBuilder icon: () -> Icon) -> some View {
    VStack(spacing: 10) {
      icon().frame(width: 48, height: 48)
      VStack(spacing: 4) {
        Text(title)
          .font(.system(size: 18, weight: .semibold))
          .tracking(-0.45)
          .foregroundStyle(theme.titleText)
        Text(detail)
          .font(.system(size: 12.5))
          .foregroundStyle(theme.mutedText)
      }
    }
    .frame(maxWidth: .infinity)
    .frame(height: minimumHeight)
  }

  @ViewBuilder
  private var emptyQueueContent: some View {
    if model.preparing > 0 {
      emptyMessage(
        model.preparing == 1 ? "Preparing request…" : "Preparing \(model.preparing) requests…",
        "Checking the details for review."
      ) {
        ProgressView().controlSize(.small)
      }
    } else if let latest = model.queue.history.first {
      let batch = model.queue.history.prefix { $0.batchID == latest.batchID }
      let meta = OutcomeMeta(entry: latest)
      let title =
        batch.allSatisfy { $0.outcome == latest.outcome }
        ? (batch.count == 1 ? meta.headlineSingle : "\(batch.count) \(meta.headlinePlural)")
        : "Latest results"
      decisionList(Array(batch), title: title, isHistory: false)
    } else {
      emptyMessage("All caught up", "No pending requests.") {
        EmptyStateSeal(history: false, theme: theme, reduceMotion: reduceMotion)
      }
    }
  }

  @ViewBuilder
  private var historyContent: some View {
    if model.queue.history.isEmpty {
      emptyMessage("No activity yet", "Your decisions will appear here.") {
        EmptyStateSeal(history: true, theme: theme, reduceMotion: reduceMotion)
      }
    } else {
      decisionList(model.queue.history, title: "Activity", isHistory: true)
    }
  }

  // The latest batch is also the first part of History. Keep the same rows at the same origin.
  private func decisionList(_ entries: [HistoryEntry], title: String, isHistory: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Text(title)
          .font(.system(size: 15, weight: .semibold))
          .tracking(-0.35)
          .foregroundStyle(theme.titleText)
        Spacer(minLength: 8)
        if isHistory {
          Button {
            withMotion {
              expandedHistoryIDs.removeAll()
              model.clearHistory()
            }
          } label: {
            Label("Clear", systemImage: "trash")
          }
          .buttonStyle(AccentTextButtonStyle(theme: theme, reduceMotion: reduceMotion))
          .help("Clear session history")
        } else {
          Text("No pending requests")
            .font(.system(size: 11.5))
            .foregroundStyle(theme.mutedText)
        }
      }
      .frame(minHeight: 24)
      .padding(.top, 12)
      .padding(.bottom, 7)

      AdaptiveScrollView(maxHeight: visibleStatus == nil ? 410 : 356) {
        VStack(spacing: 0) {
          ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            if index > 0 {
              Rectangle()
                .fill(theme.hairline)
                .frame(height: 1)
            }

            ReviewCardRow(
              preferences: model.preferences,
              showAccount: true,
              review: entry.review,
              mode: .history(entry: entry),
              isExpanded: expandedHistoryIDs.contains(entry.id),
              theme: theme,
              reduceMotion: reduceMotion,
              onToggleExpand: {
                toggleExpanded(entry.id, in: &expandedHistoryIDs)
              }
            )
          }
        }
      }
      .padding(.bottom, 10)
    }
  }

  private func toggleExpanded(_ id: UUID, in storage: inout Set<UUID>) {
    withMotion {
      if storage.contains(id) {
        storage.remove(id)
      } else {
        storage.insert(id)
      }
    }
  }

  private func withMotion(_ body: () -> Void) {
    if reduceMotion {
      body()
    } else {
      withAnimation(.spring(response: 0.28, dampingFraction: 0.86), body)
    }
  }
}

// MARK: - Review Row

private enum ReviewRowMode {
  case pending(selected: Bool, interactive: Bool, onToggle: () -> Void)
  case history(entry: HistoryEntry)
}

private struct ReviewCardRow: View {
  let preferences: Preferences
  let showAccount: Bool
  let review: Review
  let mode: ReviewRowMode
  let isExpanded: Bool
  let theme: AyuTheme
  let reduceMotion: Bool
  var minHeight: CGFloat = 0
  let onToggleExpand: () -> Void

  @ViewState private var isHovering = false
  @ViewState private var copiedKey: String?

  private var repoParts: (owner: String?, name: String) {
    if let slash = review.request.repository.firstIndex(of: "/") {
      let owner = String(review.request.repository[..<slash])
      let name = String(review.request.repository[review.request.repository.index(after: slash)...])
      return (owner.isEmpty ? nil : owner, name.isEmpty ? review.request.repository : name)
    }
    return (nil, review.request.repository)
  }

  private var visibleCommits: [Commit] {
    if !review.commits.isEmpty {
      return review.commits
    }
    return [Commit(id: review.request.head, subject: "Head commit")]
  }

  private var isNewBranch: Bool {
    review.base == nil
  }

  private var accessibilitySummary: String {
    var parts = [
      review.request.repository, "\(review.request.branch) to origin/\(review.request.branch)",
      formattedAccount(review.account), isNewBranch ? "New branch" : "Fast-forward",
    ]
    if case .history(let entry) = mode {
      let meta = OutcomeMeta(entry: entry)
      parts.append(meta.badgeTitle)
      if let detail = meta.detail { parts.append(detail) }
    }
    return (parts + visibleCommits.map { "\(shortSHA($0.id)) \($0.subject)" }).joined(separator: ", ")
  }

  private let previewLimit = 5

  private var rowBackground: Color {
    if isExpanded {
      return theme.expandedFill
    }
    if isHovering {
      return theme.cardHoverFill
    }
    return .clear
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 0) {
        leadingControl
          .frame(width: 31, height: 47)
          .padding(.leading, -8)

        Button(action: onToggleExpand) {
          VStack(alignment: .leading, spacing: 8) {
            topLine
            branchAndAccountLine
            // Expanded multi-commit reviews already list each subject with its full ID.
            if !isExpanded || visibleCommits.count == 1 { commitsList }
            if case .history(let entry) = mode {
              let meta = OutcomeMeta(entry: entry)
              if let detail = meta.detail, !detail.isEmpty {
                outcomeReasonBanner(detail: detail, kind: meta.kind)
                  .padding(.top, 2)
              }
            }
          }
          .padding(.vertical, 15)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Collapse details" : "Show details and full commit IDs")
        .accessibilityLabel(accessibilitySummary)
        .accessibilityHint(isExpanded ? "Collapse full commit details" : "Expand full commit details")
      }

      if isExpanded {
        expandedDetails
          .padding(.leading, 23)
          .padding(.bottom, 10)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
      }
    }
    .frame(minHeight: minHeight)
    .background { Rectangle().fill(rowBackground).padding(.horizontal, -NodPopover.contentInset) }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
    .onHover { hovering in
      isHovering = hovering
    }
  }

  @ViewBuilder
  private var leadingControl: some View {
    switch mode {
    case .pending(let selected, let interactive, let onToggle):
      Button(action: onToggle) {
        ZStack {
          RoundedRectangle(cornerRadius: 4, style: .circular)
            .fill(selected ? theme.accentInk : Color.clear)
            .frame(width: 15, height: 15)
            .overlay(
              RoundedRectangle(cornerRadius: 4, style: .circular)
                .strokeBorder(selected ? Color.clear : theme.checkboxBorder, lineWidth: 1)
            )

          Image(systemName: "checkmark")
            .font(.system(size: 9.5, weight: .heavy))
            .foregroundStyle(theme.buttonText)
            .scaleEffect(selected ? 1.0 : 0.4)
            .opacity(selected ? 1.0 : 0.0)
            .animation(
              reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.62),
              value: selected
            )
        }
        .frame(width: 31, height: 47)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!interactive)
      .opacity(interactive ? 1.0 : 0.55)
      .accessibilityLabel("Select \(review.request.repository) to origin/\(review.request.branch)")
      .accessibilityValue(selected ? "Selected" : "Not selected")

    case .history(let entry):
      let meta = OutcomeMeta(entry: entry)
      Image(systemName: meta.symbol)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(theme.color(for: meta.kind))
        .frame(width: 31, height: 47)
        .accessibilityHidden(true)
    }
  }

  private var topLine: some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
      repoTitle
      Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(theme.mutedText)
        .opacity(isExpanded || isHovering || !preferences.showHashes ? 1 : 0)
      Spacer(minLength: 0)
      if case .history(let entry) = mode {
        let meta = OutcomeMeta(entry: entry)
        Text(entry.date, style: .time).foregroundStyle(theme.mutedText)
        Text(meta.badgeTitle).foregroundStyle(theme.color(for: meta.kind))
      } else {
        Text(isNewBranch ? "New branch" : "Fast-forward")
          .foregroundStyle(isNewBranch ? theme.warnInk : theme.mutedText)
      }
    }
    .font(.system(size: 11.5))
  }

  private var repoTitle: some View {
    Group {
      if let owner = repoParts.owner {
        Text("\(owner)/")
          .font(.system(size: 14))
          .foregroundStyle(theme.mutedText)
          + Text(repoParts.name)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(theme.titleText)
      } else {
        Text(repoParts.name)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(theme.titleText)
      }
    }
    .tracking(-0.25)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var branchAndAccountLine: some View {
    let local = Label(review.request.branch, systemImage: "arrow.triangle.branch")
    let remote = Text("origin/" + review.request.branch).foregroundStyle(theme.branch)
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: "arrow.triangle.branch").foregroundStyle(theme.branch)
        Text(review.request.branch).foregroundStyle(theme.mutedText)
        Image(systemName: "arrow.right").foregroundStyle(theme.mutedText)
        remote
        Spacer(minLength: 0)
        if showAccount { accountLabel }
      }
      VStack(alignment: .leading, spacing: 5) {
        local.foregroundStyle(theme.mutedText)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Image(systemName: "arrow.right").foregroundStyle(theme.mutedText)
          remote
        }
        if showAccount { accountLabel }
      }
    }
    .font(.system(size: 11.5, design: .monospaced))
    .fixedSize(horizontal: false, vertical: true)
  }

  private var accountLabel: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: "checkmark.shield").foregroundStyle(theme.okInk)
      Text(formattedAccount(review.account)).foregroundStyle(theme.subText)
    }
  }

  private var commitsList: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(visibleCommits.prefix(previewLimit), id: \.id) { commit in
        HStack(alignment: .firstTextBaseline, spacing: 7) {
          Image(systemName: "circle")
            .font(.system(size: 7))
            .background {
              HStack(spacing: 7) {
                Rectangle().frame(width: 3, height: 1)
                Rectangle().frame(width: 3, height: 1)
              }.foregroundStyle(theme.mutedText)
            }
            .foregroundStyle(theme.mutedText)
          Text(commit.subject).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
          if preferences.showHashes && !preferences.fullHashes {
            Text(shortSHA(commit.id)).monospaced().foregroundStyle(theme.secondaryInk)
          }
        }
        if preferences.showHashes && preferences.fullHashes {
          Text(commit.id).monospaced().foregroundStyle(theme.secondaryInk).padding(.leading, 18)
        }
      }
      if visibleCommits.count > previewLimit {
        Text("Show \(visibleCommits.count - previewLimit) more commits…")
          .foregroundStyle(theme.branch)
      }
    }
    .font(.system(size: 12))
  }

  private func outcomeReasonBanner(detail: String, kind: OutcomeKind) -> some View {
    let tint = theme.color(for: kind)
    return HStack(alignment: .top, spacing: 6) {
      Image(systemName: kind == .failed ? "exclamationmark.circle.fill" : "questionmark.circle.fill")
        .font(.system(size: 11))
        .foregroundStyle(tint)
        .padding(.top, 1)
      Text(detail)
        .font(.system(size: 11.5))
        .foregroundStyle(theme.subText)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(tint.opacity(0.28), lineWidth: 1)
    )
  }

  private var expandedDetails: some View {
    VStack(alignment: .leading, spacing: 7) {
      Rectangle()
        .fill(theme.hairline)
        .frame(height: 1)
        .padding(.bottom, 2)

      detailPair(label: "Repository", value: "github.com/\(review.request.repository)", selectable: true)
      detailPair(label: "GitHub account", value: "\(formattedAccount(review.account)) (verified)")
      detailPair(label: "Request source", value: "Local inbox on this Mac")
      detailPair(label: "Local branch", value: review.request.branch, selectable: true)
      detailPair(label: "Remote branch", value: "origin/" + review.request.branch, selectable: true)
      detailPair(
        label: "Update",
        value: isNewBranch
          ? "New branch · \(commitCount(visibleCommits.count))"
          : "Fast-forward · \(commitCount(visibleCommits.count))"
      )

      if case .history(let entry) = mode {
        detailPair(
          label: "Recorded",
          value: entry.date.formatted(date: .abbreviated, time: .shortened)
        )
      }

      if let base = review.base, !base.isEmpty {
        shaBlock(label: "Base commit", sha: base, copyKey: "base")
      }

      shaBlock(label: "Head commit", sha: review.request.head, copyKey: "head")

      if visibleCommits.count > 1 {
        VStack(alignment: .leading, spacing: 5) {
          Text("Outgoing commits (\(visibleCommits.count))")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(theme.mutedText)
            .padding(.top, 2)

          ForEach(Array(visibleCommits.enumerated()), id: \.offset) { index, commit in
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text(commit.id)
                  .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                  .foregroundStyle(theme.secondaryInk)
                  .textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                copyButton(sha: commit.id, key: "commit-\(index)")
              }
              Text(commit.subject)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.subText)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          }
        }
      }
    }
  }

  private func detailPair(label: String, value: String, selectable: Bool = false) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(label)
        .font(.system(size: 11.5))
        .foregroundStyle(theme.mutedText)

      Spacer(minLength: 8)

      if selectable {
        Text(value)
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(theme.subText)
          .multilineTextAlignment(.trailing)
          .textSelection(.enabled)
      } else {
        Text(value)
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(theme.subText)
          .multilineTextAlignment(.trailing)
      }
    }
  }

  private func shaBlock(label: String, sha: String, copyKey: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack {
        Text(label)
          .font(.system(size: 11.5))
          .foregroundStyle(theme.mutedText)
        Spacer(minLength: 6)
        copyButton(sha: sha, key: copyKey)
      }

      Text(sha)
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .foregroundStyle(theme.secondaryInk)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func copyButton(sha: String, key: String) -> some View {
    let isCopied = copiedKey == key
    return Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(sha, forType: .string)
      if reduceMotion {
        copiedKey = key
      } else {
        withAnimation(.easeOut(duration: 0.16)) {
          copiedKey = key
        }
      }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(1.2))
        if copiedKey == key {
          if reduceMotion {
            copiedKey = nil
          } else {
            withAnimation(.easeOut(duration: 0.2)) {
              copiedKey = nil
            }
          }
        }
      }
    } label: {
      HStack(spacing: 3) {
        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
          .font(.system(size: 9.5, weight: .semibold))
        Text(isCopied ? "Copied" : "Copy")
          .font(.system(size: 10.5, weight: .medium))
      }
      .foregroundStyle(isCopied ? theme.okInk : theme.mutedText)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(theme.controlFill, in: Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(isCopied ? "Copied SHA" : "Copy full commit SHA")
  }
}

// MARK: - Busy Progress Card

private struct BusyProgressCard: View {
  let status: String
  let queuedOutsideCount: Int
  let preparingCount: Int
  let canCancel: Bool
  let theme: AyuTheme
  let reduceMotion: Bool
  let onCancel: () -> Void

  @ViewState private var pulse = false
  @ViewState private var sweep = false

  private var titleText: String {
    let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "Waiting for Touch ID…" : trimmed
  }

  private var subtitleText: String {
    if queuedOutsideCount > 0 && preparingCount > 0 {
      return "\(requestCount(queuedOutsideCount)) waiting separately · \(preparingCount) preparing."
    }
    if queuedOutsideCount > 0 {
      return "\(requestCount(queuedOutsideCount)) waiting separately."
    }
    if preparingCount > 0 {
      return "\(preparingCount) incoming request\(preparingCount == 1 ? "" : "s") preparing."
    }
    return "Only the requests above are included."
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Button("Cancel", action: onCancel)
          .buttonStyle(QuietPillButtonStyle(theme: theme, reduceMotion: reduceMotion))
          .disabled(!canCancel)
          .keyboardShortcut(canCancel ? .cancelAction : nil)
          .help(canCancel ? "Cancel approval" : "This request is already underway and cannot be cancelled")

        Image(systemName: "touchid")
          .font(.system(size: 25, weight: .regular))
          .foregroundStyle(theme.accentInk)
          .opacity(reduceMotion ? 1.0 : (pulse ? 0.5 : 1.0))
          .frame(width: 28, height: 28)

        VStack(alignment: .leading, spacing: 2.5) {
          Text(titleText)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(theme.titleText)
            .fixedSize(horizontal: false, vertical: true)

          Text(subtitleText)
            .font(.system(size: 11))
            .foregroundStyle(theme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: 6)

      }
      .padding(.bottom, 8)

      GeometryReader { proxy in
        let width = proxy.size.width
        let barWidth = max(width * 0.42, 92)
        ZStack(alignment: .leading) {
          Rectangle()
            .fill(theme.hairline.opacity(0.6))
          Capsule()
            .fill(theme.accentInk)
            .frame(width: reduceMotion ? width : barWidth, height: 2.5)
            .offset(x: reduceMotion ? 0 : (sweep ? width : -barWidth))
        }
      }
      .frame(height: 2.5)
      .clipped()
    }
    .onAppear {
      startAnimations()
    }
    .onChange(of: reduceMotion) { _, reduced in
      if reduced {
        pulse = false
        sweep = false
      } else {
        startAnimations()
      }
    }
  }

  private func startAnimations() {
    guard !reduceMotion else { return }
    pulse = false
    sweep = false
    withAnimation(.easeInOut(duration: 0.72).repeatForever(autoreverses: true)) {
      pulse = true
    }
    withAnimation(.easeInOut(duration: 1.45).repeatForever(autoreverses: false)) {
      sweep = true
    }
  }
}

// MARK: - Banners & Empty Seal

private struct PreparingBanner: View {
  let count: Int
  let theme: AyuTheme
  let reduceMotion: Bool

  var body: some View {
    HStack(spacing: 8) {
      if reduceMotion {
        Image(systemName: "clock")
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(theme.accentInk)
      } else {
        ProgressView()
          .controlSize(.mini)
          .tint(theme.accentInk)
      }

      Text(count == 1 ? "Preparing 1 incoming request…" : "Preparing \(count) incoming requests…")
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(theme.subText)

      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(theme.accentInk.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .strokeBorder(theme.accentInk.opacity(0.22), lineWidth: 1)
    )
  }
}

private extension StatusTone {
  var symbol: String {
    switch self {
    case .info: return "info.circle.fill"
    case .success: return "checkmark.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .error: return "xmark.octagon.fill"
    }
  }
}

private struct StatusNoticeBanner: View {
  let message: String
  let tone: StatusTone
  let theme: AyuTheme
  let onDismiss: () -> Void

  private var tint: Color {
    switch tone {
    case .info: return theme.accentInk
    case .success: return theme.okInk
    case .warning: return theme.warnInk
    case .error: return theme.badInk
    }
  }

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: tone.symbol)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.top, 1)

      Text(message)
        .font(.system(size: 12))
        .foregroundStyle(theme.subText)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)

      Button(action: onDismiss) {
        Image(systemName: "xmark")
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(theme.mutedText)
          .frame(width: 20, height: 20)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Dismiss message")
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(tint.opacity(tone == .info ? 0.08 : 0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(tint.opacity(0.24), lineWidth: 1)
    )
  }
}

private struct EmptyStateSeal: View {
  let history: Bool
  let theme: AyuTheme
  let reduceMotion: Bool

  @ViewState private var appeared = false

  var body: some View {
    let tint = theme.accentInk
    ZStack {
      Circle()
        .fill(tint.opacity(0.11))
        .frame(width: 48, height: 48)
      Circle()
        .strokeBorder(tint.opacity(0.75), lineWidth: 1.1)
        .frame(width: 48, height: 48)

      if !history {
        SealCheckmarkShape()
          .trim(from: 0, to: (reduceMotion || appeared) ? 1 : 0)
          .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
          .frame(width: 22, height: 22)
      } else {
        Image(systemName: "clock.arrow.circlepath")
          .font(.system(size: 19, weight: .semibold))
          .foregroundStyle(tint)
      }
    }
    .scaleEffect((reduceMotion || appeared) ? 1.0 : 0.78)
    .opacity((reduceMotion || appeared) ? 1.0 : 0.0)
    .onAppear {
      guard !reduceMotion else {
        appeared = true
        return
      }
      appeared = false
      withAnimation(.spring(response: 0.36, dampingFraction: 0.68)) {
        appeared = true
      }
    }
  }
}

private struct SealCheckmarkShape: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    let w = rect.width
    let h = rect.height
    path.move(to: CGPoint(x: w * 0.16, y: h * 0.52))
    path.addLine(to: CGPoint(x: w * 0.40, y: h * 0.76))
    path.addLine(to: CGPoint(x: w * 0.85, y: h * 0.26))
    return path
  }
}

// MARK: - Adaptive Scroll Container

private struct AdaptiveScrollView<Content: View>: View {
  let maxHeight: CGFloat
  @ViewBuilder let content: () -> Content

  var body: some View {
    ViewThatFits(in: .vertical) {
      content().fixedSize(horizontal: false, vertical: true)
      ScrollView(.vertical) { content() }
        .scrollIndicatorsFlash(onAppear: true)
        .frame(height: maxHeight)
    }
    .frame(maxHeight: maxHeight, alignment: .top)
  }
}

// MARK: - Button Styles

private struct RailStyle: ButtonStyle {
  let selected: Bool
  let destructive: Bool

  func makeBody(configuration: Configuration) -> some View {
    Content(configuration: configuration, selected: selected, destructive: destructive)
  }

  private struct Content: View {
    let configuration: Configuration
    let selected: Bool
    let destructive: Bool
    private let theme = AyuTheme()
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovering = false

    var body: some View {
      let highlight = destructive ? theme.badInk : theme.accentInk
      let active = hovering && enabled
      configuration.label
        .foregroundStyle(selected || (destructive && active) ? highlight : active ? theme.subText : theme.mutedText)
        .background(
          selected ? theme.accentInk.opacity(0.15) : active ? theme.controlFill : Color.clear,
          in: RoundedRectangle(cornerRadius: 8)
        )
        .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.7 : 1)
        .onHover { hovering = $0 }
    }
  }
}

struct ActionStyle: ButtonStyle {
  let fill: Color
  let ink: Color
  func makeBody(configuration: Configuration) -> some View {
    Content(configuration: configuration, fill: fill, ink: ink)
  }

  private struct Content: View {
    let configuration: Configuration
    let fill: Color
    let ink: Color
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovering = false

    var body: some View {
      configuration.label
        .font(.system(size: 12, weight: .semibold))
        .fixedSize()
        .padding(.horizontal, 12)
        .frame(height: 32)
        .foregroundStyle(ink)
        .contentShape(Rectangle())
        .background(fill, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
          RoundedRectangle(cornerRadius: 7).fill(.white.opacity(enabled && hovering ? 0.08 : 0)).allowsHitTesting(false)
        }
        .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.75 : 1)
        .onHover { hovering = $0 }
    }
  }
}

private struct QuietPillButtonStyle: ButtonStyle {
  let theme: AyuTheme
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    StyleContent(configuration: configuration, theme: theme, reduceMotion: reduceMotion)
  }

  private struct StyleContent: View {
    let configuration: Configuration
    let theme: AyuTheme
    let reduceMotion: Bool

    @Environment(\.isEnabled) private var isEnabled
    @ViewState private var isHovering = false

    var body: some View {
      configuration.label
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(theme.subText)
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background(
          (isHovering && isEnabled ? theme.controlHoverFill : theme.cardFill),
          in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 8.5, style: .continuous)
            .strokeBorder(theme.hairline, lineWidth: 1)
        )
        .opacity(isEnabled ? 1.0 : 0.42)
        .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.97 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
        .onHover { isHovering = $0 }
    }
  }
}

private struct AccentTextButtonStyle: ButtonStyle {
  let theme: AyuTheme
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    StyleContent(configuration: configuration, theme: theme, reduceMotion: reduceMotion)
  }

  private struct StyleContent: View {
    let configuration: Configuration
    let theme: AyuTheme
    let reduceMotion: Bool

    @ViewState private var isHovering = false

    var body: some View {
      configuration.label
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(theme.accentInk)
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
        .background(
          isHovering ? theme.controlFill : Color.clear,
          in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .padding(.trailing, -5)
        .opacity(configuration.isPressed ? 0.72 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
    }
  }
}

enum PopoverTab: Equatable {
  case queue
  case history
  case settings
}

private enum OutcomeKind: Equatable {
  case pushed
  case denied
  case failed
  case unknown
}

private struct OutcomeMeta: Equatable {
  let kind: OutcomeKind
  let badgeTitle: String
  let headlineSingle: String
  let headlinePlural: String
  let symbol: String
  let detail: String?

  init(entry: HistoryEntry) {
    switch entry.outcome {
    case .pushed:
      kind = .pushed
      badgeTitle = "Pushed"
      headlineSingle = "1 request completed"
      headlinePlural = "requests completed"
      symbol = "checkmark.circle.fill"
      detail = nil
    case .denied:
      kind = .denied
      badgeTitle = "Denied"
      headlineSingle = "1 request denied"
      headlinePlural = "requests denied"
      symbol = "xmark.circle.fill"
      detail = nil
    case .failed(let message):
      kind = .failed
      badgeTitle = "Failed"
      headlineSingle = "Request failed"
      headlinePlural = "requests failed"
      symbol = "exclamationmark.triangle.fill"
      detail = message
    case .unknown(let message):
      kind = .unknown
      badgeTitle = "Unknown"
      headlineSingle = "Outcome unknown"
      headlinePlural = "outcomes unknown"
      symbol = "questionmark.circle.fill"
      detail = message
    }
  }
}

struct AyuTheme {
  let outline = Color(hex: 0x2F3137)
  let footer = Color(hex: 0x0C0F15)
  let rail = Color(hex: 0x080B10)
  let cardFill = Color(hex: 0x0D1017)
  let cardHoverFill = Color(hex: 0x151A23)
  let expandedFill = Color(hex: 0x121821)
  let hairline = Color(hex: 0x262C37)
  let mutedText = Color(hex: 0x929EB1)
  let titleText = Color(hex: 0xD2D1CC)
  let subText = Color(hex: 0xBFBDB6)
  let accentInk = Color(hex: 0xFFB454)
  let secondaryInk = Color(hex: 0xD2A6FF)
  let branch = Color(hex: 0x59C2FF)
  let okInk = Color(hex: 0xAAD94C)
  let warnInk = Color(hex: 0xFF8F40)
  let badInk = Color(hex: 0xF07178)
  let buttonText = Color(hex: 0x0B0E14)
  let controlFill = Color(hex: 0x232A34)
  let controlHoverFill = Color(hex: 0x323A48)
  let checkboxBorder = Color(hex: 0x677283)

  fileprivate func color(for kind: OutcomeKind) -> Color {
    switch kind {
    case .pushed: return okInk
    case .denied, .failed: return badInk
    case .unknown: return warnInk
    }
  }
}

private extension Color {
  init(hex: UInt32, opacity: Double = 1.0) {
    let red = Double((hex >> 16) & 0xFF) / 255.0
    let green = Double((hex >> 8) & 0xFF) / 255.0
    let blue = Double(hex & 0xFF) / 255.0
    self.init(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
  }
}

// MARK: - Formatting Helpers

private func requestCount(_ count: Int) -> String {
  "\(count) \(count == 1 ? "request" : "requests")"
}

private func commitCount(_ count: Int) -> String {
  "\(count) \(count == 1 ? "commit" : "commits")"
}

private func shortSHA(_ sha: String) -> String {
  String(sha.prefix(7))
}

private func formattedAccount(_ account: String) -> String {
  let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty else { return "Unknown account" }
  return trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
}

// Select the SwiftUI property wrapper explicitly. The standalone Command Line
// Tools ship State<Value> but may omit the macOS 27 @State macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>
