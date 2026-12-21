import AppKit
import NodCore
import SwiftUI

struct NodPopover: View {
  @ObservedObject var model: AppModel

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @ViewState private var activeTab: PopoverTab
  @ViewState private var confirmingDeny = false
  @ViewState private var expandedQueueIDs: Set<UUID> = []
  @ViewState private var expandedHistoryIDs: Set<UUID> = []
  @ViewState private var dismissedStatus: String?
  @ViewState private var markGlow = false

  init(model: AppModel, initialTab: PopoverTab = .queue) {
    self.model = model
    _activeTab = ViewState(initialValue: initialTab)
  }

  private var theme: HoneyTheme {
    HoneyTheme(colorScheme: colorScheme)
  }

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
    guard !model.busy, !trimmed.isEmpty, dismissedStatus != trimmed else {
      return nil
    }
    return trimmed
  }

  private var headerSubtitle: String {
    let sourceReviews = activeReviews + pendingReviews
    let accounts = orderedUniqueAccounts(from: sourceReviews)
    if accounts.count == 1, let only = accounts.first {
      return "GitHub · \(formattedAccount(only))"
    }
    if accounts.count > 1 {
      return "GitHub · \(accounts.count) accounts"
    }
    if let latest = model.queue.history.first?.review.account, !latest.isEmpty {
      return "GitHub · \(formattedAccount(latest))"
    }
    return "GitHub · This Mac"
  }

  private var queueMaxListHeight: CGFloat {
    var reserve: CGFloat = 0
    if visibleStatus != nil { reserve += 50 }
    if model.preparing > 0 { reserve += 38 }
    return max(200, 326 - reserve)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      headerView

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

      // Measure both tabs in the same pass. Changing their visibility must not
      // change the intrinsic size that AppKit uses to anchor the popover.
      ZStack(alignment: .top) {
        tabPanel(.queue, centered: pendingReviews.isEmpty && !model.busy) { queueContent }
        tabPanel(.history, centered: model.queue.history.isEmpty) { historyContent }
      }

      footerUtilityBar
        .padding(.top, 11)
    }
    .padding(.horizontal, 15)
    .padding(.top, 14)
    .padding(.bottom, 12)
    .frame(width: 418)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxHeight: 640, alignment: .top)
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

  private func tabPanel<Content: View>(
    _ tab: PopoverTab, centered: Bool, @ViewBuilder content: () -> Content
  ) -> some View {
    let active = effectiveTab == tab
    return VStack(spacing: 0) {
      if model.preparing > 0 && (!pendingReviews.isEmpty || model.busy || tab == .history) {
        PreparingBanner(count: model.preparing, theme: theme, reduceMotion: reduceMotion)
          .padding(.top, 10)
      }
      content()
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: .infinity, alignment: centered ? .center : .top)
    }
    .disabled(!active)
    .allowsHitTesting(active)
    .accessibilityHidden(!active)
    .opacity(active ? 1 : 0)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: active)
  }

  // MARK: - Header

  private var headerView: some View {
    HStack(spacing: 9) {
      ZStack {
        if markGlow {
          Circle()
            .fill(theme.accentInk.opacity(colorScheme == .dark ? 0.28 : 0.22))
            .frame(width: 34, height: 34)
            .blur(radius: 7)
            .transition(.opacity)
        }

        RiseMark(nodCount: model.nodCount)
          .foregroundStyle(.primary)
          .frame(width: 38, height: 38)
      }
      .frame(width: 38, height: 38)
      .padding(.leading, -3)
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 1.5) {
        Text(model.demo ? "Nod · Demo" : "Nod")
          .font(.system(size: 17.5, weight: .bold))
          .tracking(-0.5)
          .foregroundStyle(.primary)

        Text(headerSubtitle)
          .font(.system(size: 11.5, weight: .regular))
          .foregroundStyle(theme.mutedText)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .layoutPriority(1)

      Spacer(minLength: 8)

      Button {
        confirmingDeny = false
        activeTab = effectiveTab == .history ? .queue : .history
      } label: {
        // Keep the entire hit target under the pointer when the label changes.
        ZStack {
          HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.branch")
              .font(.system(size: 11.5, weight: .semibold))
            Text(pendingReviews.isEmpty ? "Queue" : "Queue (\(pendingReviews.count))")
              .monospacedDigit()
          }
          .opacity(effectiveTab == .history ? 1 : 0)
          .accessibilityHidden(effectiveTab != .history)

          HStack(spacing: 5) {
            Image(systemName: "clock.arrow.circlepath")
              .font(.system(size: 11.5, weight: .semibold))
            Text("History")
            if !model.queue.history.isEmpty {
              Text("\(model.queue.history.count)")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(theme.mutedText)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(theme.controlFill, in: Capsule())
            }
          }
          .opacity(effectiveTab == .queue ? 1 : 0)
          .accessibilityHidden(effectiveTab != .queue)
        }
      }
      .buttonStyle(QuietPillButtonStyle(theme: theme, reduceMotion: reduceMotion))
      .disabled(model.busy)
      .keyboardShortcut(effectiveTab == .history ? .cancelAction : .init("h", modifiers: .command))
      .help(effectiveTab == .history ? "Return to pending queue" : "View session history")
    }
  }

  // MARK: - Queue Tab

  @ViewBuilder
  private var queueContent: some View {
    if model.busy || !pendingReviews.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        queueHeading
          .padding(.top, 12)
          .padding(.bottom, 7)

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
          .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .strokeBorder(theme.hairline, lineWidth: 1)
          )
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }

        queueActionsFooter
          .padding(.top, 11)
      }
    } else {
      emptyQueueContent
        .padding(.top, 10)
    }
  }

  private var queueHeading: some View {
    HStack(alignment: .center, spacing: 6) {
      if model.busy {
        let count = displayedQueueReviews.count
        Text(model.denying ? "Denying…" : count > 0 ? "Approving \(pushCount(count))…" : "Approving…")
          .font(.system(size: 15, weight: .semibold))
          .tracking(-0.35)
          .foregroundStyle(.primary)
      } else if confirmingDeny {
        Text("Deny \(pushCount(selectedReviews.count))?")
          .font(.system(size: 15, weight: .semibold))
          .tracking(-0.35)
          .foregroundStyle(.primary)
      } else {
        HStack(spacing: 7) {
          Text("Pending pushes")
            .font(.system(size: 15, weight: .semibold))
            .tracking(-0.35)
            .foregroundStyle(.primary)

          Text("\(pendingReviews.count)")
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .contentTransition(.numericText())
            .foregroundStyle(theme.accentInk)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(theme.accentInk.opacity(0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.72), value: pendingReviews.count)
        }
      }

      Spacer(minLength: 8)

      if !model.busy && !confirmingDeny {
        Button {
          withMotion {
            model.toggleAll()
          }
        } label: {
          Text(allSelected ? "Deselect all" : "Select all")
        }
        .buttonStyle(AccentTextButtonStyle(theme: theme, reduceMotion: reduceMotion))
      }
    }
    .frame(minHeight: 24)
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
            Text("\(pushCount(remaining)) unselected will remain in the queue.")
              .font(.system(size: 11.5))
              .foregroundStyle(theme.mutedText)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }

        HStack(spacing: 8) {
          Button("Cancel") {
            withMotion {
              confirmingDeny = false
            }
          }
          .buttonStyle(SecondaryActionButtonStyle(theme: theme, destructiveHover: false, reduceMotion: reduceMotion))
          .frame(width: 116)
          .keyboardShortcut(.cancelAction)

          Button {
            withMotion {
              confirmingDeny = false
            }
            model.deny()
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
              Text("Deny \(pushCount(selectedReviews.count))")
            }
          }
          .buttonStyle(DestructiveActionButtonStyle(theme: theme, reduceMotion: reduceMotion))
          .disabled(selectedReviews.isEmpty)
        }
      }
      .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
    } else {
      VStack(spacing: 8) {
        HStack(spacing: 8) {
          Button(allSelected && selectedReviews.count > 1 ? "Deny all" : "Deny") {
            withMotion {
              confirmingDeny = true
            }
          }
          .buttonStyle(SecondaryActionButtonStyle(theme: theme, destructiveHover: true, reduceMotion: reduceMotion))
          .frame(width: 112)
          .disabled(selectedReviews.isEmpty)

          Button {
            model.approve()
          } label: {
            HStack(spacing: 7) {
              Image(systemName: "touchid")
                .font(.system(size: 15.5, weight: .semibold))
              Text(approveButtonLabel)
                .monospacedDigit()
            }
          }
          .buttonStyle(HoneyPrimaryButtonStyle(theme: theme, reduceMotion: reduceMotion))
          .disabled(selectedReviews.isEmpty)
          .help("Approve selected pushes with Touch ID")
        }

        Text(selectionFootnote)
          .font(.system(size: 11.5))
          .foregroundStyle(theme.mutedText)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
          .monospacedDigit()
      }
      .transition(.opacity)
    }
  }

  private var approveButtonLabel: String {
    let count = selectedReviews.count
    if count == 0 {
      return "Approve"
    }
    if allSelected && count > 1 {
      return "Approve all \(count)"
    }
    return "Approve \(pushCount(count))"
  }

  private var selectionFootnote: String {
    let count = selectedReviews.count
    guard count > 0 else {
      return "Select a push to continue"
    }
    let totalCommits = selectedReviews.reduce(0) { $0 + max(1, $1.commits.count) }
    let selectionPrefix = count < pendingReviews.count ? "\(count) of \(pendingReviews.count) selected · " : ""
    let allFF = selectedReviews.allSatisfy { $0.base != nil }
    let allNew = selectedReviews.allSatisfy { $0.base == nil }
    let modeText: String
    if allFF {
      modeText = "Fast-forward only"
    } else if allNew {
      modeText = count == 1 ? "New branch" : "New branches"
    } else {
      modeText = "Fast-forward & new branch"
    }
    return "\(selectionPrefix)\(commitCount(totalCommits)) · \(modeText)"
  }

  // MARK: - Empty Queue

  @ViewBuilder
  private var emptyQueueContent: some View {
    if model.preparing > 0 {
      VStack(spacing: 10) {
        ZStack {
          Circle()
            .fill(theme.accentInk.opacity(0.11))
            .frame(width: 48, height: 48)
          Circle()
            .strokeBorder(theme.accentInk.opacity(0.6), lineWidth: 1)
            .frame(width: 48, height: 48)
          ProgressView()
            .controlSize(.small)
        }

        VStack(spacing: 4) {
          Text(model.preparing == 1 ? "Preparing push request…" : "Preparing \(model.preparing) push requests…")
            .font(.system(size: 17, weight: .semibold))
            .tracking(-0.4)
            .foregroundStyle(.primary)

          Text("Inspecting commits on This Mac.")
            .font(.system(size: 12.5))
            .foregroundStyle(theme.mutedText)
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 20)
    } else {
      let recentBatch = latestHistoryBatch
      let latestMeta = recentBatch.first.map(OutcomeMeta.init(entry:))

      VStack(spacing: 12) {
        EmptyStateSeal(
          kind: latestMeta?.kind,
          theme: theme,
          reduceMotion: reduceMotion
        )

        VStack(spacing: 4) {
          Text(emptyHeadline(for: recentBatch, meta: latestMeta))
            .font(.system(size: 18, weight: .semibold))
            .tracking(-0.45)
            .foregroundStyle(.primary)

          Text("No pending requests.")
            .font(.system(size: 12.5))
            .foregroundStyle(theme.mutedText)
        }

        if !recentBatch.isEmpty {
          AdaptiveScrollView(maxHeight: 230) {
            VStack(spacing: 0) {
              ForEach(Array(recentBatch.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                  Rectangle()
                    .fill(theme.hairline)
                    .frame(height: 1)
                }
                ReviewCardRow(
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
          .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .strokeBorder(theme.hairline, lineWidth: 1)
          )
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .padding(.top, 2)
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.top, 12)
      .padding(.bottom, recentBatch.isEmpty ? 10 : 2)
    }
  }

  private var latestHistoryBatch: [HistoryEntry] {
    guard let first = model.queue.history.first else { return [] }
    return Array(model.queue.history.prefix { $0.batchID == first.batchID && $0.outcome == first.outcome })
  }

  private func emptyHeadline(for batch: [HistoryEntry], meta: OutcomeMeta?) -> String {
    guard let meta, !batch.isEmpty else {
      return "All caught up"
    }
    if batch.count == 1 {
      return meta.headlineSingle
    }
    return "\(batch.count) \(meta.headlinePlural)"
  }

  // MARK: - History Tab

  private var historyContent: some View {
    VStack(alignment: .leading, spacing: 0) {
      if model.queue.history.isEmpty {
        VStack(spacing: 10) {
          EmptyStateSeal(
            kind: nil,
            customSymbol: "clock.arrow.circlepath",
            theme: theme,
            reduceMotion: reduceMotion
          )

          VStack(spacing: 4) {
            Text("No activity yet")
              .font(.system(size: 18, weight: .semibold))
              .tracking(-0.45)
              .foregroundStyle(.primary)

            Text("Your push decisions will appear here.")
              .font(.system(size: 12.5))
              .foregroundStyle(theme.mutedText)
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
      } else {
        HStack(alignment: .center, spacing: 6) {
          HStack(spacing: 7) {
            Text("History")
              .font(.system(size: 15, weight: .semibold))
              .tracking(-0.35)
              .foregroundStyle(.primary)

            Text("\(model.queue.history.count)")
              .font(.system(size: 11, weight: .semibold))
              .monospacedDigit()
              .foregroundStyle(theme.accentInk)
              .padding(.horizontal, 6.5)
              .padding(.vertical, 2)
              .background(theme.accentInk.opacity(0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          }

          Spacer(minLength: 8)

          Button {
            withMotion {
              expandedHistoryIDs.removeAll()
              model.clearHistory()
            }
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "trash")
                .font(.system(size: 10.5, weight: .medium))
              Text("Clear")
            }
          }
          .buttonStyle(AccentTextButtonStyle(theme: theme, reduceMotion: reduceMotion))
          .help("Clear session history")
        }
        .frame(minHeight: 24)
        .padding(.top, 12)
        .padding(.bottom, 7)

        AdaptiveScrollView(maxHeight: visibleStatus == nil ? 410 : 356) {
          VStack(spacing: 0) {
            ForEach(Array(model.queue.history.enumerated()), id: \.element.id) { index, entry in
              if index > 0 {
                Rectangle()
                  .fill(theme.hairline)
                  .frame(height: 1)
              }

              ReviewCardRow(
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
        .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(theme.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      }
    }
  }

  // MARK: - Footer Utility Bar

  private var footerUtilityBar: some View {
    VStack(spacing: 9) {
      Rectangle()
        .fill(theme.hairline)
        .frame(height: 1)

      HStack(spacing: 8) {
        if model.demo {
          Button {
            withMotion {
              model.addDemo()
            }
          } label: {
            HStack(spacing: 5) {
              Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
              Text("Add request")
            }
          }
          .buttonStyle(FooterUtilityButtonStyle(theme: theme, accented: true, reduceMotion: reduceMotion))
          .help("Add a sample push request")
        } else {
          HStack(spacing: 5) {
            Image(systemName: "laptopcomputer")
              .font(.system(size: 11))
            Text("This Mac")
          }
          .font(.system(size: 11))
          .foregroundStyle(theme.mutedText)
        }

        Spacer(minLength: 8)

        Button {
          NSApp.terminate(nil)
        } label: {
          HStack(spacing: 4.5) {
            Image(systemName: "power")
              .font(.system(size: 10.5, weight: .semibold))
            Text("Quit")
          }
        }
        .buttonStyle(FooterUtilityButtonStyle(theme: theme, accented: false, reduceMotion: reduceMotion))
        .keyboardShortcut("q", modifiers: .command)
        .disabled(!model.canQuit)
        .help(model.canQuit ? "Quit Nod" : "Finish or cancel the current operation before quitting")
      }
    }
  }

  // MARK: - Helpers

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
  let review: Review
  let mode: ReviewRowMode
  let isExpanded: Bool
  let theme: HoneyTheme
  let reduceMotion: Bool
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
          .frame(width: 36, height: 34)

        Button(action: onToggleExpand) {
          VStack(alignment: .leading, spacing: 4) {
            topLine
            branchAndAccountLine
            commitsList
            if case .history(let entry) = mode {
              let meta = OutcomeMeta(entry: entry)
              if let detail = meta.detail, !detail.isEmpty {
                outcomeReasonBanner(detail: detail, kind: meta.kind)
                  .padding(.top, 2)
              }
            }
          }
          .padding(.top, 9)
          .padding(.bottom, 9)
          .padding(.trailing, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(review.request.repository), \(review.request.branch) to origin/\(review.request.branch)")
        .accessibilityHint(isExpanded ? "Collapse full commit details" : "Expand full commit details")
      }

      if isExpanded {
        expandedDetails
          .padding(.leading, 36)
          .padding(.trailing, 12)
          .padding(.bottom, 10)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
      }
    }
    .background(rowBackground)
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
          RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(selected ? theme.checkboxFill : Color.clear)
            .frame(width: 16, height: 16)
            .overlay(
              RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(selected ? Color.clear : theme.checkboxBorder, lineWidth: 1.5)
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
        .frame(width: 36, height: 34)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!interactive)
      .opacity(interactive ? 1.0 : 0.55)
      .accessibilityLabel("Select \(review.request.repository) to origin/\(review.request.branch)")
      .accessibilityValue(selected ? "Selected" : "Not selected")

    case .history:
      Image(systemName: "laptopcomputer")
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(theme.mutedText)
        .frame(width: 36, height: 34)
        .accessibilityHidden(true)
    }
  }

  private var topLine: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      repoTitle
        .layoutPriority(1)

      Spacer(minLength: 6)

      switch mode {
      case .pending:
        HStack(spacing: 4) {
          Image(systemName: "laptopcomputer")
            .font(.system(size: 11, weight: .medium))
          Text("This Mac")
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(theme.mutedText)
        .fixedSize()

      case .history(let entry):
        let meta = OutcomeMeta(entry: entry)
        HStack(spacing: 4) {
          Image(systemName: meta.symbol)
            .font(.system(size: 11, weight: .semibold))
          Text(meta.badgeTitle)
            .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(theme.color(for: meta.kind))
        .fixedSize()
      }

      Image(systemName: "chevron.right")
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(theme.mutedText)
        .rotationEffect(.degrees(isExpanded ? 90 : 0))
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8), value: isExpanded)
        .frame(width: 12)
    }
  }

  private var repoTitle: some View {
    Group {
      if let owner = repoParts.owner {
        Text("\(owner)/")
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(theme.mutedText)
          + Text(repoParts.name)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(.primary)
      } else {
        Text(repoParts.name)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(.primary)
      }
    }
    .tracking(-0.25)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var branchAndAccountLine: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 5) {
        Image(systemName: "arrow.triangle.branch")
          .font(.system(size: 10.5, weight: .medium))
          .foregroundStyle(theme.mutedText)

        Text(review.request.branch)
          .font(.system(size: 11.5, weight: .regular, design: .monospaced))
          .foregroundStyle(theme.subText)
          .fixedSize(horizontal: false, vertical: true)

        Image(systemName: "arrow.right")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundStyle(theme.mutedText)

        Text("origin/\(review.request.branch)")
          .font(.system(size: 11.5, weight: .medium, design: .monospaced))
          .foregroundStyle(theme.accentInk)
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack(spacing: 6) {
        HStack(spacing: 3.5) {
          Image(systemName: "checkmark.seal.fill")
            .font(.system(size: 10))
            .foregroundStyle(theme.okInk)
          Text(formattedAccount(review.account))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(theme.subText)
        }

        Text("·")
          .font(.system(size: 11))
          .foregroundStyle(theme.mutedText)

        if isNewBranch {
          HStack(spacing: 3) {
            Image(systemName: "sparkles")
              .font(.system(size: 9.5, weight: .semibold))
            Text("New branch")
              .font(.system(size: 11, weight: .medium))
          }
          .foregroundStyle(theme.accentInk)
        } else {
          HStack(spacing: 3) {
            Image(systemName: "forward.fill")
              .font(.system(size: 8.5, weight: .semibold))
            Text("Fast-forward")
              .font(.system(size: 11))
          }
          .foregroundStyle(theme.mutedText)
        }

        if case .history(let entry) = mode {
          Spacer(minLength: 4)
          Text(entry.date.formatted(date: .omitted, time: .shortened))
            .font(.system(size: 10.5))
            .monospacedDigit()
            .foregroundStyle(theme.mutedText)
        } else if visibleCommits.count > 1 {
          Text("·")
            .font(.system(size: 11))
            .foregroundStyle(theme.mutedText)
          Text(commitCount(visibleCommits.count))
            .font(.system(size: 11))
            .foregroundStyle(theme.mutedText)
        }
      }
    }
  }

  private var commitsList: some View {
    VStack(alignment: .leading, spacing: 3) {
      ForEach(Array(visibleCommits.enumerated()), id: \.offset) { _, commit in
        HStack(alignment: .firstTextBaseline, spacing: 7) {
          Text(shortSHA(commit.id))
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .foregroundStyle(theme.secondaryInk)
            .fixedSize()

          Text(commit.subject)
            .font(.system(size: 12))
            .foregroundStyle(theme.subText)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(.top, 1)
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
      detailPair(label: "Source", value: "This Mac")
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
  let theme: HoneyTheme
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
      return "\(pushCount(queuedOutsideCount)) waiting separately · \(preparingCount) preparing."
    }
    if queuedOutsideCount > 0 {
      return "\(pushCount(queuedOutsideCount)) waiting separately."
    }
    if preparingCount > 0 {
      return "\(preparingCount) incoming request\(preparingCount == 1 ? "" : "s") preparing."
    }
    return "Only the pushes above are included."
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "touchid")
          .font(.system(size: 25, weight: .regular))
          .foregroundStyle(theme.accentInk)
          .opacity(reduceMotion ? 1.0 : (pulse ? 0.5 : 1.0))
          .shadow(color: theme.accentInk.opacity(reduceMotion ? 0 : (pulse ? 0.55 : 0.08)), radius: 6)
          .frame(width: 28, height: 28)

        VStack(alignment: .leading, spacing: 2.5) {
          Text(titleText)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)

          Text(subtitleText)
            .font(.system(size: 11))
            .foregroundStyle(theme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: 6)

        Button("Cancel", action: onCancel)
          .buttonStyle(QuietPillButtonStyle(theme: theme, reduceMotion: reduceMotion))
          .disabled(!canCancel)
          .keyboardShortcut(canCancel ? .cancelAction : nil)
          .help(canCancel ? "Cancel approval" : "Push is already underway and cannot be cancelled")
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 10)

      GeometryReader { proxy in
        let width = proxy.size.width
        let barWidth = max(width * 0.42, 92)
        ZStack(alignment: .leading) {
          Rectangle()
            .fill(theme.hairline.opacity(0.6))
          Capsule()
            .fill(theme.buttonGradient)
            .frame(width: reduceMotion ? width : barWidth, height: 2.5)
            .offset(x: reduceMotion ? 0 : (sweep ? width : -barWidth))
        }
      }
      .frame(height: 2.5)
      .clipped()
    }
    .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .strokeBorder(theme.hairline, lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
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
  let theme: HoneyTheme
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

      Text(count == 1 ? "Preparing 1 incoming push request…" : "Preparing \(count) incoming push requests…")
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
  let theme: HoneyTheme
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
  let kind: OutcomeKind?
  var customSymbol: String? = nil
  let theme: HoneyTheme
  let reduceMotion: Bool

  @ViewState private var appeared = false

  private var tint: Color {
    guard let kind else { return theme.accentInk }
    switch kind {
    case .pushed: return theme.accentInk
    case .denied, .failed: return theme.badInk
    case .unknown: return theme.warnInk
    }
  }

  private var showAnimatedCheck: Bool {
    customSymbol == nil && (kind == nil || kind == .pushed)
  }

  var body: some View {
    ZStack {
      Circle()
        .fill(tint.opacity(0.11))
        .frame(width: 48, height: 48)
      Circle()
        .strokeBorder(tint.opacity(0.75), lineWidth: 1.1)
        .frame(width: 48, height: 48)

      if showAnimatedCheck {
        SealCheckmarkShape()
          .trim(from: 0, to: (reduceMotion || appeared) ? 1 : 0)
          .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
          .frame(width: 22, height: 22)
      } else {
        let symbol: String = {
          if let customSymbol { return customSymbol }
          switch kind {
          case .denied: return "xmark"
          case .failed: return "exclamationmark.triangle"
          case .unknown: return "questionmark"
          case .pushed, .none: return "checkmark"
          }
        }()
        Image(systemName: symbol)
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
        .frame(height: maxHeight)
    }
    .frame(maxHeight: maxHeight)
  }
}

// MARK: - Button Styles

private struct HoneyPrimaryButtonStyle: ButtonStyle {
  let theme: HoneyTheme
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    StyleContent(configuration: configuration, theme: theme, reduceMotion: reduceMotion)
  }

  private struct StyleContent: View {
    let configuration: Configuration
    let theme: HoneyTheme
    let reduceMotion: Bool

    @Environment(\.isEnabled) private var isEnabled
    @ViewState private var isHovering = false

    var body: some View {
      configuration.label
        .font(.system(size: 13, weight: .semibold))
        .tracking(-0.1)
        .foregroundStyle(theme.buttonText)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(theme.buttonGradient)
            .brightness(isHovering && isEnabled ? 0.05 : 0)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(
              LinearGradient(
                colors: [Color.white.opacity(0.45), Color.white.opacity(0.06)],
                startPoint: .top,
                endPoint: .bottom
              ),
              lineWidth: 1
            )
        )
        .shadow(color: theme.honeyStart.opacity(isEnabled ? 0.18 : 0), radius: 6, y: 2)
        .opacity(isEnabled ? 1.0 : 0.42)
        .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.985 : 1.0)
        .offset(y: !reduceMotion && configuration.isPressed && isEnabled ? 0.5 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
        .onHover { isHovering = $0 }
    }
  }
}

private struct SecondaryActionButtonStyle: ButtonStyle {
  let theme: HoneyTheme
  let destructiveHover: Bool
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    StyleContent(
      configuration: configuration,
      theme: theme,
      destructiveHover: destructiveHover,
      reduceMotion: reduceMotion
    )
  }

  private struct StyleContent: View {
    let configuration: Configuration
    let theme: HoneyTheme
    let destructiveHover: Bool
    let reduceMotion: Bool

    @Environment(\.isEnabled) private var isEnabled
    @ViewState private var isHovering = false

    private var background: Color {
      if isHovering && isEnabled {
        return destructiveHover ? theme.badInk.opacity(0.16) : theme.controlHoverFill
      }
      return theme.controlFill
    }

    private var foreground: Color {
      if isHovering && isEnabled && destructiveHover {
        return theme.badInk
      }
      return .primary
    }

    var body: some View {
      configuration.label
        .font(.system(size: 13, weight: .semibold))
        .tracking(-0.1)
        .foregroundStyle(foreground)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(
              isHovering && isEnabled && destructiveHover ? theme.badInk.opacity(0.32) : theme.hairline,
              lineWidth: 1
            )
        )
        .opacity(isEnabled ? 1.0 : 0.42)
        .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.985 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
        .onHover { isHovering = $0 }
    }
  }
}

private struct DestructiveActionButtonStyle: ButtonStyle {
  let theme: HoneyTheme
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    StyleContent(configuration: configuration, theme: theme, reduceMotion: reduceMotion)
  }

  private struct StyleContent: View {
    let configuration: Configuration
    let theme: HoneyTheme
    let reduceMotion: Bool

    @Environment(\.isEnabled) private var isEnabled
    @ViewState private var isHovering = false

    var body: some View {
      configuration.label
        .font(.system(size: 13, weight: .semibold))
        .tracking(-0.1)
        .foregroundStyle(theme.destructiveButtonText)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(theme.badInk)
            .brightness(isHovering && isEnabled ? 0.05 : 0)
        )
        .opacity(isEnabled ? 1.0 : 0.42)
        .scaleEffect(!reduceMotion && configuration.isPressed && isEnabled ? 0.985 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
        .onHover { isHovering = $0 }
    }
  }
}

private struct QuietPillButtonStyle: ButtonStyle {
  let theme: HoneyTheme
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    StyleContent(configuration: configuration, theme: theme, reduceMotion: reduceMotion)
  }

  private struct StyleContent: View {
    let configuration: Configuration
    let theme: HoneyTheme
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
  let theme: HoneyTheme
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    StyleContent(configuration: configuration, theme: theme, reduceMotion: reduceMotion)
  }

  private struct StyleContent: View {
    let configuration: Configuration
    let theme: HoneyTheme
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

private struct FooterUtilityButtonStyle: ButtonStyle {
  let theme: HoneyTheme
  let accented: Bool
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    StyleContent(configuration: configuration, theme: theme, accented: accented, reduceMotion: reduceMotion)
  }

  private struct StyleContent: View {
    let configuration: Configuration
    let theme: HoneyTheme
    let accented: Bool
    let reduceMotion: Bool

    @ViewState private var isHovering = false

    var body: some View {
      configuration.label
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(accented ? theme.accentInk : (isHovering ? Color.primary : theme.mutedText))
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
          isHovering ? theme.controlFill : Color.clear,
          in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .opacity(configuration.isPressed ? 0.7 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
    }
  }
}

// MARK: - Supporting Models & Honey Theme

enum PopoverTab: Equatable {
  case queue
  case history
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
      headlineSingle = "1 push approved"
      headlinePlural = "pushes approved"
      symbol = "checkmark.circle.fill"
      detail = nil
    case .denied:
      kind = .denied
      badgeTitle = "Denied"
      headlineSingle = "1 push denied"
      headlinePlural = "pushes denied"
      symbol = "xmark.circle.fill"
      detail = nil
    case .failed(let message):
      kind = .failed
      badgeTitle = "Failed"
      headlineSingle = "Push failed"
      headlinePlural = "pushes failed"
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

private struct HoneyTheme {
  let colorScheme: ColorScheme

  private var isDark: Bool {
    colorScheme == .dark
  }

  let honeyStart = Color(hex: 0xFF8122)
  let honeyEnd = Color(hex: 0xFFDB00)
  let buttonText = Color(hex: 0x10131E)

  var buttonGradient: LinearGradient {
    LinearGradient(
      colors: [honeyStart, honeyEnd],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
  }

  var checkboxFill: Color {
    honeyStart
  }

  var accentInk: Color {
    isDark ? Color(hex: 0xFFCD37) : Color(hex: 0x8C5405)
  }

  var secondaryInk: Color {
    isDark ? Color(hex: 0xFF9356) : Color(hex: 0xA13B13)
  }

  var okInk: Color {
    isDark ? Color(hex: 0x70E8B6) : Color(hex: 0x007557)
  }

  var badInk: Color {
    isDark ? Color(hex: 0xFF9298) : Color(hex: 0xBA293A)
  }

  var warnInk: Color {
    isDark ? Color(hex: 0xFFB84D) : Color(hex: 0x9C5600)
  }

  var destructiveButtonText: Color {
    isDark ? Color(hex: 0x1D1115) : Color.white
  }

  var subText: Color {
    isDark ? Color(hex: 0xE1E4EE) : Color(hex: 0x343C49)
  }

  var mutedText: Color {
    isDark ? Color(hex: 0xAEB7C9) : Color(hex: 0x546071)
  }

  var cardFill: Color {
    isDark ? Color.white.opacity(0.05) : Color(hex: 0x142042).opacity(0.04)
  }

  var cardHoverFill: Color {
    isDark ? Color.white.opacity(0.08) : Color(hex: 0x142042).opacity(0.07)
  }

  var expandedFill: Color {
    isDark ? Color.black.opacity(0.18) : Color.white.opacity(0.74)
  }

  var controlFill: Color {
    isDark ? Color.white.opacity(0.085) : Color(hex: 0x192337).opacity(0.07)
  }

  var controlHoverFill: Color {
    isDark ? Color.white.opacity(0.145) : Color(hex: 0x192337).opacity(0.12)
  }

  var hairline: Color {
    isDark ? Color.white.opacity(0.11) : Color(hex: 0x19243A).opacity(0.12)
  }

  var checkboxBorder: Color {
    isDark ? Color(hex: 0x9DA6B9) : Color(hex: 0x626E80)
  }

  func color(for kind: OutcomeKind) -> Color {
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

private func pushCount(_ count: Int) -> String {
  "\(count) \(count == 1 ? "push" : "pushes")"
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

private func orderedUniqueAccounts(from reviews: [Review]) -> [String] {
  var seen = Set<String>()
  var result: [String] = []
  for review in reviews {
    let trimmed = review.account.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
    result.append(trimmed)
  }
  return result
}

// Select the SwiftUI property wrapper explicitly. The standalone Command Line
// Tools ship State<Value> but may omit the macOS 27 @State macro plugin.
private typealias ViewState<Value> = SwiftUI.State<Value>
