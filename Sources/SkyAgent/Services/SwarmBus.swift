import Foundation

// MARK: - Real-time teammate message bus

struct SwarmMessage: Sendable {
    let seq: Int
    let from: String
    let to: String
    let kind: String
    let text: String
    let data: [String: String]
    let timestamp: Date

    var jsonObject: [String: Any] {
        var object: [String: Any] = [
            "seq": seq,
            "from": from,
            "to": to,
            "kind": kind,
            "text": text
        ]
        if !data.isEmpty { object["data"] = data }
        return object
    }

    var logLine: String {
        let compact = text.replacingOccurrences(of: "\n", with: " ")
        var suffix = ""
        if !data.isEmpty {
            let pairs = data.keys.sorted().map { "\($0)=\(data[$0] ?? "")" }
            suffix = " {" + pairs.joined(separator: ", ") + "}"
        }
        return "[\(from)->\(to)] \(kind): \(compact)\(suffix)"
    }
}

@MainActor
final class SwarmBus {
    private(set) var messages: [SwarmMessage] = []
    private(set) var finishedAgents: Set<String> = []
    private let agentIDs: [String]
    private var sequence = 0

    private struct Waiter {
        let id: UUID
        let agent: String
        let after: Int
        let continuation: CheckedContinuation<Void, Never>
    }
    private var waiters: [Waiter] = []

    init(agentIDs: [String]) {
        self.agentIDs = agentIDs
    }

    @discardableResult
    func send(
        from: String,
        to: String,
        kind: String,
        text: String,
        data: [String: String] = [:]
    ) -> SwarmMessage {
        sequence += 1
        let recipient = to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "*" : to
        let message = SwarmMessage(
            seq: sequence,
            from: from,
            to: recipient,
            kind: kind.isEmpty ? "message" : kind,
            text: text,
            data: data,
            timestamp: Date()
        )
        messages.append(message)
        wakeWaiters()
        return message
    }

    func markFinished(agent: String) {
        finishedAgents.insert(agent)
        wakeWaiters()
    }

    func isFinished(_ agent: String) -> Bool {
        finishedAgents.contains(agent)
    }

    func unread(for agent: String, after: Int) -> [SwarmMessage] {
        messages.filter { message in
            guard message.seq > after, message.from != agent else { return false }
            return message.to == "*" || message.to == agent
        }
    }

    func latestSequence() -> Int {
        sequence
    }

    func allOthersFinished(for agent: String) -> Bool {
        let others = agentIDs.filter { $0 != agent }
        guard !others.isEmpty else { return false }
        return others.allSatisfy { finishedAgents.contains($0) }
    }

    private func hasActivity(for agent: String, after: Int) -> Bool {
        !unread(for: agent, after: after).isEmpty || allOthersFinished(for: agent)
    }

    /// Wait until there is an unread message for `agent` or every other agent
    /// has finished. Cancellation and timeout both resolve promptly.
    func waitForActivity(agent: String, after: Int, timeout: Double) async {
        let bounded = min(max(timeout, 0.05), 60)
        if hasActivity(for: agent, after: after) { return }
        let id = UUID()
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(bounded * 1000)))
            guard !Task.isCancelled else { return }
            self.resumeWaiter(id: id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if self.hasActivity(for: agent, after: after) {
                    continuation.resume()
                    return
                }
                self.waiters.append(Waiter(id: id, agent: agent, after: after, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor in self.resumeWaiter(id: id) }
        }
        timeoutTask.cancel()
        resumeWaiter(id: id)
    }

    private func resumeWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume()
    }

    private func wakeWaiters() {
        var remaining: [Waiter] = []
        var ready: [Waiter] = []
        for waiter in waiters {
            if hasActivity(for: waiter.agent, after: waiter.after) {
                ready.append(waiter)
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
        for waiter in ready {
            waiter.continuation.resume()
        }
    }
}

// MARK: - Global input arbiter

/// macOS has one pointer and one keyboard focus. Subagents think, capture
/// their own windows, read AX outlines, and talk to each other concurrently,
/// while foreground input actions are serialized here. Every action briefly
/// focuses its own window first, so agents can never type into each other's.
@MainActor
final class InputArbiter {
    private var locked = false
    private struct Waiter {
        let id: UUID
        let agent: String
        let continuation: CheckedContinuation<Void, Never>
    }
    private var queue: [Waiter] = []
    private(set) var currentOwner: String?
    private(set) var acquisitions = 0
    private(set) var waits = 0

    func acquire(agent: String) async {
        if !locked {
            locked = true
            currentOwner = agent
            acquisitions += 1
            return
        }
        waits += 1
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if !self.locked {
                    self.locked = true
                    self.currentOwner = agent
                    self.acquisitions += 1
                    continuation.resume()
                    return
                }
                self.queue.append(Waiter(id: id, agent: agent, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor in self.cancelWaiter(id: id) }
        }
    }

    func release() {
        if let next = queue.first {
            queue.removeFirst()
            currentOwner = next.agent
            acquisitions += 1
            next.continuation.resume()
        } else {
            locked = false
            currentOwner = nil
        }
    }

    func withLock<T>(agent: String, _ operation: () async throws -> T) async rethrows -> T {
        await acquire(agent: agent)
        defer { release() }
        return try await operation()
    }

    private func cancelWaiter(id: UUID) {
        guard locked, let index = queue.firstIndex(where: { $0.id == id }) else { return }
        let waiter = queue.remove(at: index)
        // Ownership passes straight to the cancelled waiter's continuation,
        // which returns immediately and releases via its defer.
        locked = true
        currentOwner = waiter.agent
        waiter.continuation.resume()
    }
}
