# This computer

`Core/Sources/CereaCore/Computer`. `ComputerEngine` shares folders and runs connectors of this
computer in chats, and runs coding agents on it, with the galopin built into the app. `ComputerState.swift` is what the screens
show and may ask. macOS and Linux only.

## In the app

```swift
let computer = ComputerEngine(environment: ComputerEnvironment(
    bundledGalopin: …, bundledNode: …,          // the Node tree has `.node-sha256`
    supportDirectory: …, homeDirectory: NSHomeDirectory(),
    processEnvironment: ProcessInfo.processInfo.environment, isMac: true,
    openBrowser: { NSWorkspace.shared.open($0) }))
computer.onChange = { … computer.state … }
chat.computer = computer                        // who is signed in, and the feed's news
```

- "Sign in again" (`problem == .signInAgain`): `chat.signInForComputer()`.
- Before sleep `suspend()`, after it `resume()`, another network `networkChanged()`.
- On quit `shutdownInBackground()`: it stops galopin; the app waits at most 10 seconds for it.

## How it works

- Connecting runs `galopin enroll --connectors-only --loopback`, with `--issuer` and `--client-id`
  from the server's enroll.json so that galopin asks nothing; the browser is opened only on the
  server's identity provider. No coding agents until they are switched on, and no browser use. A sign-in cancelled, or an app
  quit, just as it finishes leaves no pairing: the credentials saved are set aside.
- Before galopin is started, the sign-in provider's userinfo is asked with the new access token
  (`SignedInAccount.swift`): an email that differs from the account's sets the credentials aside, and
  a switch is undone. The credentials hold no identity, so where either address is unknown this
  says nothing and the server's listing decides, as before.
- The computer is found on the server by its machine id, which is never logged or shown.
- A new pairing counts once the server lists its computer for the account signed in to the app (the
  browser may be signed in as someone else). Until then no folder is added or given write access,
  and the screen is busy, except for Stop and Disconnect. When the server answers without it for 60
  seconds while galopin runs, galopin is stopped, the credentials are set aside and the problem is
  "doesn't list this Mac". An unreachable server does not count.
- A pairing of this account and server found in the app's own directories without a record is
  used (and checked the same way), not made again. A pairing for an older sign-in provider is set
  aside when connecting.
- A pairing made by the command line or the Electron app for the same server is reported only when
  the server lists its computer for this account (not while the server can't be asked), and used
  only after "take over", where it is. A taken-over pairing that three answers, at least 60 seconds
  apart, do not list is let go and left where it is; an answer that lists it starts the count again.
- A taken-over pairing whose coding agents use goose or Vibe needs this app's own copy. It is
  installed first, while the other app's galopin keeps running, and only then is that one stopped.
  A failed or cancelled install, a sign-out or a quit leaves everything as it was: no record, the
  offer still shown. An install that ends without the copy says so. One that uses opencode, while
  opencode isn't found on this Mac, is warned about before "Use It", which stays possible.
- Beside "Use It", "Connect This Mac on Its Own" makes an ordinary connectors-only pairing in the
  app's folder and leaves the other one alone. The server then lists this Mac twice (see below).
- Another galopin that holds the pairing is ended only with the user's yes: the process named by the
  pairing's lock file, still the same `galopin run` of this user at the signal. This app's own
  galopin, left running by an earlier launch, is ended without asking, at launch for every recorded
  pairing, whoever is signed in. Only an orphan: on a Mac its parent is
  launchd (on Linux, not a process running this app). A second copy's galopin is left running.
- When the other app starts its connection again after "take over" stopped it, the screen says so.
- galopin runs while the account that connected is signed in, unless switched off.
- A computer removed or revoked on the server (galopin exits 78, or its `revoked` marker names the
  machine id) is not connected any more: galopin is not restarted, the credentials and the marker
  are set aside, and connecting pairs anew. The shared folders (with their write access) and
  connectors stay for the same account; shared folders stay off in chats until the user turns them
  on.
- Connecting with shared folders already there (after a removal) holds `files.json` in
  `before-switch/` until the server lists the new pairing for this account and it is online, so
  another account signed in in the browser never sees them; a connection that fails, is cancelled
  or is given up gets them back. `mcp.json` stays: galopin starts its connectors only when a chat
  opens one.
- The first folder added turns shared folders on in chats (`PATCH /connectors`, a recent sign-in).
  After the user used that switch, adding folders leaves it alone. Only a refusal of the server ends
  the attempt; offline or a server error, it is made again at the next look. When it needs a recent
  sign-in, it is made again only after that sign-in, or when the user uses the switch or adds a
  folder.
- Adding a folder read-only also takes write access away from one already shared.
- Disconnecting removes the computer on the server, then renames the app's own pairing directory to
  `<directory>.unpaired-<ms>`, with its shared folders and connectors (`mcp.json` stays in it). Of
  another app's directory only `credentials.json` is renamed. Nothing is deleted.
- Without `API_REVISION` 2 or the right to connectors on computers: `notAllowed`.

## One Mac, one entry

`ComputerEngine+Entry.swift`, `+Twice.swift`. `galopin enroll` in Terminal, on a Mac where this app
has a pairing, works on the app's pairing and adds coding agents to it. It asks to stop the app's
galopin, holds the lock while the user signs in, and leaves the same machine id.

- While another galopin holds the pairing and the user hasn't stopped the connection, the lock is
  looked at every 3 seconds, and the connection is started when it is free. A start that is refused
  although the lock looked free waits longer each time, at most 48 seconds. Stop, Disconnect,
  sign-out and quit end it.
- The record keeps a hash of what names the pairing (server, sign-in provider, client, mode, engine,
  machine id), never its tokens. Before a start of the app's own pairing, and before galopin's own
  restart, it is compared. Renewed tokens leave it the same, and nothing is asked of anyone. When it
  differs, the pairing is read again, counts as new (no shared folder until the server lists it for
  this account; one it doesn't list is set aside), and a missing goose or Vibe is installed first,
  with its progress. A failed install leaves the connection failed: Install or Start tries again.
  Stop ends the install.
- The sign-in provider is asked whose a changed pairing is. An address can change there, so another
  email alone does not set it aside: the server's list decides. One the list doesn't have for this
  account either is set aside without being run. Otherwise it runs without shared folders, and counts
  only once the server shows it online.
- A server that can't be reached does not delay the start: the pairing runs without shared folders
  until the server answers.

## Listed twice

When the app is connected with its own pairing and this Mac has another for the same server, which
the server lists for this account under another machine id, the page says "This Mac is listed
twice". It is looked for once after connecting or launching, with the list just read.

- "Keep This App's Connection": after a confirmation, the other galopin is stopped, its computer is
  removed on the server, and its `credentials.json` is renamed as at Disconnect. A galopin that
  can't be stopped, or that starts again, means nothing is removed (the question about a background
  service is asked again where there is one). A removal that fails halfway can be pressed again, also
  when the server forgot the computer and its answer was lost: the next try finishes here. One the
  server stopped listing by itself is left as it is.
- "Use the Other One": as "take over", from a connected state: a missing engine is installed, the
  other galopin is stopped and this app runs that pairing. The app's own computer is removed on the
  server, and its directory set aside, only once the other one is online here (`replacing` in the
  record, so a later launch finishes it). Nothing of it is removed while another galopin holds its
  pairing. Disconnect removes it first, and waits for a removal already under way. Its shared folders
  and connectors are not moved.
- "Not Now" is remembered for that other computer and leaves a small link. "Connect This Mac on Its
  Own" counts as "Not Now".

## Coding agents

`ComputerEngine+Coding.swift`, `CodingFiles.swift`. Offered when `GET /me` has `features.agents`.

- Switching on makes the pairing again with agents (`galopin enroll`); the computer keeps its machine
  id. The options are those chosen on the screen: terminals and files on, saving files off, no folder
  until one is picked, and any folder only when the user says so.
- Switching on here is the confirmation. After the enrolment the app asks the server for a one-time code
  (`POST /computers/pairing-code`, only for this user, 15 minutes) and starts galopin with it in
  `GALOPIN_PAIR_CODE`. Only that first process gets it; it is in no argument, file or log.
- A computer that waits all the same has **Confirm This Mac**, which asks for a code and starts galopin
  again. When the server has no codes, or refuses one, it is confirmed in the browser as before.
  The state is read from `GET /computers`.
- Switching off makes a connectors-only pairing and keeps the same computer. Options are changed by
  switching off and on; only Vibe's own plan is also changed in place (below).
- Only the app's own pairing is switched: one taken over from another program is left as it is.
- While a pairing made again is not proven, no folder is added or given write access and it is not
  switched again. In both directions `files.json` is held in `before-switch/` until then, so the new
  pairing shares no folder that may reach another account.
- A change the server does not list for this account is undone (the browser was signed in as someone
  else). That account's computer stays on the server under the same machine id, so a second attempt
  with the browser still signed in there would need no confirmation. Before the next change the
  user says that the browser is signed in as the account used in the app. A new machine id is not
  used: the right account would get a second computer, without its connector switches.
- A pairing that can't be put back after an unfinished switch is not run, and no folder is added,
  until putting it back works (tried at the next look and by Start).
- Terminals off also refuses slash commands that run shell (`--no-command-shell`).
- Coding agents are not switched on while an engine is being installed.
- Before a switch the pairing is copied to `before-switch/`. A failure, a cancel, a quit or a crash
  puts it back, so connectors and shared folders are not lost.

## The user's own providers

These follow the galopin of Cerea 0.102.0 (Cerea PR 930). An older one lists a Vibe's Mistral models only
with `--allow-free-models` too, and refuses `--no-vibe-search`, so `scripts/bundle-deps.sh` stops on an
older `scripts/cerea-pin` unless `CEREA_PIN_OLD=1`.

- The folders agents may open can always be seen and edited from Cerea: the form has no switch for it, and
  turning coding agents on allows both in galopin's policy.
- The form that turns coding agents on has "Use my own Mistral plan" for Vibe
  (`--allow-opencode-provider`, which is enough to list and use Mistral's models), with "Disable Vibe's web
  search" under it (`--no-vibe-search`); "Keep opencode's own providers" (the same flag, which covers
  opencode's free models too) for opencode. goose has no providers of its own: no option and no flag.
  galopin refuses opencode's own providers together with a project's own setup, so the form and the
  arguments take only one.
- galopin keeps the search off when the flag is left out, so the choices are also written into
  `policy.json` before the enrolment (`noVibeSearch` is left out when false).
- There is no option to allow free models any more (Cerea PR 936). The app writes `allowFreeModels`
  false whenever it turns coding agents on or enrols again. A `true` from an earlier pairing keeps
  working until then, or until the Mistral plan is switched off, which sets it to false too (app 0.6.1
  wrote both).
- For Vibe the plan also turns on its web search when it is signed in to Mistral, unless disabled. It is
  billed to the user's Mistral account even when a session uses the server's models.
- For a Vibe pairing, taken over or not, the plan and its web search are switched in "Coding agents":
  `allowEngineProviders` or `noVibeSearch` is written into `policy.json` (every other field stays, but for
  `allowFreeModels` above) and the connection is restarted, which interrupts agent sessions. No sign-in; a stopped connection stays stopped. A policy that is
  missing or can't be read is left as it is.
- While another galopin holds the pairing, the plan is not switched and nothing is written: that
  process keeps the settings it started with.
- galopin reads `policy.json` at every start, but rewrites Vibe's config only when the server's
  model list can be fetched then; otherwise it logs "model refresh skipped" and Vibe keeps the old
  settings (only turning web search off holds at every start). When that line follows a plan change, or
  turning the search on, the screen says the change
  isn't complete and offers Restart. The record's `planPending` keeps this until a start connects
  without the line.
- Vibe can't be installed on an Intel Mac: one of its parts (cryptography) is published for Apple
  silicon only. The screen says so when the install fails.
- Mistral sign-in is Vibe's own (`--setup`, opened in Terminal with the app's copy). The app looks for
  the keychain item of the account sign-in (service `ai.mistral.vibe.oidc`, which Vibe 3.2.9 makes) and
  of an API key (`ai.mistral.vibe` and the older `vibe`, account `MISTRAL_API_KEY`), asking for
  attributes only; a keychain that can't be read is "unknown". Vibe remembers a missing sign-in, so when
  one appears after the connection started, the screen offers to restart it.

## Engines and coding tools

- `ComputerEngine+Engines.swift`: goose and Vibe are installed with `galopin engine install`, with
  progress and Stop. opencode is found, not installed. galopin also looks in the usual tool folders.
  A goose or Vibe the user installed is named beside Install, but not used: a paired computer runs only
  Cerea's own copy. `app.yml` with `only: engines` installs the real ones on a Mac.
- `ComputerEngine+Tools.swift`: "Open" writes a `.command` file that takes itself away and runs
  `galopin launch` with this pairing. The user's own commands
  are never replaced. Builds up to 0.7.0 could do that ("Always use Cerea"): what they wrote in
  `shims/` is removed at the next start.

## An earlier setup

`ComputerEngine+Leftovers.swift`: a galopin background service, or the retired connector app (its
LaunchAgent and app), is asked about once, in the window and in This Computer. "Remove" runs
`galopin service uninstall`, stops and deletes the connector's LaunchAgent and moves its app to the
Trash. What could not be removed is asked about again.

## Files, in the app's support directory

| Path | What |
|---|---|
| `this-computer.json` (0600) | per account: the pairing's directory, taken over, switched off, folders switch, not yet listed, a switch of coding agents under way; the answers about an earlier setup; no tokens. One that can't be read is renamed to `….unreadable-<ms>`; with one bad record the others are kept and the file is copied there |
| `galopin/` | the pairing (`credentials.json`, `machine-id`, `mcp.json`, `files.json`) and `account`, a hash of whose they are |
| `galopin-<hash>/` | the same, for another account or server while `galopin/` is taken |
| `bin/`, `node/`, `shims/`, `npm-cache/` | the copies galopin and Node run from |
| `bin/galopin-goose/`, `bin/galopin-vibe/` | the engines the app installed |
| `<pairing>/before-switch/` | the pairing as it was, while coding agents are being switched |
| `launch/` | the one-time Terminal scripts |

A pairing, shared folders or connectors of another server or account are never written over or reused.
