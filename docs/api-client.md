# The API client (public API v3)

`Core/Sources/CereaCore/API`, on top of the app sign-in ([sign-in.md](sign-in.md)). It follows the
public API v3 on Cerea's main (`docs/api/openapi-v3.json`, `docs/dev/public-api*.md`), which is
still **preview**: shapes can change.

## How a screen uses it

```swift
let client = CereaClient(session: try SignInSession.shared(typed: address, store: store))

// Sidebar: a pager, refreshed when the feed says something changed.
let list = CursorPager<ConversationSummary> { try await client.conversations(cursor: $0) }
var rows = try await list.loadMore()

// The one feed, for the whole app.
for await update in FeedFollower(client: client).updates() {
    switch update.event {
    case .snapshot, .conversation: rows = try await list.refresh()
    default: break            // update.state: running replies, open approvals, tasks
    }
}

// A chat: pages newest first into a tree; show the path to a leaf.
var tree = MessageTree()
let page = try await client.messages(conversation: id)
tree.insert(page.items)                       // older pages: cursor: page.nextCursor
var leaf = tree.defaultLeaf()!                // as the web: down from the newest message
let shown = tree.path(to: leaf).messages
let (i, n) = tree.position(of: shown.last!.id)!          // "2 of 3"
if let other = tree.sibling(of: shown.last!.id, offset: -1) { leaf = tree.newestLeaf(under: other) }

// A reply still being written.
for await reply in ReplyFollower(client: client, conversationID: id, message: message).states() {
    // reply.parts, reply.updates (.tool, .elicitation, .turnState, …), reply.drafts, reply.phase
}
```

Cancel the task that reads a follower to stop it (when the view goes, or before the app sleeps).
Start a new one from the message as last read. A follower's states are whole, so a slow reader
skips the ones between; it sends at most about 30 a second, the first text and the end at once.
`drafts` is what is being written now (an artifact, a tool call): show it until the finished item
comes.

**Streams.** The server gives one sign-in 8 streams at once. The reply followers of one
`CereaClient` (and its copies) keep at most 7 open, so the feed always has a place; the others say
`reconnecting` and wait. A free place goes to the follower asked for last. An open stream is not
cut for a newer one: it gives way when its connection ends (the server ends one after 5 minutes) or
is lost.

- **Errors.** A refusal is an `APIError` (`code`, `detail`, `requestID`, `retryAfter`); sign-in and
  network failures are `SignInError`. `detail` is for the screen only: it is in no description.
  A follower retries by itself and gives up (`.failed`) only when trying again cannot help. A token
  file that cannot be read (`SignInError.storage`) is tried again, as a lost server is.
- **Waiting.** A follower, an upload and a send wait what the server asked (`Retry-After`, an hour
  at most) and never less than their own backoff, which starts over after progress (a reply, an
  upload) or a connection that lasted half a minute (the feed, a reply).
- **Half a surrogate pair** in what the server sends becomes U+FFFD; the text is kept.
- **Open values** are `Open<…>`: `.raw` is what came, `.known` is nil for a new one.
- **A list** drops an item it cannot read and keeps the others, approvals included.
- **After each feed snapshot**, read again what is on screen: there is no history.
- **Files.** `download(_:to:)` fetches in 1 MB ranges and goes on where it stopped, starting again
  when the `ETag` changed (it sends no `If-Range`, so a changed file never comes whole);
  `thumbnail(…, cache:)` with one `ByteCache` for the app; `upload(file:…, created:, progress:)`,
  keeping the id for `resuming:`. A finished upload can still be `processing`: ask `upload(id)`.
- **Approvals.** Show every field an `Approval` has and offer only its `actions`.
- **Logs.** The client writes none. Do not print models: they hold titles and messages.

## Sending

`APISender` posts a message with ids the client chose and, when the answer is lost (no answer, one
that can't be read, 502/503/504), posts the same bytes again: the server answers as the first time,
so nothing is there twice. A refusal (4xx) is not repeated. Retry and edit make a new branch; an edit
keeps the message's files (`files`).
`stopReply` and `wakeReply` are beside it. Nothing this app can run itself is declared, so no code
run is asked of it; `answer(codeRun:)` and uploads with the purpose `code_output` are there for when
it is.

## The app on top of it

`Live/ChatEngine` owns the sign-in, client, feed, open chat, followers and sends, and gives the
screens a `LiveState` of plain values. It is platform-free and tested on Linux and macOS, against the fake
server and (`LiveRealTests`) a real one. `Mac/Live` maps it to the screens and does what needs the
system.

## What is missing

- Live dictation (not built in the server), project creation, sharing, knowledge bases, schedules,
  agents, terminals, editing files, creating custom models, deleting all conversations: no screen
  needs them yet, or the API has none. `dictated` and `location` on a send.
- Persistence: nothing is cached on disk.
- On iOS, suspending the app cuts the streams: the followers reconnect when it wakes, after at
  most 45 seconds of silence. Cancelling on background and starting again is quicker.

## Tests

`swift test --package-path Core` runs the client against a fake server over real connections, with
time moved by the tests, and decodes an example of every response of the contract
(`scripts/gen-api-fixtures.py path/to/openapi-v3.json` remakes the fixtures).

Against a real Cerea: build a checkout of it (`npm ci && npm run build`), copy
`scripts/real-server/*.mjs` to its root and run there (add `LiveRealTests` at the end for the engine)
`node --experimental-strip-types --no-warnings run.mjs /path/to/cerea-app`. It uses that checkout's
e2e stand-ins (database, model, sign-in provider), seeds chats through the web's routes and runs
`APIRealTests`. `CHROMIUM` and `SWIFT` say where those are.
`ComputerRealTests` instead, with `CEREA_GALOPIN_BIN` naming a galopin built from that checkout, takes the
steps of the app's `--this-computer` run through `ComputerEngine`. Run one of the three at a time.

These tests run on Linux and macOS. Not covered by them: behaviour over sleep and network changes,
HTTP/2 and a proxy that buffers events.

`run.mjs /path/to/cerea-app --parity` runs `ParityRealTests` instead: the app's own engine and page
models through files the assistant makes, artifacts, projects, knowledge, memory, skills, assistants,
connectors, settings, shared links, the chat list, schedules and tools; with `--agent` too, coding
sessions, files, git and a terminal. `CEREA_DOCUMENTS_PYTHON` names a Python with the checkout's
`documents/` package (without it a stand-in answers, whose files are not real Office files). Signing in
with an address without `/chat` is tried when the checkout also holds `build-chat/`, a build made with
`APP_BASE=/chat`. Projects and knowledge bases go only so far: the harness has no Postgres.
