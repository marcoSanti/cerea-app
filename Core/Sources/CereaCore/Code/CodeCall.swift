#if os(macOS) || os(Linux)
import Foundation

extension PageContext {
    /// Runs a request about a computer. Nil when the account is gone or the task was cancelled: then
    /// nothing is shown.
    func code<T: Sendable>(_ body: () async throws -> T) async -> Result<T, CodeProblem>? {
        do {
            let value = try await body()
            guard !closed else { return nil }
            return .success(value)
        } catch {
            guard !closed, !Task.isCancelled, !(error is CancellationError) else { return nil }
            // Also what says the sign-in ended, which the engine acts on.
            if let error = error as? SignInError, case .signInRequired = error { _ = await attempt { throw error } as Result<T, LiveProblem>? }
            return .failure(CodeProblem.of(error))
        }
    }
}
#endif
