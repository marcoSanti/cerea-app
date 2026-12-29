# Several servers: a proposal

The Electron app keeps up to nine "profiles", a work server and a home server for example, switched with
⇧⌘1 to 9 (`desktop/src/main/profiles.ts`, `profileGuard.ts`). The Mac app knows one server at a time:
Change Server signs out. This says how profiles would fit. Nothing here is built.

## Recommendation

One server live at a time, as in the Electron app. Switching stops the chat engine, the agents engine
and the computer connection of one server and starts those of the next. Keeping several live (all
notifying, every computer connected) costs a second copy of every engine and a way to mix them on
screen: it can come later, and nothing below prevents it.

## Per server

| What | Today | Needed |
|---|---|---|
| Sign-in tokens | `TokenStore` already keys them by server | switching must not forget them; only Remove does |
| Current server, signed in, account, model (`live.*` preferences) | one of each | a list of servers (id, name, address, account) and the values under each id |
| Drafts, selected chat, computers list open | one of each (`MacStore`) | per server id; a draft must never show on another server |
| Notification choices | one set | can stay one set; a click on another server's notification switches first |
| Agents' kept confirmations | per computer | per server and computer |
| Downloads, pasted pictures | one folder | can stay: cleared at launch; clear at a switch too |
| Web pages' data (artifacts, sealed pages) | not kept | stays not kept; check it at the switch |
| Connected computer (`this-computer.json`, `galopin/`, `galopin-<hash>/`) | already per account and server | nothing to move; galopin of the server left is stopped before the next starts |
| Engines installed, start at login, answers about an old setup | one | stay shared |

Server ids are made by the app, never taken from a server or from what the user typed, because they
name folders.

## The switcher

- At the top of the sidebar: the server's name and icon, with a menu of the others, "Add Server…" and
  "Manage Servers…" (rename, remove).
- ⇧⌘1 to 9 in a Server menu. ⇧⌘N is taken by New Session; the digits are free.
- Settings, "Server": the list, instead of Change Server.
- The menu bar item names the server it shows.
- Remove asks first. It forgets the sign-in, the drafts and the local pairing; the server is not told,
  except when the user also chooses to remove this Mac there.
- Today's server becomes the first entry, so nobody signs in again.

## Risks

- **Data crossing servers.** Anything global in `MacStore` or a view's state (drafts, search results,
  open artifact, files to attach, a pending approval) could show or be sent on the wrong server. The
  safe way is to throw the whole store and engines away at a switch and make them again, not to clear
  fields one by one.
- **Late replies.** A request of the server left can answer after the switch. The engines have an
  "epoch" for this; the views' own tasks need the same.
- **Two galopins.** A switch waits for the first to stop (up to 10 seconds) before the next starts.
  While a coding agent works there, switching ends its work: the screen must say so first.
- **The same computer on two servers.** Each pairing has its own directory and machine id, so they do
  not fight, but shared folders and connectors are chosen per server and must not be copied over.
- **Commands set up to use Cerea.** A tool set up on one server keeps sending work there after a
  switch. It has to be visible.
- **Same server, two accounts.** Not offered by the Electron app (one profile per address); keep that.
- **Losing a sign-in** when today's single server is turned into the first entry. Needs a test with the
  files of the current version.

## Size

Large. In order:

1. A list of servers in `CereaCore` and per-server preferences, with the move from today's keys (medium).
2. Engines and store made per server and torn down at a switch; the order of the switch, tested as the
   Electron app tests it (large: it touches `LiveDriver`, `MacStore`, `ChatEngine`).
3. Switcher, menu, Settings list, add and remove (medium).
4. This Computer: the shared commands, the warning before a switch, removing a server's pairing (small
   to medium).
5. An end-to-end run with two servers (medium).

Steps 1 and 2 carry the risk and should be one piece of work, done while nothing else changes the
store. Roughly 2,000 to 3,000 lines with tests.
