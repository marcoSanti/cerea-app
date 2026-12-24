# Signing in to Cerea's public API v3

The code is in `Core/Sources/CereaCore/SignIn`. It follows Cerea's `docs/dev/app-sign-in.md`. The Mac
app signs in this way; the iPhone and iPad app keeps its cookie sign-in for now.

## How the app uses it

`SignInSession.shared` gives the same session for a store and server to everyone in the process (a
refresh token works once), and keeps it while the process runs.

The address the user typed is normalised as the server's contract says: https when it has no scheme
(also for this device: write `http://` for plain http, which only this device gets), host in lower
case and punycode, default port, query, fragment and trailing slashes dropped, base path kept. It
must then be the server's public one (its `PUBLIC_ORIGIN` and base path): discovery's `issuer` has to
equal it exactly, or nothing more is sent (`issuerMismatch`). Unlike the server's `serverAddress`,
`.` and `..` in the path are not resolved and a long IPv6 address is not shortened, so such spellings
are refused. An international host name was tried on Linux, not on Apple systems.

```swift
let store = TokenStore(directory: support + "/sign-in")   // a directory of its own
let session = try SignInSession.shared(typed: address, store: store)

// macOS: the browser comes back to 127.0.0.1.
let listener = try LoopbackReturn()
let attempt = try await session.start(appName: "Cerea", deviceName: name, redirectURI: listener.redirectURI)
listener.expect(state: attempt.state)
// open attempt.url in the browser
try await session.finish(attempt, try await listener.result())

let me = try await session.me()
let (data, response) = try await session.send(request)    // adds the token, refreshes, repeats once on 401
```

An iOS app has no listener: use a private scheme with a dot (`org.example.app:/callback`), open
`attempt.url` with `ASWebAuthenticationSession`, and read the address it returns with
`SignInReturn(url:redirectURI:)`.

What the app has to handle (`SignInError`):

| Error | What to do |
| --- | --- |
| `signInRequired` | Start a new sign-in, without `renewing`. |
| `reauthRequired(r)` | Start with `renewing: r`, then repeat the request. |
| `renewalNotPossible` from `finish` | Start a new sign-in, without `renewing`. It is compared with the account kept; repeat the request, and handle `reauthRequired` again if it comes. |
| `differentAccount` | Ask the user; to switch, start again and pass `replacingAccount: true`. |
| `unknownKeptAccount` | As above, but say that the account signed in before is not known. |
| `issuerMismatch` | Ask for the server's public address. |
| `notSignedIn` from `finish` or `start(renewing:)` | The user signed out meanwhile. Nothing to do. |
| `storage` from `finish` | A new sign-in was revoked and the old one kept. A renewal is kept in memory and saved later. |
| `unavailable(retryAfter:)` | Try again later. The tokens are kept. From `finish`, start the sign-in again: the code is not sent twice. |
| `cancelled` | The user said no, or pressed "Back to the app" on a page saying the sign-in cannot be made recent enough or lasting. Not a failure. |

`signOut()` says `removedHereOnly` when the server could not be told: show that.
The tokens are moved aside before the server is told, so a quit in between does not leave the app
signed in; calling `signOut()` again finishes it, which `ChatEngine.start()` does. It throws when the
local removal failed: say that too.
When signing out, the app cancels an open `LoopbackReturn` or web sign-in window.

## Choices

- **System Keychain on Apple platforms**, with a `0600` file fallback (`tokens.json` in a `0700`
  directory, excluded from backups) on Linux and in isolated `--data` test runs. Any legacy
  `tokens.json` is migrated into Keychain and removed on first read. One entry that cannot be read
  is left as it is.
- **No redirects and no cookies.** Addresses from discovery must stay on the server's origin.
- **Accounts.** A renewal of the sign-in held is the same account when the same `sign_in_id` comes
  back (the server renews only the user's own). After any other sign-in over a kept one, `user.id` is
  compared when both sides have it, else the user name and e-mail, or the name when there is neither.
- **A refresh that may or may not have rotated** (no answer, a proxy's 502 or 504, the server's 503)
  sends the same token again, three sends in all, one refresh at a time. The server takes a rotated
  token for 30 seconds, so nothing is sent again once 25 have passed since the first send.
  Before sending again it waits for `Retry-After`, or 5 seconds when there is none that fits in that;
  when 5 do not fit either, it sends at once. Callers whose access token has not expired get it as
  soon as the first answer is in doubt. That token stops working if the server did rotate: `send`
  then gets a 401, waits for the refresh and repeats, but someone who only asked `accessToken()` sees
  the 401 themself. A sign-out or finished sign-in stops the repeats: it waits only for the send or
  pause under way, and the old token still ends a rotated sign-in (the server revokes the family).
  While in doubt, a 429 does not count as "not rotated", and `Retry-After` is not waited for past the
  25 seconds.
- **A stalled send** can still end a good sign-in: the server does not drop a request the client gave
  up on, so one that finishes late, after the 30 seconds or after the new pair was used, counts as
  reuse. Only the server can fix this.
- **After those 30 seconds** the tokens are kept and the next use sends the old one once (and repeats
  it as above, if that answer is in doubt too). If the server had not rotated, it works. If it had,
  the new pair is lost whatever the app does: the server ends the sign-in as reused and the app says
  `signInRequired`. Dropping the tokens ourselves would force a new sign-in also in the first case.
- **A code** is never sent twice: a second use ends the sign-in it made.
- **A revoke** answered 503 with a `Retry-After` of at most 10 seconds is repeated, three sends in all.
- **The network's own retries.** Apple's `URLSession` retries by itself only requests whose HTTP
  method is idempotent, and these are `POST`
  ([QA1941](https://developer.apple.com/library/archive/qa/qa1941/_index.html)). The same note says
  a proxy on the way might still retry, which the client cannot prevent: a repeated code would end
  the new sign-in (sign in again), a repeated refresh is what the server's 30 seconds allow for.
- **Timeouts.** Sign-in's own requests (discovery, `me`, token, revoke) give up after 10 seconds
  without data; a request given to `send` keeps its own.

## Not done yet

- `ASWebAuthenticationSession`, for iOS.
- On iOS, when the app starts using this, run the refresh under
  `ProcessInfo.performExpiringActivity`, so that suspending the app does not cut it off.
- A server behind a sign-in portal: these requests do not pass it.
- Two processes sharing one token file: nothing locks it, and both would refresh the same token.
- A renewal whose `sign_in_id` has ended or is another user's gets a page with a "Back to the app"
  link, which gives `renewalNotPossible`. The user may close that page instead, so the app still needs
  its own timeout and a way to cancel, then sign in without `renewing`. `start(renewing:)` already
  leaves the id out when it knows the sign-in has ended.
- The tests run on Linux and macOS. Not covered by them: the backup exclusion, a private scheme
  through `ASWebAuthenticationSession`.

## Trying it against a server

```
CEREA_SIGNIN_SERVER=https://cerea.example.org swift test --package-path Core --filter SignInReal
```

It prints each address to open and what to press there: allow, allow, "Back to the app", cancel. With
`CEREA_SIGNIN_BROWSER` it runs that program with the address and `allow`, `back` or `cancel` instead.
