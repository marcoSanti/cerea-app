# Agent sessions: the engine

The coding agents on the user's computers, over `/api/v3`. Screens see only
`Core/Sources/CereaCore/Agents/AgentsState.swift`: `AgentsState` in, `AgentsActions` out.

## Attaching it

```swift
let agents = AgentsEngine(environment: AgentsEnvironment(notify: { … }))
agents.onChange = { … agents.state … }
chat.agents = agents   // the ChatEngine says who is signed in, and of the feed
```

"Sign in again" calls `ChatEngine.signInForAgents()`.

## Parts

| File | What |
| --- | --- |
| `API/AgentEndpoints.swift`, `API/Models/AgentRecords.swift` | the calls and what they answer |
| `Agents/TimelineFold.swift` | a session's stream events to its transcript; pure |
| `Agents/AgentFollower.swift` | the connections behind one session |
| `Agents/AgentsSpace.swift` | computers, lists, chat links, feed, asks, notifications |
| `Agents/AgentsSession.swift` | the sessions on screen and their transcript |
| `Agents/AgentsDoing.swift` | sending, approvals, settings, changes, new sessions |
| `Agents/LineDiff.swift` | the changed lines of a file |

Everything read with one sign-in is in one `AgentsSpace`, dropped whole with it.

## For the screens

- `sessions` has every top session, newest first. A row with a `chatID` belongs to that chat.
  How old a row may be is the screen's to decide.
- A message that was not sent ends in a `.notSent` block; `AgentsEngine.retry(_:of:)` sends it
  again with the same id, and `withdraw` forgets it. Nothing is sent twice by itself.
- A message needs words: the server takes none of files alone.
- A slash command that comes from the folder's repository, runs shell lines or reads files is held
  until the user allows it: `AgentSession.commandToConfirm` has the lines and files as the computer
  lists them, then `confirmCommand` or `cancelCommand` (which gives the typed text back). galopin
  cuts a shell line to 200 bytes and lists at most ten; at either limit (`mayBeShortened`) the sheet
  says that what is shown may have been shortened. The `templateHash` allowed
  is kept by computer and command name in `AgentsEnvironment.preferences`, with no end, as the web
  does; a command that changed is asked about again. The command list is read again after each run.
- A prompt never runs under looser permissions than the last choice, unless the user sends it
  knowing that. A new session's permissions are set before its first message. A message written
  while permissions are being set, or after one held for them, waits for them too; a later choice
  replaces the one a message waits for, also one whose arrival is not known. It is looked at again
  just before the post. Requests for permissions go one after another; only the answer to the last
  says where the session stands. A refused one puts back what the computer last took.
- A looser choice that was not taken is dropped: what waited for it goes under what the screen shows.
  When an answer does not come, the computer may have either (`PermissionRequests.floor`). Until a
  request succeeds or a read shows something else than before (the last of several, if more got no
  answer), each message first sets the stricter of the last choice and what was there.
- If they are not taken, the message is kept as not sent (`LiveProblem.permissionsNotSet`); Try
  Again sets them first. If the sign-in lapses meanwhile, it is kept as not sent too.
- A computer with no permissions setting (an old galopin: `not_supported_by_computer`, and the
  session names no `permissions`) can never take them. What waits is held once
  (`LiveProblem.noPermissionsSetting`); Try Again sends anyway, and later messages of that session
  are not held. Once the session names its `permissions` (galopin was updated), Try Again asks for
  them first. A computer that names no permissions is asked for them only when Plan or Ask was
  chosen.
- `plan` is the mode a new session starts with under Plan, `build` under the others, else the
  computer's first.
- When the sign-in ends, what was not sent goes back to the drafts, by `AgentRef.draftKey`.
- A change of network or sleep gives up the reads under way. A stream that was refused is tried
  again when the computers are read, which also ends "Sign in again" after a full sign-in.
- The Mac keeps the sessions on screen and the Changes apart from the lists (`MacStore.agentSession`,
  `openHead`), so that the sidebar and the menu bar do not follow every word.
- A `LiveSubAgent`'s id is the sub-agent's session: open it on the same computer.
- An ask's `facts` end with what "always" would let through, one entry a line.
- `LiveNotification.agent` names the session a click goes to. A session a chat started tells
  only of its asks: its end is that chat's reply.

A watched session's `AgentChatSession` also says whether it is `finished`: idle, with no question open and no
sub-agent running or waiting. "In This Chat" folds those away. An offline computer keeps the answer of what was
read last; one never read says nothing, and neither does a state the app does not know.

## Chats own the sessions they start

From revision 6 of the API, for users with coding agents (`CereaClient.ownedSessionsRevision`).
Older servers are asked nothing and are sent no `agents` parameter.

- Every delete of chats (one, several, a project with its chats, all) is one sheet
  (`Mac/Views/DeleteSheet.swift`) over `StartedSessionsQuestion`
  (`Pages/StartedSessions.swift`): the sessions that go, and one tick that keeps them all. Delete
  waits for the check, at most 12 seconds. A check that fails starts with the tick on, so nothing
  is deleted that was not shown unless the user takes it off.
- The sessions leave the lists while the delete runs and come back when it fails. The server does
  the deleting, also later for a computer that is offline.
- A session of an archived chat (`AgentRow.putAway`) is left out of the lists unless it works or
  needs the user. A session with no entry takes that of the session that started it or that it
  works for, on the same computer; a session kept as its own ends that walk.
- "Keep as Its Own Session" in the session's menu takes it out of its chat
  (`AgentsActions.keepAsOwn`).
