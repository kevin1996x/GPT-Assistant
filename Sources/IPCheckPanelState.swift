import Foundation

enum IPPanelPhase { case idle, checking, ready, failed }

/// Main-thread confined state only, no requests, preferences or logs.
/// Close first, cancel associated Task next. Late completions are always rejected.
final class IPCheckPanelState {
    private var active: UUID?
    private(set) var isOpen = false
    private(set) var phase: IPPanelPhase = .idle
    private(set) var result: IPCheckResult?
    private(set) var isRevealed = false
    var displayAddress: String? { isRevealed ? result?.address : result?.maskedAddress }

    func open() {
        guard !isOpen else { return }
        isOpen = true
        reset()
    }
    func close() {
        isOpen = false
        reset()
    }
    private func reset() {
        active = nil
        result = nil
        isRevealed = false
        phase = .idle
    }
    /// Only invoke after a fresh affirmative consent dialog.
    func begin(userConfirmed: Bool) -> UUID? {
        guard isOpen, userConfirmed, active == nil else { return nil }
        reset()
        phase = .checking
        let ticket = UUID()
        active = ticket
        return ticket
    }
    @discardableResult
    func complete(_ ticket: UUID, result: IPCheckResult) -> Bool {
        guard isOpen, active == ticket else { return false }
        active = nil
        self.result = result
        isRevealed = false
        phase = .ready
        return true
    }
    @discardableResult
    func fail(_ ticket: UUID) -> Bool {
        guard isOpen, active == ticket else { return false }
        reset()
        phase = .failed
        return true
    }
    func toggleReveal() {
        if isOpen, result != nil { isRevealed.toggle() }
    }
    func addressForCopy(userConfirmed: Bool) -> String? {
        isOpen && userConfirmed ? result?.address : nil
    }
}
