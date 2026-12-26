#if DEBUG
import CereaCore
import Foundation

/// A server's answers for the pictures of the Resources pages and of the account's settings.
enum SamplePages {
    static let features = ["browser": true, "webSearch": true, "toolApprovalAuto": true, "knowledge": true, "memory": true,
                           "usage": true, "agents": true, "localConnectors": true, "artifactSharing": true]

    @MainActor static func context(empty: Bool = false) -> PageContext? {
        let web = Me.WebPages(administration: URL(string: "https://chat.example.org/admin"),
                              console: URL(string: "https://gateway.example.org/console"))
        return PageContext.sample(features: features, revision: 3, webPages: web) { method, path, query in
            guard method == "GET" else { return (204, "") }
            return answer(path, query: query, empty: empty)
        }
    }

    /// For the delete sheet: three sessions a chat started, or a check that fails.
    @MainActor static func deleting(failed: Bool) -> PageContext? {
        PageContext.sample(features: features, revision: CereaClient.ownedSessionsRevision) { _, path, _ in
            if path == "agents/started", !failed { return (200, started) }
            return (404, #"{"code":"not_found","detail":""}"#)
        }
    }

    private static let started = #"""
    {"items":[
    {"computerId":"m1","computer":"Laptop","agentId":"s1","title":"Fix the failing build","workspace":"sediments","conversationId":"markdown","state":"running","computerOffline":false,"usedByAnotherConversation":false},
    {"computerId":"m1","computer":"Laptop","agentId":"s2","title":"Run the migration on a copy of the measurements, then compare the totals","workspace":"sediments","conversationId":"markdown","state":"waiting_approval","computerOffline":false,"usedByAnotherConversation":true},
    {"computerId":"m2","computer":"Lab server","agentId":"s3","title":"","conversationId":"markdown","computerOffline":true,"usedByAnotherConversation":false}
    ]}
    """#

    static func answer(_ path: String, query: [String: String], empty: Bool) -> (status: Int, body: String) {
        if empty, let none = emptied[path] { return (200, none) }
        if let body = models[path] ?? connectors[path] ?? knowledge[path] ?? memory[path] ?? accountPages[path] { return (200, body) }
        if path == "connectors/detail" { return (200, connectorDetail) }
        return (404, #"{"code":"not_found","detail":""}"#)
    }

    private static let emptied = ["custom-models": #"{"items":[]}"#, "connectors": #"{"items":[]}"#,
                                  "computers": #"{"items":[]}"#, "knowledge-bases": #"{"items":[]}"#,
                                  "memories": #"{"items":[]}"#, "skills": #"{"items":[]}"#,
                                  "shares": #"{"items":[],"enabled":true}"#, "usage": #"{"sections":[]}"#]

    private static let knowledge: [String: String] = [
        "knowledge-bases": #"""
        {"items":[
        {"id":"kb1","name":"Lab handbook","description":"Protocols, safety sheets and the rules of the rooms","documentCounts":{"completed":3,"inProgress":1,"failed":1,"total":5},"owned":true,"role":"owner","stale":false,"project":null},
        {"id":"kb2","name":"A shared reading list with a name that is long enough to be cut where the window ends","documentCounts":{"completed":12,"total":12},"owned":false,"role":"viewer","project":null},
        {"id":"kb3","name":"New notes","documentCounts":{"total":0},"owned":true,"project":null},
        {"id":"kb4","name":"past chats","documentCounts":{"completed":4,"total":4},"owned":true,"project":{"id":"p1","name":"Grant application"}}
        ]}
        """#,
        "knowledge-bases/status": #"{"ready":true,"detail":null,"embeddingModelId":"example/embed","embeddingModelIds":["example/embed","example/embed-large"],"maxDocumentBytes":26214400}"#,
        "knowledge-bases/kb1": #"{"id":"kb1","name":"Lab handbook","description":"Protocols, safety sheets and the rules of the rooms","documentCounts":{"completed":3,"inProgress":1,"failed":1,"total":5},"owned":true,"role":"owner","stale":false,"project":null}"#,
        "knowledge-bases/kb1/documents": #"""
        {"items":[
        {"id":"d1","createdAt":"2026-03-01T10:00:00Z","status":"ready","title":"Buffer recipes","filename":"buffers.docx","hasFile":true,"chunkCount":42,"documentReaderId":"example/ocr"},
        {"id":"d2","createdAt":"2026-03-01T10:00:00Z","status":"embedding","title":"Safety data sheet, ethanol","filename":"sds-ethanol.pdf","hasFile":true},
        {"id":"d3","createdAt":"2026-03-01T10:00:00Z","status":"failed","title":"scan-0007","filename":"scan-0007.pdf","hasFile":true,"error":"No text was found in this file."},
        {"id":"d4","createdAt":"2026-03-01T10:00:00Z","status":"ready","title":"Room booking: who to ask and when","hasFile":false,"chunkCount":1}
        ]}
        """#,
        "knowledge-bases/kb1/shares": #"{"items":[{"kind":"user","principal":"grace@example.org","role":"viewer"},{"kind":"group","principal":"research","role":"viewer"}]}"#,
        "billing-accounts": #"{"items":[{"id":"b1","name":"research"},{"id":"b2","name":"teaching"}]}"#,
    ]

    private static let memory: [String: String] = [
        "memories": #"""
        {"items":[
        {"id":"m1","text":"Prefers short answers with no preamble.","source":"user","inPrompt":false,"createdAt":"2026-01-02T10:00:00Z"},
        {"id":"m2","text":"Works on a grant application about river sediments, due in spring. The budget table is in euros, and totals are rounded to the nearest hundred.","source":"model","conversationId":"c1","inPrompt":true,"createdAt":"2026-03-02T10:00:00Z"},
        {"id":"m3","text":"Writes in British English.","source":"user","inPrompt":true,"createdAt":"2026-04-02T10:00:00Z"}
        ]}
        """#,
        "skills": #"""
        {"items":[
        {"id":"s1","name":"meeting-notes","description":"Turns rough notes into minutes with decisions and owners.","scope":"user","enabled":true,"files":["references/template.md","scripts/dates.py"]},
        {"id":"s2","name":"reading-list","description":"A very long description of a skill, which says when the assistant should use it and goes on for longer than two lines so that the list has to cut it somewhere sensible.","scope":"user","enabled":false,"files":[]},
        {"id":"s3","name":"charts","description":"Draws charts from tables.","scope":"deployment","enabled":true,"files":[]}
        ]}
        """#,
        "skills/s1": #"{"id":"s1","name":"meeting-notes","description":"Turns rough notes into minutes with decisions and owners.","scope":"user","enabled":true,"files":["references/template.md","scripts/dates.py"],"content":"---\nname: meeting-notes\ndescription: Turns rough notes into minutes.\n---\n\n# Meeting notes\n\n1. List who was there.\n2. One line per decision, with its owner.\n"}"#,
    ]

    private static let accountPages: [String: String] = [
        "usage": #"""
        {"sections":[
        {"title":"Quotas","entries":[
        {"label":"Everyone","used":14.03,"limit":20,"unit":"EUR","period":"per month","scope":"global"},
        {"label":"Everyone · mistral-5-nano","used":19,"limit":20,"unit":"EUR","period":"per month","scope":"global"},
        {"label":"Set by you","used":1200000,"limit":5000000,"unit":"tokens","period":"per 7 days","scope":"user"},
        {"label":"Set by you","used":120,"limit":1000,"unit":"requests","period":"per day","scope":"user"},
        {"label":"Monthly budget of the river sediments research group · per member","used":214.5,"limit":1000,"unit":"EUR","period":"per month","scope":"group"},
        {"label":"Your group together","unit":"requests","period":"per day","noFigures":true,"scope":"group"}],
        "link":{"label":"Details","href":"/usage"}},
        {"title":"Code runs","entries":[],"error":"Usage could not be read just now."}
        ]}
        """#,
        "shares": #"""
        {"items":[
        {"id":"l1","title":"Sampling plan","type":"markdown","kind":"text","source":"conversation","conversationTitle":"River sediments","audience":"signed_in","status":"active","views":12,"createdAt":"2026-05-02T10:00:00Z"},
        {"id":"l2","title":"A chart with a rather long title that the row has to cut in the middle somewhere","source":"agent","conversationTitle":"lab-workstation","audience":"anyone","status":"revoked","views":1,"createdAt":"2026-04-02T10:00:00Z","expiresAt":"2026-05-02T10:00:00Z"}
        ],"enabled":true,"onAppOrigin":false}
        """#,
        "agents/auto-approval": #"""
        {"settings":{"enabled":true,"decisionModelId":"example/judge","threshold":0.85,"instructions":"","perClass":{},"sessionStartStep":"auto","sessionStartModel":null},
        "sessionModels":[{"id":"example/swift-large","name":"Swift Large"}],
        "frame":{"defaultInstructions":"Allow routine work inside the project folder: reading, building and testing.","top":"You judge one action of a coding agent.","bottom":"Answer allow or escalate.","exampleWithContext":{"command":"npm test","input":"command: npm test"}},
        "deploymentEnabled":true,"killSwitchOn":false,"decisionModels":["example/judge","example/swift-mini"],"catalogue":"ok"}
        """#,
        "agents/connectors": #"""
        {"options":[{"key":"c1","name":"Issue tracker","kind":"connector","summary":"The team's issues"},{"key":"c2","name":"Calendar","kind":"connector","summary":"","unavailable":"needs sign-in"}],
        "computers":[{"computerId":"d1","name":"Ada's laptop","options":[{"key":"d1/notes","name":"notes","kind":"local","summary":"My notes folder"}]}],
        "selected":["c1"],"appsToo":false}
        """#,
        "agents/review-log": #"""
        {"items":[
        {"id":"r1","time":"2026-06-02T10:00:00Z","computerId":"d1","computerName":"Ada's laptop","agentId":"a","class":"command","summary":"npm test","probability":0.97,"outcome":"allowed","reason":"Runs the project's tests.","applied":true,"modelId":"example/judge"},
        {"id":"r2","time":"2026-06-02T09:00:00Z","computerId":"d1","computerName":"Ada's laptop","agentId":"a","class":"outside","summary":"curl -F file=@report.csv https://files.example.org/upload/a/very/long/path/that/goes/on/and/on","probability":0.21,"outcome":"escalated","reason":"Sends a file to another service.","applied":true,"modelId":"example/judge"}
        ],"nextCursor":"n"}
        """#,
    ]

    private static let connectorDetail = #"""
    {"id":"connector:tracker","name":"Issue tracker","kind":"personal","enabled":true,"locked":false,"status":"ready","tools":[{"name":"search_issues","description":"Find issues by text, label or assignee."},{"name":"create_issue","description":"Open a new issue in a project."}],"url":"https://tracker.example.org/mcp","description":"The team's issues and boards","manageable":true,"appsAllowed":true,"auth":{"type":"oauth","scopes":["read","write"]},"connected":true,"credentialStored":true,"canSignIn":true,"keyRefused":false}
    """#

    private static let connectors: [String: String] = [
        "connectors": #"""
        {"items":[
        {"id":"connector:tracker","name":"Issue tracker","kind":"personal","enabled":true,"status":"ready","tools":[],"detail":{"url":"https://tracker.example.org/mcp","description":"The team's issues and boards","manageable":true,"auth":{"type":"oauth"},"credentialStored":true,"canSignIn":true}},
        {"id":"connector:calendar","name":"Calendar","kind":"personal","enabled":false,"status":"needs_sign_in","tools":[],"detail":{"url":"https://calendar.example.org/mcp/with/a/long/address/that/goes/on","manageable":true,"auth":{"type":"oauth"},"canSignIn":true}},
        {"id":"base:search","name":"Paper search","kind":"deployment","enabled":true,"locked":true,"status":"ready","tools":[],"detail":{"url":"https://papers.example.org","auth":{"type":"managed"}}},
        {"id":"connector:maps","name":"Maps","kind":"deployment","enabled":false,"status":"needs_sign_in","tools":[],"detail":{"url":"https://maps.example.org/mcp","description":"Each user brings their own key","auth":{"type":"own_key"},"keyHelpText":"Create a key with read access.","keyHelpUrl":"https://maps.example.org/keys"}},
        {"id":"local:d1/notes","name":"notes","kind":"computer","enabled":true,"status":"ready","tools":[],"computer":{"id":"d1","name":"Ada's laptop","server":"notes","position":0,"transport":"stdio","description":"My notes folder","state":"ready"}},
        {"id":"local:d1/crm","name":"crm","kind":"computer","enabled":false,"status":"needs_sign_in","tools":[],"computer":{"id":"d1","name":"Ada's laptop","server":"crm","position":1,"transport":"http","state":"needs-login"}}
        ]}
        """#,
        "computers": #"""
        {"items":[
        {"id":"d1","name":"Ada's laptop","kind":"computer","online":true,"pending":false,"removable":true,"agents":{"used":false,"switchable":true},"connectors":{"servers":[],"browser":"ready","browserDefault":true}},
        {"id":"d2","name":"lab-workstation-with-a-very-long-host-name","kind":"computer","online":false,"pending":true,"removable":true,"agents":{"used":false,"switchable":false},"connectors":{"servers":[],"browser":null}}
        ]}
        """#,
    ]

    private static let models: [String: String] = [
        "models": #"""
        {"items":[
        {"id":"example/swift-large","name":"Swift Large","description":"The general model: long documents, tools and pictures.","abilities":{"images":true,"tools":true,"reasoning":true},"contextLength":262144},
        {"id":"example/swift-mini","name":"Swift Mini","description":"Quick answers for short questions.","abilities":{"images":false,"tools":true,"reasoning":false},"contextLength":65536},
        {"id":"example/careful","name":"Careful Reasoner with a rather long name that has to be cut somewhere","description":"Thinks before it answers. Slower, and better with proofs, plans and code that has to be right the first time, even when the request is long.","abilities":{"images":false,"tools":false,"reasoning":true},"contextLength":131072}
        ]}
        """#,
        "custom-models": #"""
        {"items":[
        {"id":"custom:menu","name":"Menu helper","description":"Plans the week's lunches","baseModelId":"example/swift-large","systemPrompt":"You are a menu planner. Always answer with a table."},
        {"id":"custom:old","name":"Old translator","baseModelId":"example/retired","systemPrompt":"Translate into plain Italian."}
        ]}
        """#,
        "settings": #"""
        {"defaultModelId":"example/swift-large","toolOverrides":{"example/careful":true},"instructions":"Answer in British English.","adminInstructions":"Do not include personal data in examples.","language":"en","languages":["en","it","fr"],"webSearchEnabled":true,"toolApprovalPolicy":"manual","memoryEnabled":true,"showRedactionValues":false,"locationMode":"place","locationPlace":"Torino, Italy","notifications":{"permission":true,"agentTurn":true,"scheduleRun":true,"backgroundTask":true,"chatTurn":false}}
        """#,
        "document-readers": #"{"items":[{"id":"example/ocr","isDefault":true},{"id":"example/layout-reader"}]}"#,
    ]
}
#endif
