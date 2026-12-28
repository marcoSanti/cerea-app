#if DEBUG
import AppKit
import CereaCore
import Foundation

extension Samples {
    private static func user(_ id: String, _ text: String, _ hours: Double = 0.2, extra: [BlockState] = [],
                             branch: BranchState? = nil) -> MessageState {
        MessageState(id: id, role: .user, blocks: extra + [.markdown(text)], time: ago(hours), branch: branch)
    }

    private static func reply(_ id: String, _ blocks: [BlockState], _ hours: Double = 0.2, branch: BranchState? = nil,
                              streaming: Bool = false) -> MessageState {
        MessageState(id: id, role: .assistant, blocks: blocks, time: ago(hours), model: "GPT-OSS 120B",
                     branch: branch, streaming: streaming)
    }

    static func transcript(_ chat: String) -> TranscriptState {
        switch chat {
        case "markdown": markdown
        case "approval": approval
        case "streaming": streaming
        case "code": code
        case "table": table
        case "rtl": rtl
        case "failed": failed
        case "agents": agents
        case "question": question
        case "browser": browser
        case "schedule": schedule
        case "long": long
        case "rail": railChat
        case "rail-long": longRailChat
        case "launch-1": attachmentsChat
        case "delegated": delegatedChat
        case SampleArtifacts.chat: SampleArtifacts.transcript
        case SampleArtifacts.writingChat: SampleArtifacts.writing
        case "tool-words": toolWords
        case "formulas": formulas
        case "helpers": helpers
        case "details": details
        case "refused": refused
        default:
            TranscriptState(messages: [
                user("\(chat)-u", "Can you give me a short outline?"),
                reply("\(chat)-a", [.markdown("Sure. Three parts:\n\n1. What changes\n2. Who it affects\n3. What to do next")]),
            ])
        }
    }

    /// Enough messages of the user for the rail at the edge.
    static var railChat: TranscriptState { rail(turns: 14) }
    /// Five hundred messages.
    static var longRailChat: TranscriptState { rail(turns: 250) }

    private static func rail(turns: Int) -> TranscriptState {
        let asks = ["What should the menu of the offsite be?", "Make it vegetarian", "Add the prices",
                    "Which dishes can be made the day before?", "Write the shopping list", "Shorten it",
                    "And for thirty people?"]
        var messages: [MessageState] = []
        for turn in 0..<turns {
            messages.append(user("r\(turn)-u", asks[turn % asks.count], Double(turns - turn)))
            messages.append(reply("r\(turn)-a", [.markdown("Here is what I'd do for turn \(turn + 1):\n\n- A **soup** first\n- Then the roasted vegetables\n- Fruit at the end")],
                                  Double(turns - turn)))
        }
        return TranscriptState(messages: messages)
    }

    /// A chat that started a session on a computer.
    static var delegatedChat: TranscriptState {
        TranscriptState(messages: [
            user("d-u", "The upload test fails one time in ten. Have an agent on my laptop fix it."),
            reply("d-a", [
                .task(TaskCardState(id: SampleAgents.delegated.agent, title: "Fix the flaky upload test", state: .running,
                                    detail: "Ada's laptop · shop-app", kind: .session,
                                    session: LiveTaskSession(computer: SampleAgents.delegated.computer, workspace: "w-app",
                                                             agent: SampleAgents.delegated.agent, action: "started"))),
                .markdown("I started a session in shop-app. I'll tell you when it has finished."),
            ]),
        ])
    }

    static var markdown: TranscriptState {
        TranscriptState(messages: [
            user("m-u", "Look at our quota options (per user daily, per group monthly, organisation-wide monthly cap) and recommend a policy for a team of 40. Search the web for how others do it.", 0.3),
            reply("m-a", [
                .reasoning(ReasoningState(text: "The user wants one recommendation, not a survey. A daily limit per user stops a runaway script; a monthly cap per group keeps one group from using everything.", seconds: 6)),
                .tool(ToolCallState(id: "t1", name: "web_search", state: .done, summary: "usage quotas for shared LLM gateway",
                                    arguments: "{\n  \"query\": \"usage quotas for shared LLM gateway\",\n  \"count\": 5\n}",
                                    result: "5 results. The first two describe layered limits: per user, per team and a global ceiling.")),
                .markdown("""
                ## Recommendation

                Use **three layers**, from the tightest to the loosest. Each one catches what the one before misses; see the [gateway guide](https://example.org/guide) and set them with `quota set`.

                - A daily limit of 5 units per user
                  - resets at midnight, server time
                  - administrators can raise it for one day
                - A monthly cap of 200 units per group
                - An organisation-wide ceiling of 800 units

                ### Rollout

                1. Announce the limits a week before
                2. Run in *report only* mode for a month
                3. Turn enforcement on

                > A limit nobody can see is a limit nobody trusts.
                > Show the remaining quota in the account menu.

                | Layer | Window | Limit | When it is hit |
                |---|---|---|---|
                | User | day | 5 | the reply is refused |
                | Group | month | 200 | administrators are told |
                | Organisation | month | 800 | only smaller models answer |
                """),
                .sources([
                    SourceState(id: "s1", title: "Layered usage limits", url: URL(string: "https://docs.example.org/limits")!),
                    SourceState(id: "s2", title: "Quotas that people understand", url: URL(string: "https://blog.example.net/quotas")!),
                    SourceState(id: "s3", title: "Rate limiting patterns", url: URL(string: "https://en.wikipedia.org/wiki/Rate_limiting")!),
                ]),
            ], 0.3, branch: BranchState(index: 2, count: 3)),
            user("m-u2", "Shorter, please.", 0.1),
            reply("m-a2", [.markdown("Five units per user per day, 200 per group per month, 800 in total per month.")], 0.1),
        ])
    }

    static var code: TranscriptState {
        TranscriptState(messages: [
            user("c-u", "Write a script that renames my photos by the date they were taken."),
            reply("c-a", [
                .tool(ToolCallState(id: "c1", name: "python", state: .done, summary: "checked on 3 sample files",
                                    arguments: "exif_date('IMG_0001.jpg')", result: "2026:05:14 18:22:07", startsOpen: true)),
                .markdown("""
                Here it is. It never overwrites: a second photo from the same second gets a suffix.

                ```python
                from pathlib import Path
                from PIL import Image

                # Run with the folder to rename as the only argument, for example: python rename.py ~/Pictures/holiday --dry-run
                def taken(path: Path) -> str:
                    exif = Image.open(path).getexif()
                    return exif.get(36867, "unknown").replace(":", "-").replace(" ", "_")

                for i, photo in enumerate(sorted(Path(".").glob("*.jpg"))):
                    target = photo.with_name(f"{taken(photo)}_{i:04}.jpg")
                    if not target.exists():
                        photo.rename(target)
                ```

                The same in the shell, with `exiftool`:

                ```sh
                exiftool '-FileName<DateTimeOriginal' -d '%Y-%m-%d_%H%M%S%%-c.%%e' .  # rename everything here
                ```

                The average time per photo is:

                $$
                \\bar{t} = \\frac{1}{n} \\sum_{i=1}^{n} t_i
                $$
                """),
            ]),
        ])
    }

    static var table: TranscriptState {
        TranscriptState(messages: [
            user("t-u", "Compare the two pricing tiers in one table, with everything."),
            reply("t-a", [.markdown("""
            | Tier | Price per user | Seats included | Storage | Daily messages | Models | Connectors | Audit log | Support | Contract |
            |---|---|---|---|---|---|---|---|---|---|
            | Team | 12 € a month, billed every year | up to 25 | 50 GB shared | 500 | small and medium | web search, files | 30 days | email within two working days | monthly |
            | Organisation | 29 € a month | unlimited | 1 TB, then per use | unlimited | all, including the largest | all, plus your own MCP servers | one year, exportable | a named contact | yearly |

            The *Organisation* tier pays for itself above roughly 60 users.
            """)]),
        ])
    }

    static var rtl: TranscriptState {
        TranscriptState(messages: [
            user("r-u", "ترجم هذا الإعلان إلى العربية والعبرية من فضلك."),
            reply("r-a", [.markdown("""
            ## الإعلان

            يسعدنا أن نعلن عن إطلاق النسخة الجديدة من المنصة. تتضمن هذه النسخة:

            - محادثات أسرع
            - دعمًا للمشاريع المشتركة

            > سيتم التفعيل يوم الاثنين.

            ### בעברית

            אנחנו שמחים להכריז על הגרסה החדשה של הפלטפורמה. הקוד נשאר משמאל לימין:

            ```sh
            cerea --version
            ```
            """)]),
        ])
    }

    static var failed: TranscriptState {
        TranscriptState(messages: [
            user("f-u", "Summarise the vendor contract in five points.", extra: [
                .files([FileState(id: "f1", name: "vendor-contract.pdf", detail: "1.2 MB · 14 pages read", available: true,
                                  note: "Read with Page Reader Large: the chosen document reader was not available to you.",
                                  noteWarns: true)]),
            ]),
            reply("f-a", [
                .reasoning(ReasoningState(text: "Reading the contract.", seconds: 2)),
                .failure(FailureState(reason: "The model provider didn't answer in time. Your message and file are kept.")),
            ]),
        ])
    }

    static var streaming: TranscriptState {
        TranscriptState(messages: [
            user("s-u", "Draft the Q4 launch announcement."),
            reply("s-a", [
                .reasoning(ReasoningState(text: "", running: true)),
                .tool(ToolCallState(id: "st", name: "search_files", state: .running, summary: "release notes")),
                .markdown("**Cerea 4 is here.** This release is about working together:\n\n- shared projects\n- approvals you can give from your"),
            ], streaming: true),
        ])
    }

    static var approval: TranscriptState {
        TranscriptState(messages: [
            user("a-u", "Start an agent on my computer to run the tests in shop-api."),
            reply("a-a", [
                .tool(ToolCallState(id: "a1", name: "agent_start", state: .waiting, summary: "shop-api on studio-mac")),
                .approval(ApprovalState(
                    id: "ask-1", title: "Start an agent on studio-mac", askedBy: "Sub-agent “Test runner”",
                    notes: ["The reviewer suggests asking you: the command can change files."],
                    facts: [FactState(label: "Computer", value: "studio-mac"),
                            FactState(label: "Folder", value: "~/code/shop-api"),
                            FactState(label: "Mode", value: "Build: it can edit files and run commands")],
                    risks: ["Runs commands", "Changes files"],
                    asked: AskedCommand.of("{\n  \"machine\": \"studio-mac\",\n  \"workspace\": \"/Users/ada/code/shop-api\",\n  \"mode\": \"build\",\n  \"prompt\": \"Run the test suite with npm test. Fix only flaky tests, and tell me what you changed before committing anything.\"\n}", tool: "agent_start"),
                    actions: [
                        ActionState(id: "deny", label: "Deny", role: .deny),
                        ActionState(id: "chat", label: "Allow for This Chat", help: "Asks again for actions that delete or publish."),
                        ActionState(id: "once", label: "Allow Once", role: .primary),
                    ],
                    expires: Date().addingTimeInterval(3600))),
            ]),
        ])
    }

    static var browser: TranscriptState {
        TranscriptState(messages: [
            user("b-u", "Book Sala Po for Thursday at two."),
            reply("b-a", [
                .markdown("I filled the form. Confirming it books the room in your name."),
                .approval(ApprovalState(
                    id: "ask-2", title: "Press “Confirm” on rooms.example.org",
                    facts: [FactState(label: "Site", value: "rooms.example.org"),
                            FactState(label: "Page", value: "https://rooms.example.org/book?room=po&from=14:00&to=15:00&day=thursday"),
                            FactState(label: "Why you are asked", value: "It sends a form")],
                    picture: pagePicture(),
                    actions: [
                        ActionState(id: "deny", label: "Deny", role: .deny),
                        ActionState(id: "site", label: "Allow on This Site"),
                        ActionState(id: "once", label: "Allow Once", role: .primary),
                    ])),
            ]),
        ])
    }

    static var schedule: TranscriptState {
        TranscriptState(messages: [
            user("h-u", "Send me the status summary every Friday at four."),
            reply("h-a", [
                .approval(ApprovalState(
                    id: "ask-3", title: "Create a schedule",
                    facts: [FactState(label: "Name", value: "Weekly status"),
                            FactState(label: "Repeats", value: "Every Friday at 16:00 (Europe/Rome)"),
                            FactState(label: "Task", value: "Summarise this week's merged changes and open incidents, in five points.")],
                    actions: [ActionState(id: "deny", label: "Deny", role: .deny), ActionState(id: "once", label: "Create Schedule", role: .primary)],
                    status: .answered("Allowed on your iPhone"))),
                .markdown("Done. The first summary arrives on Friday."),
                .task(TaskCardState(id: "k1", title: "Weekly status", state: .done, detail: "Next run on Friday at 16:00")),
            ]),
        ])
    }

    static var question: TranscriptState {
        TranscriptState(messages: [
            user("q-u", "Help me plan the team offsite."),
            reply("q-a", [
                .markdown("Two things first."),
                .question(QuestionState(
                    id: "q-1", title: "About the offsite",
                    fields: [
                        FieldState(id: "len", label: "How long should it be?",
                                   kind: .choice(options: ["One day", "Two days with a night away"], multiple: false, other: "Something else")),
                        FieldState(id: "want", label: "What should it include?",
                                   kind: .choice(options: ["Planning", "A walk", "Dinner together"], multiple: true, other: nil)),
                        FieldState(id: "note", label: "Anything to avoid?", kind: .text(placeholder: "Optional"), required: false),
                    ],
                    actions: [ActionState(id: "skip", label: "Skip", role: .deny), ActionState(id: "send", label: "Answer", role: .primary)])),
            ]),
        ])
    }

    /// The model's own questions, one at a time, and a connector's form with a date, a mail address and limits.
    static var forms: TranscriptState {
        var stepped = QuestionState(
            id: "q-2", title: "Before I book the room", fields: [
                FieldState(id: "when", label: "Which half of the day?",
                           kind: .choice(options: ["Morning", "Afternoon"], multiple: false, other: "Something else")),
                FieldState(id: "kit", label: "What do you need in the room?",
                           kind: .choice(options: ["Screen", "Whiteboard", "Coffee"], multiple: true, other: nil)),
            ], actions: [ActionState(id: "skip", label: "Skip", role: .deny), ActionState(id: "send", label: "Send", role: .primary)])
        stepped.stepped = true
        var date = FieldState(id: "day", label: "Day", kind: .text(placeholder: ""), initial: ["2026-03-09"])
        date.limits = AnswerLimits(format: "date")
        var mail = FieldState(id: "mail", label: "Send the confirmation to", kind: .text(placeholder: ""), initial: ["anna@"])
        mail.limits = AnswerLimits(format: "email")
        var seats = FieldState(id: "seats", label: "Seats", kind: .text(placeholder: "Whole number"), initial: ["40"])
        seats.limits = AnswerLimits(number: true, integer: true, minimum: 1, maximum: 30)
        var extras = FieldState(id: "extras", label: "Extras",
                                kind: .choice(options: ["Projector", "Phone", "Flip chart"], multiple: true, other: nil),
                                required: false, initial: ["Projector", "Phone"])
        extras.limits = AnswerLimits(maxItems: 2)
        var form = QuestionState(
            id: "q-3", title: "Book a meeting room", askedBy: "rooms", fields: [date, mail, seats, extras],
            actions: [ActionState(id: "decline", label: "Decline", role: .deny), ActionState(id: "send", label: "Send", role: .primary)])
        form.message = "The booking system needs a few details."
        return TranscriptState(messages: [
            user("f-u", "Book us a room for the offsite."),
            reply("f-a", [.question(stepped), .question(form)]),
        ])
    }

    static var agents: TranscriptState {
        TranscriptState(messages: [
            user("g-u", "Should a team of ten use SQLite or Postgres? Look into it properly."),
            reply("g-a", [
                .subAgent(SubAgentState(id: "g1", title: "Research: write concurrency in SQLite", state: .done, steps: [
                    ToolCallState(id: "g11", name: "web_search", state: .done, summary: "sqlite WAL concurrent writers"),
                    ToolCallState(id: "g12", name: "fetch_url", state: .failed, summary: "forum.example.org",
                                  result: "The page needs a sign-in."),
                ], report: "Writes are serialised. With WAL, readers don't wait for the writer.", startsOpen: true)),
                .subAgent(SubAgentState(id: "g2", title: "Research: hosting costs for Postgres", state: .running)),
                .task(TaskCardState(id: "g3", title: "Benchmark both with our own data", state: .running, detail: "Started 4 minutes ago. You get a message when it ends.")),
                .markdown("For ten users, **SQLite is enough** unless several services write at once. The cost figures are still coming."),
                .stopped,
            ]),
        ])
    }

    static var attachmentsChat: TranscriptState {
        TranscriptState(messages: [
            user("x-u", "Here are the whiteboard photos and the notes. Turn them into release notes.", extra: [
                .images([ImageState(id: "i1", name: "whiteboard-1.png", data: picture(.systemTeal, .systemIndigo)),
                         ImageState(id: "i2", name: "whiteboard-2.png", data: picture(.systemOrange, .systemPink))]),
                .files([FileState(id: "x1", name: "notes-from-tuesday.md", detail: "Markdown · 8 KB"),
                        FileState(id: "x2", name: "roadmap.xlsx", detail: "Spreadsheet · 46 KB")]),
            ]),
            reply("x-a", [
                .markdown("I made a draft and a chart of the dates on the board."),
                .images([ImageState(id: "i3", name: "timeline.png", data: picture(.systemGreen, .systemBlue))]),
                .files([FileState(id: "x3", name: "release-notes-draft.docx", detail: "Document · 24 KB")]),
            ]),
        ])
    }

    /// Three hundred messages.
    static var long: TranscriptState {
        let topics = ["the slow query", "the cache", "the dashboard", "the alert", "the index", "the rollback"]
        var out: [MessageState] = []
        for i in 0..<150 {
            let topic = topics[i % topics.count]
            out.append(user("l-u\(i)", "Question \(i + 1): what did we learn about \(topic)?", Double(150 - i)))
            var text = "About \(topic): the cause was found in the logs, and the fix is small."
            if i % 4 == 1 { text += "\n\n- measure first\n- change one thing\n- write it down" }
            if i % 7 == 2 { text += "\n\n```sql\nSELECT route, count(*) FROM requests WHERE ms > 800 GROUP BY route ORDER BY 2 DESC;\n```" }
            out.append(reply("l-a\(i)", [.markdown(text)], Double(150 - i)))
        }
        return TranscriptState(messages: out, hasEarlier: true)
    }
}
#endif
