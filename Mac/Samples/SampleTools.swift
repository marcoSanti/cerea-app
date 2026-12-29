#if DEBUG
import CereaCore
import Foundation

/// A server's answers for the pictures of the Tools.
enum SampleTools {
    static let features = ["schedules": true, "agents": true, "agentSchedules": true]

    @MainActor static func context(unavailable: Bool = false, empty: Bool = false) -> PageContext? {
        PageContext.sample(features: features) { method, path, query in
            guard method == "GET" else { return (204, "") }
            switch path {
            case "tools": return (200, unavailable ? noTools : status)
            case "tools/runs":
                if empty { return (200, #"{"items":[]}"#) }
                return (200, query["tool"] == "transcription" ? recordings : documents)
            case "tools/voices":
                return (200, #"{"voices":[{"id":"anna","label":"Anna"},{"id":"marco","label":"Marco"}],"defaultVoice":"anna"}"#)
            case "schedules": return (200, empty ? #"{"items":[],"maxSchedules":20}"# : schedules)
            case "schedules/access":
                return (200, #"{"required":true,"granted":true,"active":true,"chatSchedules":2}"#)
            case "schedules/runs": return (200, scheduleRuns)
            default: return (404, #"{"code":"not_found","detail":""}"#)
            }
        }
    }

    static let schedules = #"""
    {"maxSchedules":20,"items":[
    {"id":"s1","name":"Morning briefing","target":{"kind":"chat","chat":{"mode":"dedicated","model":"example/swift-large","permissionMode":"ask"}},"targetLabel":"A dedicated chat","prompt":"Summarise what changed since yesterday.","recurrence":{"type":"weekdays","weekdays":{"at":"08:30"}},"timezone":"Europe/Rome","enabled":true,"nextRunAt":"2026-05-05T06:30:00Z","again":{"at":"2026-05-04T09:00:00Z","note":"The report was not there yet: look once more."},"lastRunAt":"2026-05-04T06:30:00Z","lastStatus":"sent","createdBy":{"kind":"chat","chat":{"conversationId":"c1","title":"Planning the week"}}},
    {"id":"s2","name":"Nightly test run with a name long enough to take a second line in a small window","target":{"kind":"agent","agent":{"computerId":"m1","workspaceId":"w1","sessionMode":"new","permissionMode":"allow"}},"targetLabel":"Workstation · river-model","prompt":"Run the tests and report failures.","recurrence":{"type":"daily","daily":{"at":"02:00"}},"timezone":"UTC","enabled":true,"accessIssue":"The computer has not been seen for two days.","nextRunAt":"2026-05-05T02:00:00Z","lastRunAt":"2026-05-04T02:00:00Z","lastStatus":"failed","maxOccurrences":30,"firedCount":12},
    {"id":"s3","name":"Monthly figures","target":{"kind":"chat","chat":{"mode":"new","model":"example/careful"}},"targetLabel":"A new chat each time","prompt":"Collect the figures.","recurrence":{"type":"cron","cron":{"expr":"0 9 1 * *"}},"timezone":"Europe/London","enabled":false,"disabledReason":"Switched off after repeated failures."}
    ]}
    """#
    private static let scheduleRuns = #"""
    {"items":[
    {"id":"o1","scheduleId":"s1","firedAt":"2026-05-04T06:30:00Z","status":"sent","result":{"kind":"chat","label":"Morning briefing","chat":{"conversationId":"c1"}}},
    {"id":"o0","scheduleId":"s1","firedAt":"2026-05-04T09:00:00Z","status":"sent","trigger":"again","result":{"kind":"chat","label":"Morning briefing","chat":{"conversationId":"c1"}}},
    {"id":"o2","scheduleId":"s1","firedAt":"2026-05-03T10:12:00Z","status":"failed","trigger":"manual","detail":"The model did not answer in time."},
    {"id":"o3","scheduleId":"s1","firedAt":"2026-05-01T06:30:00Z","status":"skipped-no-access","detail":"Sign in again to let scheduled chats run."}
    ]}
    """#
    static func decoded<Value: Decodable>(_ type: Value.Type, _ json: String) -> Value? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private static let status = #"""
    {"extraction":{"available":true,"reachable":true,"documentReaders":[{"id":"example/reader","local":true},{"id":"example/ocr-large","local":false}],"defaultDocumentReaderId":"example/reader","pdfOnly":false,"maxBytes":52428800},
    "transcription":{"available":true,"reachable":true,"modelIds":["example/listen","example/listen-large"],"defaultModelId":"example/listen","maxBytes":104857600},
    "speech":{"available":true,"reachable":true,"modelIds":["example/speak"],"defaultModelId":"example/speak","maxChars":4096}}
    """#
    private static let noTools = #"""
    {"extraction":{"available":false,"reachable":true,"documentReaders":[],"maxBytes":52428800},
    "transcription":{"available":false,"reachable":false,"modelIds":[],"maxBytes":104857600},
    "speech":{"available":false,"reachable":true,"modelIds":[],"maxChars":4096}}
    """#
    private static let documents = #"""
    {"items":[
    {"id":"r1","tool":"extraction","name":"River sediments, field report 2026.pdf","type":"application/pdf","size":2483000,"createdAt":"2026-05-04T09:12:00Z","results":[{"key":"a"},{"key":"b"}]},
    {"id":"r2","tool":"extraction","name":"A scanned form with a very long name that does not fit on one line of the list at all.png","type":"image/png","size":810000,"createdAt":"2026-04-28T16:40:00Z","results":[{"key":"a"}]}
    ]}
    """#
    private static let recordings = #"""
    {"items":[
    {"id":"t1","tool":"transcription","name":"Weekly meeting.m4a","type":"audio/mp4","size":6400000,"createdAt":"2026-05-02T14:00:00Z","results":[{"key":"a"}]}
    ]}
    """#

    static let text = """
    # Field report

    Samples were taken at **four** points along the river.

    | Point | Depth (cm) | Organic matter |
    |---|---|---|
    | A | 12 | 3.1% |
    | B | 20 | 4.7% |

    - The water level was low.
    - Point C could not be reached.
    """

    static func document() -> ToolResult {
        var result = ToolResult(text: text, name: "River sediments, field report 2026.pdf")
        result.pages = 3
        result.documentReaderId = "example/reader"
        result.wholeRead = true
        return result
    }

    static func transcript() -> ToolResult {
        var result = ToolResult(text: "Good morning. Let's start with the sampling plan, then the budget.",
                                name: "Weekly meeting.m4a")
        result.language = "en"
        result.model = "example/listen"
        result.durationSeconds = 754
        result.cached = true
        return result
    }

    /// Two seconds of silence, so that the player has a length.
    static var sound: Data {
        let rate = 8_000, count = rate * 2
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: Array(value.utf8)) }
        func number(_ value: Int, _ bytes: Int) {
            for index in 0..<bytes { data.append(UInt8((value >> (8 * index)) & 0xff)) }
        }
        text("RIFF"); number(36 + count, 4); text("WAVE")
        text("fmt "); number(16, 4); number(1, 2); number(1, 2); number(rate, 4); number(rate, 4); number(1, 2); number(8, 2)
        text("data"); number(count, 4)
        data.append(contentsOf: [UInt8](repeating: 128, count: count))
        return data
    }
}
#endif
