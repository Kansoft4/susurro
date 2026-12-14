import Foundation

/// Plazos para lo que puede no volver nunca (el reconocedor de Apple al terminar, por ejemplo).
enum Deadline {
    /// El resultado de `work`, o nil si tarda más de `seconds` (el trabajo sigue, pero ya nadie lo espera).
    static func within<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async -> T) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let once = Once()
            Task {
                let value = await work()
                if once.claim() { continuation.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }
}

/// Quién llega primero (el trabajo o el plazo): la continuación se reanuda una sola vez.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}
