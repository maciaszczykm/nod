import AppKit
import Combine
import LocalAuthentication
import NodCore

enum StatusTone { case info, success, warning, error }

@MainActor
final class AppModel: ObservableObject {
  @Published private(set) var queue = ReviewQueue()
  @Published private(set) var busy = false
  @Published private(set) var status = ""
  private(set) var statusTone: StatusTone = .info
  private var shuttingDown = false
  @Published private(set) var denying = false

  private func report(_ message: String, _ tone: StatusTone = .info) {
    statusTone = tone
    status = message
  }
  @Published private(set) var preparing = 0
  @Published private(set) var nodCount = 0
  @Published private(set) var demo: Bool
  @Published private(set) var canCancel = false

  private let defaults: UserDefaults?
  @Published var demoLogin = false
  @Published var preferences: Preferences {
    didSet { if let defaults { preferences.save(to: defaults) } }
  }

  private let broker = GitBroker()
  private var inbox: Inbox?
  private var tickets: [UUID: UUID] = [:]
  private var context: LAContext?
  private var attempt: UUID?
  private var inFlight: UUID?
  private var listening: Task<Void, Never>?
  private var sampleIndex = 0
  var onReviewReady: (() -> Void)?
  private var pendingAtClose = Set<UUID>()
  var hasNewReviewsWhileClosed: Bool {
    !visible && queue.pending.contains { !pendingAtClose.contains($0.id) }
  }

  @Published var visible = false {
    didSet {
      if visible {
        queue.sealSelection()
      } else {
        pendingAtClose = Set(queue.pending.map(\.id))
      }
    }
  }

  init(demo: Bool, defaults: UserDefaults? = .standard) {
    self.demo = demo
    self.defaults = demo ? nil : defaults
    preferences = Preferences(defaults: self.defaults)
    if demo {
      for _ in 0..<3 { addDemo() }
    }
  }

  func start() {
    guard !demo, listening == nil, !shuttingDown else { return }
    listening = Task {
      var recovering = false
      while !Task.isCancelled {
        do {
          if inbox == nil {
            let box = try Inbox()
            try await box.start()
            inbox = box
          }
          guard let box = inbox else { return }
          try await box.heartbeat()
          if recovering {
            recovering = false
            if status.hasPrefix("Inbox unavailable.") { report("") }
          }
          await processCancellations(box)
          if preparing == 0, queue.pending.count < 8, !busy, !Task.isCancelled,
            let ticket = try await box.next()
          {
            // An external quit can arrive while the actor is reading the bundle.
            guard !Task.isCancelled else {
              ticket.cleanup()
              try? await box.reply(ticket.id, .denied)
              return
            }
            preparing += 1
            Task { await self.receive(ticket, from: box) }
          }
          try await Task.sleep(for: .milliseconds(500))
        } catch is CancellationError {
          return
        } catch {
          recovering = true
          if !busy { report("Inbox unavailable. " + error.localizedDescription, .error) }
          try? await Task.sleep(for: .seconds(4))
        }
      }
    }
  }

  private func receive(_ ticket: Ticket, from box: Inbox) async {
    defer { ticket.cleanup(); preparing -= 1 }
    do {
      let item = try await broker.prepare(ticket.request, bundle: ticket.bundle)
      guard !Task.isCancelled, !(box.cancelled(ticket.id)) else {
        await broker.discard(item)
        try await box.reply(ticket.id, .denied)
        return
      }
      guard enqueuePrepared(item, ticketID: ticket.id) else {
        await broker.discard(item)
        try await box.reply(ticket.id, .failed("That destination already has a pending request."))
        return
      }
    } catch {
      let message = (error as? BrokerError)?.localizedDescription ?? "Cannot prepare this request."
      if !busy { report(message, .error) }
      try? await box.reply(ticket.id, .failed(message))
    }
  }

  func enqueuePrepared(_ item: Review, ticketID: UUID) -> Bool {
    if visible || busy { queue.sealSelection() }
    guard queue.enqueue(item) else { return false }
    tickets[item.id] = ticketID
    if !busy { report("") }
    if preferences.autoOpen && !visible && !busy && !shuttingDown { onReviewReady?() }
    return true
  }

  private func processCancellations(_ box: Inbox) async {
    for item in queue.pending {
      guard let ticket = tickets[item.id], box.cancelled(ticket),
        tickets[item.id] == ticket, item.id != inFlight
      else { continue }
      if canCancel && queue.active.contains(item) { cancel() }
      queue.withdraw(item.id)
      tickets[item.id] = nil
      try? await box.reply(ticket, .denied)
      await broker.discard(item)
    }
  }

  func toggle(_ id: UUID) { if !busy { queue.toggle(id) } }
  func toggleAll() { if !busy { queue.toggleAll() } }
  func clearHistory() { queue.clearHistory() }

  func cancel() {
    guard canCancel else { return }
    attempt = nil
    context?.invalidate()
    context = nil
    queue.cancel()
    busy = false
    canCancel = false
    report("Cancelled. No pushes sent.", .warning)
  }

  func approve() {
    guard !busy, !shuttingDown else { return }
    let items = queue.begin()
    guard !items.isEmpty else { return }
    guard Set(items.map { $0.account.lowercased() }).count == 1 else {
      queue.cancel()
      report("Select requests for one verified GitHub account at a time.", .warning)
      return
    }
    let token = UUID()
    attempt = token
    busy = true
    canCancel = true
    if demo {
      report("Simulating Touch ID…")
      Task {
        try? await Task.sleep(for: .seconds(2))
        await authenticated(token, success: true)
      }
      return
    }

    // A fresh context per immutable batch. No password fallback or authorization reuse.
    let auth = LAContext()
    auth.localizedFallbackTitle = ""
    auth.touchIDAuthenticationAllowableReuseDuration = 0
    var error: NSError?
    guard auth.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error),
      auth.biometryType == .touchID
    else {
      cancel()
      report("Touch ID is unavailable. Unlock Touch ID and try again.", .error)
      return
    }
    context = auth
    report("Waiting for Touch ID…")
    let first = items[0]
    let reason =
      items.count == 1
      ? "Push \(first.request.head.prefix(10)) to \(first.request.repository) / \(first.request.branch) as @\(first.account)"
      : "Approve the \(items.count) selected GitHub pushes as @\(first.account)"
    auth.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { [weak self] success, _ in
      Task { @MainActor [weak self] in await self?.authenticated(token, success: success) }
    }
  }

  private func authenticated(_ token: UUID, success: Bool) async {
    guard attempt == token, canCancel else { return }
    guard success else { cancel(); report("Touch ID did not authorize this batch.", .error); return }
    attempt = nil
    context?.invalidate()
    context = nil
    canCancel = false
    let frozen = queue.active
    var completed = 0
    for item in frozen {
      guard queue.active.contains(item) else { continue }
      report("Pushing \(item.request.repository)…")
      if demo {
        await complete(item, .pushed)
        completed += 1
        continue
      }
      guard let box = inbox, let ticket = tickets[item.id],
        !(box.cancelled(ticket)), queue.active.contains(item)
      else {
        await complete(item, .denied)
        continue
      }
      inFlight = item.id
      do {
        try await broker.push(item) { box.cancelled(ticket) }
        await complete(item, .pushed)
        completed += 1
      } catch {
        let unknown = (error as? BrokerError)?.outcomeUnknown ?? true
        await complete(item, unknown ? .unknown(error.localizedDescription) : .failed(error.localizedDescription))
        // Stop on first failure. The rest require another explicit approval.
        queue.cancel()
        report(error.localizedDescription, unknown ? .warning : .error)
        inFlight = nil
        busy = false
        return
      }
      inFlight = nil
    }
    if completed > 0 { nodCount += 1 }
    report(
      (demo ? "Demo · " : "") + "\(completed) of \(frozen.count) pushed.",
      completed == frozen.count ? .success : .warning)
    busy = false
  }

  private func complete(_ item: Review, _ outcome: Outcome) async {
    guard queue.active.contains(item) else { return }
    queue.finish(item.id, outcome: outcome)
    if let ticket = tickets.removeValue(forKey: item.id) {
      try? await inbox?.reply(ticket, outcome)
      await broker.discard(item)
    }
  }

  func deny() {
    guard !busy, !shuttingDown else { return }
    let items = queue.begin()
    guard !items.isEmpty else { return }
    denying = true
    busy = true
    report("Denying selected requests…")
    Task {
      for item in items { await complete(item, .denied) }
      let message = items.count == 1 ? "Denied 1 request." : "Denied \(items.count) requests."
      report(queue.pending.isEmpty ? "" : message, .warning)
      denying = false
      busy = false
    }
  }

  var canQuit: Bool { !shuttingDown && !busy && preparing == 0 && inFlight == nil }

  func beginShutdown() -> Bool {
    guard canQuit else { return false }
    shuttingDown = true
    listening?.cancel()
    stopHeartbeat()
    return true
  }

  func finishShutdown() async {
    guard shuttingDown else { return }
    await listening?.value
    stopHeartbeat()
    for id in tickets.values { try? await inbox?.reply(id, .denied) }
    tickets.removeAll()
  }

  func stopHeartbeat() { inbox?.stop() }

  func addDemo() {
    guard demo, queue.pending.count < 8 else { return }
    let examples = [
      ("garden", "main", "Match searches without accents", "d2a4f81"),
      ("atlas-cli", "feat/export", "Add CSV export for saved views", "78e4b21"),
      ("compass", "fix/focus", "Keep keyboard focus on the map", "fa912b5"),
      ("website", "fix/nav", "Improve keyboard navigation", "39dea82"),
    ]
    let (repo, branch, subject, prefix) = examples[sampleIndex % examples.count]
    let sha = prefix + String(format: "%033lx", sampleIndex)
    let suffix = sampleIndex < examples.count ? "" : "-\(sampleIndex)"
    let request = PushRequest(repository: "example/\(repo)\(suffix)", branch: branch, head: sha)
    if visible || busy { queue.sealSelection() }
    var commits = [Commit(id: sha, subject: subject)]
    if repo == "garden" {
      commits.append(Commit(id: "938f62b" + String(repeating: "0", count: 33), subject: "Index plant names"))
    }
    queue.enqueue(
      Review(
        request: request, account: "example", base: repo == "compass" ? nil : String(repeating: "0", count: 40),
        commits: commits))
    sampleIndex += 1
  }
}
