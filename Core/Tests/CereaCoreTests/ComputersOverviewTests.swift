#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

final class ComputersOverviewTests: XCTestCase {
    private func row(_ id: String, _ computer: String = "on", _ mark: AgentRow.Mark = .none, _ at: Double,
                     folder: String = "w") -> AgentRow {
        AgentRow(id: AgentRef(computer: computer, agent: id), title: id, computer: computer, folder: folder,
                 folderID: folder, updated: Date(timeIntervalSince1970: at), mark: mark)
    }

    private func computer(_ id: String, _ status: AgentComputer.Status, folders: [String] = []) -> AgentComputer {
        AgentComputer(id: id, name: id, status: status,
                      folders: folders.map { AgentFolder(id: $0, name: $0, path: "/" + $0) })
    }

    func testOnlineComputersComeFirstAndOfflineLastInTheirOrder() {
        let overview = ComputersOverview(
            computers: [computer("off", .offline), computer("new", .unconfirmed), computer("b", .online),
                        computer("old", .expired), computer("a", .online)],
            others: [computer("tools", .online), computer("asleep", .offline)], sessions: [])
        XCTAssertEqual(overview.blocks.map(\.id), ["b", "a", "tools", "old", "off", "asleep"])
        XCTAssertEqual(overview.unconfirmed.map(\.id), ["new"])
        XCTAssertFalse(overview.allOffline)
    }

    func testAFolderShowsItsLatestSessionsAndSaysHowManyMoreThereAre() throws {
        var sessions = (0..<8).map { row("s\($0)", "on", .none, Double($0)) }
        sessions.append(row("other", "on", .none, 3, folder: "x"))
        let overview = ComputersOverview(computers: [computer("on", .online, folders: ["w", "x", "y"])], others: [],
                                         sessions: sessions)
        let folders = try XCTUnwrap(overview.blocks.first).folders
        XCTAssertEqual(folders.map(\.id), ["w", "x", "y"])
        XCTAssertEqual(folders[0].latest.map(\.id.agent), ["s7", "s6", "s5", "s4", "s3"])
        XCTAssertEqual(folders[0].more, 3)
        XCTAssertEqual(folders[0].sessions.count, 8)
        XCTAssertEqual(folders[1].more, 0)
        XCTAssertEqual(folders[2].sessions, [])
    }

    func testSessionsOfAFolderThatIsNotListedAreKept() {
        let overview = ComputersOverview(computers: [computer("on", .online, folders: ["w"])], others: [],
                                         sessions: [row("lost", "on", .none, 1, folder: "gone")])
        XCTAssertEqual(overview.blocks[0].folders.map(\.id), ["w", ""])
        XCTAssertEqual(overview.blocks[0].folders[1].sessions.map(\.id.agent), ["lost"])
    }

    func testOnlyOnlineComputersHaveSessionsThatWait() {
        let computers = [computer("on", .online, folders: ["w"]), computer("off", .offline, folders: ["w"])]
        let overview = ComputersOverview(computers: computers, others: [], sessions: [
            row("early", "on", .needsYou, 1), row("late", "on", .needsYou, 2), row("runs", "on", .working, 3),
            row("stale", "off", .needsYou, 100), row("nowhere", "elsewhere", .needsYou, 200),
        ])
        XCTAssertEqual(overview.waiting.map(\.id.agent), ["late", "early"])
        XCTAssertEqual(overview.blocks[1].folders[0].sessions.map(\.id.agent), ["stale"])
    }

    func testAllOfflineSpeaksOfTheComputersThatRunAgents() {
        XCTAssertTrue(ComputersOverview(computers: [computer("off", .offline)],
                                        others: [computer("tools", .online)], sessions: []).allOffline)
        XCTAssertFalse(ComputersOverview(computers: [], others: [computer("tools", .offline)],
                                         sessions: []).allOffline)
    }

    func testConnectorComputersHaveNoSessionsAndNoneIsListedTwice() {
        let overview = ComputersOverview(
            computers: [computer("on", .online), computer("on", .online)],
            others: [computer("on", .online), computer("tools", .online, folders: ["w"]),
                     computer("waits", .unconfirmed)],
            sessions: [row("s", "tools", .needsYou, 1)])
        XCTAssertEqual(overview.blocks.map(\.id), ["on", "tools"])
        XCTAssertEqual(overview.blocks.map(\.connectorsOnly), [false, true])
        XCTAssertEqual(overview.blocks[1].folders, [])
        XCTAssertEqual(overview.unconfirmed.map(\.connectorsOnly), [true])
        XCTAssertEqual(overview.waiting, [])
        XCTAssertTrue(ComputersOverview(computers: [], others: [], sessions: []).isEmpty)
    }
}
#endif
