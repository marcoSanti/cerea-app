#if os(macOS) || os(Linux)
import Foundation
import Observation

private struct UpgradeAnswer: Decodable {
    var unconfirmed: Bool?
}

extension CereaClient {
    /// It has started when this answers; `unconfirmed` says the computer did not answer.
    func upgradeGalopin(computer id: String) async throws -> Bool {
        let answer: UpgradeAnswer = try await decode(Call(method: "POST", path: ["computers", "upgrade"],
                                                          body: try Self.json(["id": .string(id)])))
        return answer.unconfirmed == true
    }
}

@MainActor
@Observable
public final class GalopinUpgradeModel {
    public private(set) var busy = false
    public private(set) var problem: CodeProblem?
    /// The connection dropped before the computer answered: it may not have started.
    public private(set) var unconfirmed = false
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored public let computer: String

    public init(_ context: PageContext, computer: String) { self.context = context; self.computer = computer }

    /// True when the computers are to be read: the server took it, or may have.
    public func start() async -> Bool {
        guard !busy else { return false }
        busy = true
        problem = nil
        unconfirmed = false
        defer { busy = false }
        let client = context.client, id = computer
        switch await context.code({ try await client.upgradeGalopin(computer: id) }) {
        case .success(let doubt):
            unconfirmed = doubt
            return true
        case .failure(let found):
            // Lost on the way: it may have started, so the computers are read all the same.
            if found == .offline || found == .unsure {
                unconfirmed = true
                return true
            }
            problem = found
        case nil: break
        }
        return false
    }
}
#endif
