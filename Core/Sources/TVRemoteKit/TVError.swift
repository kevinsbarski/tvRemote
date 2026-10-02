import Foundation

public enum TVError: LocalizedError, Equatable {
    case protocolViolation(String)
    case pairingRejected(status: Int)
    case badCode
    case closed
    case timeout
    case identity(String)
    case untrustedServer
    case notReady
    case rokuControlDisabled
    case approvalDenied
    case approvalTimedOut
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .protocolViolation(let m): return "Protocol error: \(m)"
        case .pairingRejected(let s): return s == 402 ? "The TV rejected the code." : "The TV rejected pairing (status \(s))."
        case .badCode: return "The code must be 6 hexadecimal characters (0-9, A-F)."
        case .closed: return "The TV closed the connection."
        case .timeout: return "The TV did not respond in time."
        case .identity(let m): return "Could not set up the secure identity: \(m)"
        case .untrustedServer: return "The TV's certificate changed. Pair again if you reset the TV."
        case .notReady: return "Not connected to the TV."
        case .rokuControlDisabled:
            return "The Roku refused the command. On the Roku, set Settings → System → Advanced system settings → Control by mobile apps to Enabled."
        case .approvalDenied: return "The TV did not allow this phone. Try again and choose Allow on the TV."
        case .approvalTimedOut: return "No answer from the TV. Look for a prompt on the TV screen and choose Allow."
        case .http(let code): return "The TV answered with HTTP \(code)."
        }
    }
}

/// Races `op` against a timer. Unlike a task group, this returns on timeout
/// even when `op` is stuck in a non-cancellable continuation.
func withTimeout<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
        let done = Box(false)
        func finish(_ r: Result<T, Error>) {
            guard !done.get() else { return }
            done.set(true)
            cont.resume(with: r)
        }
        let work = Task {
            do { finish(.success(try await op())) } catch { finish(.failure(error)) }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            work.cancel()
            finish(.failure(TVError.timeout))
        }
    }
}
