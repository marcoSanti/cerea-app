# Cerea app

A native SwiftUI client for [Cerea](https://github.com/paoloviviani/cerea), the self-hosted chat
front end, for **iPhone, iPad and Mac** from one codebase. It is not a web view wrapped in an app:
the chat list, conversations, Markdown rendering, composer and the Agents tab are all SwiftUI.

> **Unofficial and early.** This is an independent project, not part of Cerea and not endorsed by
> its maintainers. See [Status](#status) for what has and has not been tested.

## What it does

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

## Requirements

- Xcode 16 or newer, macOS with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- iOS / iPadOS 17 or newer; macOS 14 or newer (the Mac build uses Mac Catalyst).
- A free Apple ID is enough to run it on your own devices (the app then expires after 7 days and
  needs reinstalling). No paid developer account is needed.

## Build

```sh
./generate.sh          # first run creates project.local.yml and stops
# edit project.local.yml: your Apple team id, and a bundle id of your own
./generate.sh          # generates CereaPad.xcodeproj
open CereaPad.xcodeproj
```

Then pick a destination in Xcode: an iPhone or iPad (real or simulator), or **My Mac (Mac Catalyst)**.
On a real iPhone or iPad, enable Developer Mode, and trust your developer profile in
Settings → General → VPN & Device Management the first time.

`project.local.yml`, the generated `.xcodeproj` and build folders are git-ignored, so your team id
never lands in the repository.

## First run

Enter the address of your Cerea site (for example `chat.example.org`). If the server uses a
self-signed certificate you are asked to trust it by fingerprint. If a sign-in portal is in front,
sign in on the page that opens; the app then takes over.

A short-lived certificate (such as Caddy's local CA, which rotates leaf certificates often) means
the trust prompt comes back each time it changes. Installing the CA certificate on the device
avoids that.

## How it talks to Cerea

The app uses Cerea's own `/api/v2` REST API with the signed-in session cookie, and the agent event
stream. **That API is internal to Cerea: it is not versioned or documented for third parties and can
change in any Cerea release**, which may break this app until it is updated. It does not use
Cerea's OpenAI-compatible `/v1` gateway or API keys.

App Transport Security is set to allow arbitrary loads, because self-hosted servers are often on a
private address or use a self-signed certificate; the certificate pinning above is what protects
those connections.

## Status

Tested so far: the UI and flows against a mock server written from Cerea's source (light and dark,
iPad, iPhone and Mac window), and the server discovery, certificate and sign-in page against a real
Cerea behind Authelia.

**Not yet verified against a real server:** the hand-off from the sign-in page to the native
session, real reply and event shapes, sending (and attaching files), stopping, renaming and deleting
chats, and the whole Agents tab including approvals. Treat it as a preview and expect rough edges. Issues are welcome.

Not implemented: taking a photo with the camera, audio files and voice input, attachments in agent sessions, retry/edit/branches, artifacts and document editing,
older agent history, diffs, file browsing and terminals, subagent views, push notifications,
several server profiles, Mac-specific layout and keyboard shortcuts.

## Layout

```
Sources/   SwiftUI app: AppModel, API, AgentsAPI, ChatSession, AgentTranscript, views, theme
Resources/ asset catalog (generated Info.plist and entitlements are git-ignored)
project.yml  XcodeGen spec (project.local.yml holds your signing settings)
```

## License

Apache License 2.0, see [LICENSE](LICENSE). The app icon and the color values come from Cerea,
which is also Apache-2.0.
