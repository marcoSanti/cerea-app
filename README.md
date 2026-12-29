# Cerea app

Native SwiftUI apps for [Cerea](https://github.com/paoloviviani/cerea), the self-hosted chat front
end: one for the **Mac**, one for **iPhone and iPad**. Neither is a web view wrapped in an app.

> **Unofficial and early.** These apps are not an official part of Cerea.

## The Mac app

It covers what Cerea's web interface offers its users, natively.

- **Chats**: projects, search, branches, attachments, approvals and questions, messages sent while a reply is
  written, helpers and background work.
- **Files**: artifacts with versions, documents and tables edited in the app, PDF forms and marks, Office files
  shown as the server's PDF.
- **Resources and tools**: connectors, skills, knowledge, memory, assistants, schedules, dictation, usage and quotas.
- **Coding agents**: sessions on paired computers, with changes, files, git and terminal.
- **This Mac**: share folders, run connectors, and run coding agents (opencode, goose, Vibe) with the galopin
  inside the app.

It needs **macOS 14 or newer** and **Cerea 0.97.0 or newer** (it uses the public API v3). Some features need a newer
Cerea; 0.105.0 has all of them. You sign in in your browser.

What it lacks:

- Administration: it stays in the browser, as does editing Office files.
- More than one server at a time.
- Running Python on the Mac.
- Formulas with less common LaTeX show as their source.
- English only.
- Servers behind a sign-in portal in front of Cerea (such as Authelia) don't work.

What has been tested: the logic on Linux and macOS, and a walk through the app's own windows on a GitHub Intel Mac,
against a real Cerea with a mock model and a mock sign-in provider. What has not: many real servers, and the whole
walk on Apple silicon.

### Getting it

Each release has a zip for Apple silicon and one for Intel. Until this repository has releases of its own, they are on
the [releases page of the fork](https://github.com/paoloviviani/cerea-app/releases) where the builds are made.

A run of the [app workflow](../../actions/workflows/app.yml) also has them, as `Cerea-mac` at the bottom of its page.
You need to be signed in to GitHub, and builds are kept for 90 days.

### Opening it

The app is not notarized, so macOS stops it the first time. Open it once, then go to **System
Settings, Privacy & Security** and press **Open Anyway**.

Closing the window leaves Cerea in the menu bar. Cmd-N starts a chat, Cmd-F searches chats, Cmd-R
reloads and Cmd-, opens Settings.

## The iPhone and iPad app

It still uses Cerea's own `/api/v2` with the signed-in session cookie, not the public API the Mac
app uses, and its sign-in page is stricter than it was.

- **Chats, Recent, Agents** in a themed sidebar, with Projects, search, rename and delete.
  Light and dark follow the system, or are set in Settings. Colors come from Cerea's own design tokens.
- **Conversations** with streamed replies, formatted Markdown (headings, lists, tables, quotes,
  code blocks with a Copy button), `<think>` blocks as a collapsed "Thought process", and your
  messages as bubbles.
- **Agents**, native: pick a paired computer, start Plan or Build sessions in a workspace, watch the
  live transcript (tool calls, plans), answer approval and question cards, send prompts, stop.
- **Attachments**: a "+" in the composer adds files (PDF, Office and OpenDocument files, text, JSON,
  CSV...) and, when the selected model can look at images, photos. Images are resized and
  re-encoded to JPEG or PNG first; the limits are Cerea's (30 MB a file, 90 MB a message).
- **Servers behind a sign-in portal** such as Authelia: the sign-in page opens once in a web view,
  then everything else is native.
- **Self-signed certificates**: the app shows the certificate fingerprint and pins it per host,
  and asks again if it changes.

### First run

Enter the address of your Cerea site (for example `chat.example.org`). If the server uses a
self-signed certificate you are asked to trust it by fingerprint. If a sign-in portal is in front,
sign in on the page that opens; the app then takes over.

A short-lived certificate (such as Caddy's local CA, which rotates leaf certificates often) means
the trust prompt comes back each time it changes. Installing the CA certificate on the device
avoids that.

### How it talks to Cerea

The iPhone and iPad app uses Cerea's own `/api/v2` REST API with the signed-in session cookie, and
the agent event stream. **That API is internal to Cerea: it is not versioned or documented for third
parties and can change in any Cerea release**, which may break this app until it is updated. It does
not use Cerea's OpenAI-compatible `/v1` gateway or API keys.

App Transport Security is set to allow arbitrary loads, because self-hosted servers are often on a
private address or use a self-signed certificate; the certificate pinning above is what protects
those connections. Certificate exceptions are offered for the server's host and the sign-in host
only. Behind a sign-in portal, the provider's host is read from Cerea once the portal lets the app
through, and added to these. While signing in, redirects and form posts may pass through other https
sites (a provider that delegates to another), and a bar above the page always shows which host it is
on. Links and new windows that lead anywhere other than the server, the sign-in host or the host on
screen open in the browser. Outside sign-in, links to other sites open in the browser.

### Status

Tested so far: the UI and flows against a mock server written from Cerea's source (light and dark,
iPad and iPhone), and the server discovery, certificate and sign-in page against a real Cerea behind
Authelia.

**Not yet verified against a real server:** the hand-off from the sign-in page to the native
session, real reply and event shapes, sending (and attaching files), stopping, renaming and deleting
chats, and the whole Agents tab including approvals. Treat it as a preview and expect rough edges.
Issues are welcome.

Not implemented: taking a photo with the camera, audio files and voice input, attachments in agent
sessions, retry/edit/branches, artifacts and document editing, older agent history, diffs, file
browsing and terminals, subagent views, push notifications, several server profiles.

## Build

Xcode 16 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
The iPhone and iPad app needs iOS or iPadOS 17 or newer.

```sh
./generate.sh          # generates CereaPad.xcodeproj
open CereaPad.xcodeproj
```

Then pick a scheme and destination in Xcode: **CereaMac** on My Mac, or **CereaPad** on an iPhone or
iPad (real or simulator). The Mac app has the Hardened Runtime but no App Sandbox, and is
signed to run locally.

The Mac app that CI zips also carries galopin and Node; a build from Xcode does not. See
[docs/packaging.md](docs/packaging.md) for what goes in and how to add it to a local build.

To run on a real iPhone or iPad, copy `project.local.yml.example` to `project.local.yml`, put your
Apple team id (and a bundle id prefix of your own) in it, and run `./generate.sh` again. A free Apple
ID is enough (the app then expires after 7 days and needs reinstalling). Enable Developer Mode on the
device, and trust your developer profile in Settings → General → VPN & Device Management the first
time.

`project.local.yml`, the generated `.xcodeproj` and build folders are git-ignored, so your team id
never lands in the repository. If you run `xcodegen generate` yourself, set `CEREA_LOCAL=YES` to have
the local file read. The bundle id prefix is at the top of `project.yml`.

## Test

```sh
swift test --package-path Core      # macOS or Linux
```

GitHub Actions (`.github/workflows/app.yml`) runs these tests, builds both apps, loads hostile pages in
the sealed view, pictures the Mac app's screens, walks through it against a real Cerea, and zips it for Apple silicon and Intel
(artifact `Cerea-mac`). See [docs/mac-app.md](docs/mac-app.md).
The zips hold galopin and Node ([docs/packaging.md](docs/packaging.md)).

## Layout

```
Core/       CereaCore package: API client, sign-in, the Mac app's state and logic, and their tests
Mac/        the Mac app's screens
Shared/     the sealed web view
MacTests/   the sealed web view against hostile pages (macOS)
Sources/    the iPhone and iPad app
Resources/  asset catalog
docs/       how the Mac app, the API client and the sign-in work
scripts/    CI helpers
project.yml XcodeGen spec (project.local.yml holds your signing settings)
```

## License

Apache License 2.0, see [LICENSE](LICENSE). The app icon and the color values come from Cerea,
which is also Apache-2.0.
