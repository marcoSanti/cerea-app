# The Mac app

Native (SwiftUI/AppKit), for chat. Web views are sealed ones only: for HTML
artifacts and for the formatted document editor. It uses the public API v3
(Cerea 0.97.0 or newer), needs macOS 14 or newer and no Apple developer account. The iPhone and iPad app is a
separate target.

## How it fits together
- `Core/` (CereaCore): no UI. API client, reply folding, sign-in. Tests run on Linux and macOS.
- `Mac/`: the new Mac app's screens. Views take plain value types ("view state", in Mac/State) and closures. They
  never see an API type. Sample data in Mac/Samples fills every screen without a server.
- `Core/Sources/CereaCore/Live/ChatEngine` holds the state of the app as plain values; `Mac/Live` maps it
  one to one to view state and does what needs the Mac (browser, files, notifications, sleep, network).
  Sample data is used only for `--pictures`.
- `Shared/EditorWebView.swift` shows the formatted document editor, sealed with the same layers (`SealedWebView.seal`).
- `Shared/SealedWebView.swift` shows HTML artifacts. `MacTests/` loads hostile pages in it on the Mac job, with
  listeners on the same computer.
- A self-signed certificate: the system's check runs first; only when it fails is the user shown the
  SHA-256 fingerprint. Trust is for that certificate at that host and port, kept in `certificates.json`
  (0600, beside the tokens); another certificate there is refused. The screen says why the system refused it.
  "Change Server…" removes it at once when the new address has the same host and port, and otherwise once
  the old server is signed out of
  (`SignIn/ServerTrust.swift`, used by every `URLSession` that talks to the server).
- Sign-out and another account remove downloaded files, pasted pictures and delivered notifications.
- Artifacts and files open in the side panel (`SidePanel`, `Views/Files/`), over whatever else is there, with its
  own width. What a chat holds, and the versions of each, is folded from its messages in Core (`Artifacts/`), as the
  web interface does. A new artifact opens the panel once while it is written, not over an edit, a session or a page,
  and not in a narrow window. Enlarged, the panel takes the whole pane; the same web view moves, so a page keeps its
  state. Closing it frees the web view and with it the page's scripts. The app's shortcuts reach the menu before the page.
- "In This Chat" (toolbar, one click) is that panel's list, laid out as the web interface's: what was made here,
  then "Helpers", "Background Work" and "Agent Sessions" (those the chat started or prompted), then its schedules,
  then "Completed" and "Archived", closed at first and again for another chat. Only what finished folds: what
  works, waits, failed, was stopped or interrupted stays in view, as does a session with a question open, one in a
  state the app does not know and one on an offline computer that was never read. A row asked about before it is
  deleted stays where it is. A helper's or task's transcript opens in the panel, with Back to the list (from a
  card in the chat it is still a sheet). A click on a session follows it beside the chat. The logic is
  `Core/…/Pages/ChatPanel.swift`, the view `Views/Chat/ChatPanelList.swift`.
- The toolbar button shows a hand when something of the chat waits for the user, else a dot while something
  works; the tooltip and the accessibility value say how many. It counts what the app already holds (open
  questions, the reply and its helpers, the event stream's background tasks, the states of the chat's sessions),
  so nothing is asked while the panel is closed, and a question that expired does not count. While the panel is
  open the helpers and tasks are read again when a reply starts or ends, and every 3 s only while one works.
- HTML, React, SVG, Mermaid and slides are drawn in the sealed view. A Mermaid block of a reply is code with a
  Preview button, and one in a document is drawn when the user asks, so no library loads before a click. Documents, tables, code, text files, PDFs and
  pictures are drawn natively; sound and video by Quick Look. A file is only ever opened in another app
  when its kind runs nothing; others are shown in the Finder.
- An Office file is shown as the server's PDF of it, as on the web (`Screen/OfficePreview.swift`; `serverPreviews`,
  Cerea 0.98.0 or newer), read only. Save, Share, "Open in" and drag keep the file itself. Where the server can't
  make it, and for the files of an agent session (the server has no PDF of those), Quick Look draws it under a note
  that the preview is simplified.
- The API leaves out the text of deleted versions, so an `update` on one can't be rebuilt. A server newer than
  0.100.0 sends the result in the part's `whole`. Without it the newest version's text is read from
  `artifacts/content` when needed, only where the chat is loaded whole and no other branch holds the identifier
  (that call folds all branches). Otherwise the version is not shown, and nothing hands out or compares its text.
- Documents and tables can be edited where the server offers it: saving makes a new version, and the editor gives way
  while the assistant writes. An edit that can't be saved when the panel moves on is kept until the document is opened
  again (`UnsavedEdits`); quitting and signing out save it first, and ask when that fails. Changed files (PDFs) are
  never saved by themselves, see below.
- A Markdown document is edited formatted, with the web interface's own editor (Milkdown Crepe), or as Markdown
  source; "Formatted" is what Edit opens. See "The formatted editor" below.
- The newest version of a PDF can be filled in and marked where the server takes new versions (`Core/…/Artifacts/
  FileEdit.swift`, `Shared/PDFMarks.swift`): PDFKit annotations of the kinds the web's editor writes, saved as a new
  version of the file. A signed or encrypted PDF, or a form that only exists as XFA, is only read, and so is the PDF
  shown before "Edit", its form fields included. The file is written whole: it is read again before it is sent, and
  nothing is sent when pages, fields or annotations would be missing. A form without any field may be left out.
- As in the web interface, a PDF is only saved when the user says so. Opening another file, closing the panel,
  changing chat, opening a link into the app or a found message, quitting and signing out with unsaved marks ask
  Save / Discard / Cancel (`LeaveQuestion`), before anything moves. What was to follow "Save" is dropped when the user
  does something else while the file is saved. Where the panel is taken away without a chance to ask (the engine
  moves to another chat), the edit is kept in `UnsavedEdits`, shown again when the file is opened, and never sent by
  itself.
- A tool's page keeps running near the visible part of its chat, while it asks something or a call of it runs, and
  among the few seen last (`McpAppKeeper`). One the user clicked or typed in is closed only when many more run.
- On a turned page (`/Rotate`), stamps, pictures, signatures and text are put upright as seen (`PageTurn`). Marks can
  be reached without the mouse: Tab, or the previous and next buttons, choose one; the arrows move it; Delete takes it
  off. VoiceOver lists them with the same actions.
- The uncaught errors of a drawn page are counted and can be sent with a request to fix it (`Sealed/PageProblems.swift`).
  The page only hands over text, which is bounded and shown to the user before it is sent; nothing sends it by itself.
- "Annotate" takes a picture of the part of a drawn page that is on screen, for marks and notes
  (`Artifacts/ImageMarks.swift`); the picture is attached to the message and the notes join the typed text.
- Try Again makes branches. A server that counts an artifact's versions on each branch says so in its contract
  (the export takes `messageId`; asked only for a chat that needs it, from revision 5). There a save names the last
  message shown, an export and a shared link name the message the version is counted from, and a hand edit with a
  `branchId` counts only on branches holding that message. An older server counts over all branches: what another
  branch holds too (`ChatItems.numbersMatch`) has no export by version number there and no Edit, and the panel says
  the text can be copied.
- A page from the assistant may load script libraries from the same three public sites as in the web interface
  (`SealedPolicy.scriptHosts`), because models write pages that expect them. Pictures, fonts, frames, forms and
  requests stay closed.
- A page from the assistant is not opened when this macOS lacks a layer of the sealed view. It shows
  progress until it has loaded, and says so if it can't.
- No App Sandbox: a later version starts galopin, whose agents and connectors work on the user's files,
  and a program started from a sandboxed app is sandboxed too. The Hardened Runtime is on.
- Maths is drawn natively (`Screen/MathNodes.swift`): the LaTeX that answers commonly hold. A formula with
  anything else shows as its source.
- While the model works, the mountain ridge of the web interface stands under the reply
  (`Screen/WorkingRidge.swift` has the art, its timing and where it stands). With Reduce Motion it is still.
- Dictation records on the Mac and the server writes it down; the recording is removed afterwards.

## A long chat
It opens on its newest messages, what fills the view (`Screen/TranscriptWindow.swift`), in a stack that is not
lazy: a lazy one only estimates heights. Older messages are laid out a step at a time, about one message, because
laying out is what holds the main thread: up to some hundred milliseconds a message on a slow Mac. The steps run
ahead of need (`Screen/EarlierMessages.swift`): while the view is still, until 4 screens are ready above it; under
a moving hand only when fewer than 2.5 are left; while a reply is written, or in the first 1.5 s of a chat, only
when the user is within a screen of the top. Where rows are lazy (more than 200 listed) nothing is laid out ahead
either. For 0.4 s after a click or a key no step is laid out. Nothing is laid out further than that ahead of where
the user has been, since every view laid out makes every turn of a scroll dearer. A chat's older pages are read from the
server as early; a session, whose page is laid out all at once, asks as late as before.

A step keeps the view where it is by its distance from the end of the content (`PlaceFromEnd`), applied in the
same turn that lays the messages out, so it also works under a moving hand and its momentum, and a view at the
end stays there. The place is dropped once the step's height has come and the user clicks or types, or a reply
starts, or anything but older messages arrives, so that an opened fold or new text is not taken for them; older
messages are likewise not new text to follow (`Screen/TranscriptStamp.swift`). Where rows are lazy, while a
reply grows below, or on the way to a message, the view is put back by the message that was first instead, and
a step is about 4,000 characters, so that there are fewer of them.

Scrolling what is laid out costs by the number of AppKit views: each turn walks them for tracking areas, cursor
rectangles and hit testing. So a code block, table or formula gets a scroll view of its own only when it is wider
than the room (`SidewaysScroll`, which compares the two). Not with `ViewThatFits`: the content it shows does not
follow when its texts become selectable.

A selectable text is such a view too, so a transcript's text is selectable only where the user is about to
select. A message is divided into parts (`.selectablePart()`): each of its cards, every few blocks of a text
(`PointedSelection.parts`), eight items of a list, a table, or each cell of one with more than 40. The texts in a part (`.selectableWhenPointed()`) are selectable while the
pointer rests on it, and in the part pressed last, which keeps its selection until another is pressed (a press
on none, or in another window such as a sheet or popover, changes nothing). The size of a part is a balance,
measured on a heavy chat: following the pointer over each single text costs a scroll about as much as having all
of them selectable, and turning a whole long message takes up to a second. A scroll turns nothing until the
pointer moves or a button goes down. A press on a text that is not selectable yet makes it so before the press
is dispatched, so that the first drag selects; should SwiftUI not have built it by then, the change is taken back
and made after the button is up, so that a link still opens. A selection can't cross texts in SwiftUI, so nothing
is lost by it. The walk's step "selecting text" checks this with a real window. With VoiceOver on, and outside
transcripts, texts are selectable all the time. In a debug build, `CEREA_ALWAYS_SELECTABLE` in the environment
(`SelectableWhenPointed.alwaysSelectable`) brings that back everywhere, to measure against.

Opening a chat that is kept in memory shows it in one commit. One that is not there yet shows an empty pane
with the message box for 150 ms, and only then says that it is loading, the box still there
(`Screen/ChatOpening.swift`): what comes within that moment does not flash. No other chat's messages are ever
under the new title, and the model picker takes the chat's model from the list until the conversation is read;
until then it can't be used and nothing is sent. A picture the model made has its own shape from the moment its
thumbnail arrives.

## The formatted editor

The page is built from `Editor/` into `Mac/Resources/Editor`, which is committed, so building the app needs no Node.
`Editor/web/` holds Cerea's editor files unchanged, at the commit in `Editor/web/CEREA_COMMIT`, and
`Editor/package.json` pins Cerea's versions. Where the app needs something else, `Editor/build.mjs` changes the text
while building and stops when the file no longer has it: the editor's own "Markdown updated" is listened to only
when asked for, the drawn cursor is off, all pictures of a paste are handed to the app before the first is
waited for, and the page's script can ask whether an input method's word is open. Where a picture goes is Cerea's
own (`Editor/web/picturePlace.ts`): where it was pasted or dropped, whatever is selected by the time it arrives;
text selected at the paste stays until then and makes way only when the picture arrives. After a change run `scripts/build-editor.sh` (`--from <cerea checkout>`
copies the web's files again) and `npm test` in `Editor/`, which tries the built page in Chromium under the app's
policy and guard scripts: untouched documents come back byte for byte, an edit changes its block only, no request
leaves, what a field still holds or an answer that comes late arrives, and a long document of lists and tables opens
and answers within the app's waits, and typing at the longest size stays comfortable (`-- --pictures <folder>` writes light and dark pictures). `LICENSES.txt` in the
page's folder lists the packages; the build stops at a licence that is not an open-source one, or has no text.

- The page is served from the app's own scheme with `SealedPolicy.editorPolicy`: no network, no inline or evaluated
  script, an opaque origin. It is served its own files and the document's pictures (`EditorPage.asset`), which the app
  fetches with the signed-in client. HTML written in a document is shown as text.
- The app gives the page the document as a call's argument, never as script. The page answers with typed, bounded
  messages (`EditorPage.Message`): text changed, a picture added, a link to ask about, a copied code block, a
  document that could not be shown, an error. What it says of its text is numbered, and an older one is ignored.
- `DocumentEditor.text` stays the truth; `EditorSession` (CereaCore) is what goes between it and a view's page, and
  its tests use a page that stands in for the real one. The page sends changes a quarter of a second after the last key (at most a
  second apart, and less often when writing the text was slow); Save, Done, leaving, locking and quitting first ask
  it for what it holds (`DocumentEditor.collect`), which also takes a caption or a formula still being typed. After
  3 s without an answer the edit counts as unsaved (`holding`) and says so; the view stays formatted until the words
  arrive, or the user chooses "Go On Without Them". Words that can't arrive any more (the page ended, the text was
  replaced or typed in the Markdown meanwhile) are said to be missing; when that happens under a save, Done, closing
  the panel or quitting, the save reports failure once, so that it is read before the editor goes. A document nothing was done to stays exactly
  as it was.
- A picture that arrives when its view has gone, or while the document is locked, waits and is put at the end of the
  text, or where the Markdown view's cursor is. One the page did not clearly answer for is added only if the text
  does not show it.
- No picture is put into an input method's word. The page gives the editor its reference once the word is done;
  after 2 s, or when the document is locked or replaced meanwhile, it tells the editor to leave the picture, and the
  app places it.
- Mermaid blocks are drawn as the document opens, by the library inside the page; nothing is fetched.
- Pictures at addresses outside the chat are not loaded; a box says so. Cmd-click on a link, or its address in the
  link's card, asks before opening. Cmd-F finds in the document.
- The page is loaded ahead while a document with an Edit button is on screen, and shown once the text is in it.
- The Markdown is edited instead, with a line saying why, where this macOS can't seal a page, where the editor
  doesn't start within 10 s or stops, and for a document over 100 KB, where typing would not be comfortable: with lists and tables a key takes about 100 ms
  there, in running text far less. That view also
  has Preview.

## The rail of a long chat
From three messages of the user on, a thin rail at the right edge has a mark for each (`Screen/MessageRail.swift`,
`Views/Chat/MessageRailView.swift`). Pointing at a mark shows the message and the start of the answer, a click goes
there, and the turn being read is marked. With macOS's keyboard navigation on, Tab reaches it as it
reaches buttons (arrows, Home, End, Return, Escape), and the mark the keyboard is on is drawn in colour, without a ring
around the rail. VoiceOver
reads each mark as "Go to: …". As in the web interface it covers messages not listed yet: their pages are read
for the rail (`Live/Rail.swift`, at most 3,000 messages) and listed when the user jumps to one. The reading starts a
little after the chat opens, pauses between pages and stops while the app is inactive; a chat that is left keeps only
its marks, and its earlier messages are read again when it is opened. Sessions have none.

## Messages sent while a reply runs
On a server of API revision 4 or newer (after Cerea 0.99.0) a message sent while a chat replies waits on the
server (`Live/Waiting.swift`), shows above the box and can be edited or cancelled. It comes back to the box when
the reply is stopped or fails; "Stop and send" ends the reply first. A request with no answer is repeated with
the same id, so a message is stored once. On an older server nothing can be sent while a reply runs.

From Cerea 0.103.0 sending a message moves working helpers to the background, so "Continue in Background" shows only
on older servers. The API doesn't say this, so the app goes by the server's version (`PageContext.sendingMovesHelpers`).

## Agent sessions
The screens draw `AgentsState` (Core/Sources/CereaCore/Agents) and call `AgentsActions`. `LiveDriver.showAgents`
is the one place they are filled: `Mac/Live/AgentsMapping.swift` turns a session's messages into the chats' view
state, so the same transcript, cards and composer draw both. `LiveDriver.startAgents` makes the engine and sets
`store.agentsActions` and `store.actions.signInAgain`.
- The sidebar follows the web's: All Chats, Tools and Resources, then "Projects" and "Computers", which are pages
  and open in place with the arrow at their end (closed at first; what is open is kept), then one list by date of
  the chats and the sessions the user started (30 days after their last activity).
- Back and Forward (toolbar, ⌘[ and ⌘]) go through the chats, sessions and pages the window showed
  (`Mac/State/Visits.swift`, `Core/Sources/CereaCore/Screen/VisitHistory.swift`).
- A session takes the window; its Changes, or a session followed beside a chat, take a panel on the right (`SidePanel`), which covers the pane where there is no room for both.
- A chat's session card names the session and not its computer: it offers "Follow Here" and "Open Session"
  when the listed sessions name exactly one that fits.
- A sub-agent's card opens the session with the card's id on the same computer.
- Agent sessions that are absent (`hidden`) show nothing anywhere.

The "Computers" page (API revision 2 and newer; its sidebar row is also a branch) lists the
computers waiting for approval, the sessions that wait for the user on any online computer, and then each
computer: whether it is online or when it was last seen, its folders with their git branch, and under each the
5 latest sessions ("Show All" opens the folder). Online computers come first and offline ones last
(`Core/Sources/CereaCore/Agents/ComputersOverview.swift`). Computers for connectors only, and browsers, are
listed as "Connectors only": they come in the same `GET /computers` answer. A folder has "New Session", and a
computer without folders "Add Folder…". With no computer yet it says what agents are and offers to pair one or
connect this Mac. "Pair a Computer" writes the install command of the web interface,
with its options (`Code/Enrollment.swift`); the new computer is approved on the web. The Docker way is only on the
web. From revision 3, a computer with the browser connector also gets the browser extension's download and the
steps to install it.

A computer whose galopin is older than the server asks for says so under its name (`Code/GalopinUpgrade.swift`,
`Views/Code/GalopinUpgradeViews.swift`). Where the server can do it, the sheet upgrades it and follows the upgrade
(the computers are read every few seconds while one runs, also after a read that failed, and once after a request
whose answer was lost); else it shows what to do on that computer. The galopin
inside this app is told apart by the computer's `machineId` and only says that it comes with the app.

A computer's menu has "Delegate Profiles…" (API revision 2 or newer): a name and a model each and a default, read
from the computer and saved as a whole (`Code/DelegateProfiles.swift`). The set is read again before saving: where
it changed on the computer since it was loaded, the sheet says so and saving again replaces it. After a save with no
clear answer it counts as saved only when the computer has what was sent. Where the computer is offline, its galopin
too old or it was enrolled without agent tools, the sheet says so.

## This computer
Settings, "This Computer" connects the Mac so that chats can use its shared folders and connectors, and can
switch coding agents on for it (docs/this-computer.md). The screen
draws `ComputerState` (Core/Sources/CereaCore/Computer) and calls `ComputerActions`; the app adds `ComputerHost`
(`Mac/Live/ComputerHost.swift`: shutdown, sleep, wake, network). The engine is made in `LiveDriver.startComputer`.
- Closing the window keeps the app and the connection running. Quitting waits up to 10 seconds for them to stop.
- The menu bar item shows the state, starts and stops, and opens the screen.
- "Start Cerea when you log in" (General, off by default) uses `SMAppService`. Started that way the app opens no
  window: a main window that appears is closed until the user asks for it (Dock, menus, a notification) or 10
  seconds have passed. Only a real Mac can show that this works: the launch is told apart by its Apple event.
- The words on screen never name galopin; the log shows what it wrote.

## End to end
On the Mac runner, the `e2e` job builds the app and the server: Cerea at the commit named in `scripts/cerea-pin`.
It starts that server with its stand-ins
(`scripts/real-server/run.mjs`) and runs the debug app with `--e2e` (see `Mac/Live/EndToEnd.swift`), which
walks through it and pictures its window (artifact `e2e`): sign-in, streaming, failures, a question, an
artifact, offline, edit, try again, versions, rename, projects, search, an attached file, delete, tool
approvals, then relaunches that must start signed in on the same chat (two check where the keyboard goes,
with macOS keyboard navigation on and off), and one against a
self-signed HTTPS proxy (asked, trusted, a streaming reply, then the certificate is swapped and refused).
Between these, `--real-data` signs in afresh and opens chats like a person's, which `real-data.mjs` writes into
the database (pictures 90 to 98): a question whose time is over (nobody is counted as needing you), a Word,
an Excel and a PowerPoint file made by a tool (the server's PDF, from the stand-in converter `gotenberg.mjs`
that `CEREA_GOTENBERG` starts; the simplified preview when it fails), a deck whose older versions are deleted,
and a long chat with another answer in it. SwiftUI's words are read from the pictures with Vision.
Last, `--this-computer` signs in afresh and connects the Mac with the galopin inside the app (Settings,
This Computer): a folder shared read only, read from a chat through its approval card, a write to it refused,
stop and start, disconnect, and a quit while connected, after which no galopin may be left. The stand-in model
answers with what the tool returned (`run.mjs`, `echo`).
A second run of the server, with `run.mjs --agent` (below), walks through the agent screens (`--agents`,
pictures 80 to 89): Computers in the sidebar, a session started from the new-session sheet, an approval, the
changes, a queued message that is withdrawn, Stop, a chat and back, rename and delete. Its galopin is the one
built for the app, its opencode the release the server pins.
The `package` job uploads `Cerea-arm64.zip` and `Cerea-x86_64.zip`, signed ad hoc: after unzipping,
macOS asks to allow it in System Settings, Privacy & Security, the first time. Release builds have no
test hooks: `--pictures`, `--e2e` and the sample data are in debug builds only.

## A computer with a coding agent
`run.mjs --agent` also gives the signed-in test user a paired, confirmed computer running coding agents:
a real galopin and a real opencode (the version the Cerea checkout pins). Only sign-in and the model are
stand-ins. It takes a few seconds more than a run without it. In a built Cerea checkout:

    cp /path/to/cerea-app/scripts/real-server/*.mjs .
    CEREA_RUN="node agent-check.mjs" node --experimental-strip-types --no-warnings run.mjs --agent /path/to/cerea-app

- **What is there.** `agent.mjs` enrols galopin through `/galopin/enroll.json` and the stand-in browser,
  confirms it with `POST /api/v3/computers/confirm` as the web session, and opens a folder: a git
  repository holding `README.md` and `greet.py`. The program under test gets `CEREA_AGENT_COMPUTER`,
  `CEREA_AGENT_WORKSPACE`, `CEREA_AGENT_FOLDER` and `CEREA_AGENT_ENGINE` besides the usual variables.
- **Programs.** opencode is downloaded from its GitHub release, checked against the checkout's
  `src/lib/opencodeVersion.ts` and kept in `$CEREA_DEPS_CACHE` (by default `$TMPDIR/cerea-deps`);
  `CEREA_OPENCODE_BIN` names another. galopin is built from the checkout's `agent/` (needs Go; `GO`
  names it), unless `CEREA_GALOPIN_BIN` names one.
- **The model.** galopin is told to send its agent's calls to `/agent` on the stand-in
  (`CODE_GATEWAY_ORIGIN`), so they are apart from chats'. On the control address, `agentScenario
  {scenario}` sets what the agent is answered (a script of Cerea's `tests/mock-openai.ts`; tool calls are
  made once), `agentRequests` lists the agent's calls with the tools offered, and `agent` says what was
  set up. Chats keep `scenario`.
- **Scripts that work** with opencode 2.5.1: `edit` `{path, oldString, newString}` and `shell`
  `{command}` ask first in a session in mode `build` (a new session's mode is `plan` unless one is given);
  `subagent` `{agent: "general", description, prompt}` runs a sub-agent, scripted with `routes`; a long
  reply is `content` with `chunkDelayMs`. In the stream the tools are called `edit`, `bash` and `task`.
- **The connector.** An agent computer also offers chats its folders (`cerea-files`). The harness switches
  that off, so that `ComputerRealTests` still finds one `cerea-files`.
- **Ended** with the run, its temporary folder too. opencode runs in a process group of its own, so what
  is left is found by that folder's name in `ps`.

`AgentsRealTests` drives `ChatEngine` and `AgentsEngine` through the same steps as the app, on Linux too. It
is skipped unless `CEREA_AGENT_COMPUTER` is set:

    CEREA_RUN="swift test --package-path /path/to/cerea-app/Core --filter AgentsRealTests" \
      node --experimental-strip-types --no-warnings run.mjs --agent /path/to/cerea-app

`agent-check.mjs` signs in as an app and uses only `/api/v3`: computers, folders, a session, messages,
the event stream, approvals, changes, a resume with `Last-Event-ID`, stop, a sub-agent and delete. With
`RECORD=$PWD/../cerea-app/Core/Tests/CereaCoreTests/Fixtures/agents` it writes each step's stream and the
approval cards and changes there, with the temporary folder as `/work`; `AgentStreamFixtureTests` checks
them. What the recordings show that a reader of the stream must take into account:
- `state: done` can come before the last `partEnd`.
- A resume in the middle of a turn continues it; after a turn nobody followed, it starts with `reset`.
- An approval can arrive `closed` without having been `open`, and without a `messageId`.
- A stopped turn ends with `state: done`, like a finished one.
- A sub-agent runs in the background: the session replies again when it ends.

Run on Linux only; macOS is not yet tried.

## Look
Cerea's own design language on native controls: tokens in Cerea's src/styles/tokens.css and docs/dev/design-tokens.md
(light and dark). The backgrounds of a chat include a drifting starfield (`Screen/Starfield.swift`, still with
Reduce Motion; resizing the window shows more or less of the same sky), and the sidebar can be translucent, contrast or flat. Blue is for actions, never for "selected". Native where macOS has an answer: NavigationSplitView with
a real sidebar material, toolbar, Settings scene, menus, context menus, sheets, popovers, focus rings, SF Symbols.
UI text: short, user-side, says "users" not "people", no marketing.

## The screens (Mac/)
- `Mac/State`: `MacStore` (observable) holds the view state; `MacActions` holds the closures. An adapter fills both.
- `Mac/Samples`: sample data with the hard cases, and `SampleDriver`, which answers the actions.
- `Mac/Views`: the screens. The whole transcript is behind `TranscriptView`, so a renderer on one `NSTextView`
  can replace it after measurements on a real Mac. Text is selectable within a block, not across blocks.
- Pure decisions live in `Core/Sources/CereaCore/Screen` with tests: day headings, stick to bottom,
  drafts, reading direction, syntax colouring, list and quote grouping.
- Strings go through `L("…")`; `scripts/strings.py` keeps `Mac/Localizable.xcstrings` in step (CI checks it).
- The pages besides a chat (All Chats, Projects, a project) are in `Mac/Pages`, over models in
  `Core/Sources/CereaCore/Pages`. ⌘K is `Mac/Views/CommandPalette.swift`. Shared pieces: `SearchChooser` (a
  searchable choice), `AddFiles` with `FileAdder` (files with progress), `ShareWith` (users and groups),
  `SaveBar` (Save and Discard).
- Tools (`Mac/Pages/Tools`): document extraction, transcription and speech, each shown as the server has it set
  up. Extraction takes files only, not addresses, and a transcript is plain text: the API has no more.
- Schedules (`Mac/Pages/Schedules`): for chats and agent sessions, also reached from a chat's and a session's
  menu, ⌘K and a chat's background work. Scheduled chats need access that is given and stopped on the web.
- The Mac's notifications of scheduled runs and background tasks come from the event stream, so they arrive
  only while the app runs. Which to show is chosen in Settings and is off at first.

## Links into the app
`cerea://<server's host and path>/…` is the web address with that scheme (`AppLink` in Core): `/conversation/<id>`
(`?artifact=` opens it, `?leafId=` shows the branch that holds that message), `/?prompt=` or `?q=` (a new chat with
the text in the box; unlike the web, `q` is not sent), `?model=` (that model for the new chat; an open chat is never
changed), `/models/<id>` (a new chat with that model, with `?prompt=` or `?q=` as above), `/projects/<id>`,
`/resources?tab=models|memory|kb|skills|mcp|agents` with `&id=` for one model, knowledge base or skill and
`&custom=` for one of the user's own models, and `/code?device=&agent=`. A tab the user doesn't have shows the
models, as in the web interface. A link for another server is refused. It only opens, fills in or picks the model:
it never sends or starts anything. A link's model is for the chat it starts and, unlike on the web, is not saved as
the user's choice; one the user does not have is said. A `leafId` link to the chat shown asks about a changed file
first, and a message that is not found is said. "Copy Link" in the menus gives the `https` address.
## Pictures
`Cerea --pictures <folder>` writes every screen and state as PNG (light, dark, 1280x800 and minimum size, more
contrast, larger text) and quits. They are what the window server shows of the app's own windows (no permission
needed), at the screen's scale: the Mac job adds a 2x virtual display (`scripts/retina-display.m`) and uploads them
as the `mac-pictures` artifact. The app's own drawing (`cacheDisplay`) is not used: on macOS 26 it loses the glass
sidebar. Menus and context menus are not pictured; "more contrast" shows the app's colours, not the system controls'.
The CI Mac's icon service sometimes stops answering, which hangs any alert: Settings is pictured before the delete
question, and a run that sticks there still passes, without `29-delete`.
Setting the app's icon first does not prevent it. A walk whose main thread stops for 20 s says
`FROZEN` and leaves `frozen-*-spindump.txt` in the `e2e` artifact, and the job shows a warning.


## Rules worth keeping
- What an approval shows is plain text through `PlainText.visible`: no Markdown, nothing cut.
- The transcript stops following only on a user's scroll (`StickToBottom`); content that grows while no
  reply is written, such as an opened fold, stays put.
- The message field takes the keyboard at launch, after sign-in and for New Chat and other commands, never
  from the search, a rename or a chat chosen in the sidebar. With macOS "Keyboard navigation" on the window
  gives the keyboard to a button on its own, so until the first key or click whatever has it doesn't count
  (`ComposerKeyboard`).
- What is typed, chosen or unfolded lives in `MacStore`, not in rows of a lazy list.
- What is built for a finished message is kept (`TranscriptCache`): only what changes is built again.
