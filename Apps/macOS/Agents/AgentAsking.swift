import Foundation

/// One question to the person at a time, whichever agent asks, and a pause after a no or a question that
/// was taken back, so an agent can't keep putting prompts in front of them. The pause covers every agent, since any program
/// can give itself a new name.
@MainActor final class AgentAsking {
    private var declines = 0, withdrawals = 0
    var quietUntil = Date.distantPast
    /// The pause after the first no, doubling with each one after it up to 10 minutes.
    var declinedPause: TimeInterval = 60
    /// The pause after an agent left before the answer, which doubles the same way.
    var withdrawnPause: TimeInterval = 5
    /// The connection being asked about, or nil once it has closed.
    private(set) var connection: Int?
    private(set) var isAsking = false

    /// Why the person can't be asked now, or nil after noting that `connection` is asking.
    func begin(_ connection: Int) -> String? {
        guard !isAsking else { return "Oriv is already asking the person something. Wait for their answer." }
        guard Date.now >= quietUntil else {
            return "Oriv can't ask the person again yet. Try again in \(max(1, Int(quietUntil.timeIntervalSinceNow.rounded(.up)))) seconds."
        }
        isAsking = true
        self.connection = connection
        return nil
    }
    /// Ends the question. False when the agent that asked has gone meanwhile.
    func end() -> Bool {
        defer { isAsking = false; connection = nil }
        return connection != nil
    }
    func left(_ connection: Int) { if self.connection == connection { leftAll() } }
    func leftAll() {
        guard connection != nil else { return }
        connection = nil
        withdrawals += 1
        pause(withdrawnPause, times: withdrawals)
    }

    func allowed() { declines = 0; withdrawals = 0 }
    func declined() {
        declines += 1
        pause(declinedPause, times: declines)
    }
    private func pause(_ first: TimeInterval, times: Int) {
        quietUntil = max(quietUntil, .now + min(first * pow(2, Double(times - 1)), 600))
    }
}
