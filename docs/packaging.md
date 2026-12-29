# What the Mac app carries

`Cerea.app` has galopin and Node inside, for the This Computer screen. A build straight from Xcode has
neither, and the app then says it is unavailable.

| In the app | What | Added size, zipped |
|---|---|---|
| `Contents/Helpers/galopin` | built from the Cerea commit in `scripts/cerea-pin` (16–17 MB) | about 7 MB |
| `Contents/Resources/node` | nodejs.org's Node, with npm and npx (136–139 MB) | about 44 MB |
| `Contents/Resources/licenses` | the licences of both | |
| `Contents/Resources/Editor` | the formatted document editor's page (committed, see [mac-app.md](mac-app.md)), with its licences | about 1.7 MB (also in a build straight from Xcode) |

## One pin

`scripts/cerea-pin` holds a full Cerea commit id. From that commit come:

- galopin, built with the flags of Cerea's release (`CGO_ENABLED=0`, `-trimpath`, `-s -w`), its version set
  to the one in Cerea's `package.json`;
- Node's version and SHA-256, from `desktop/node-pins.json` (a download that does not match is not used);
- the server of the `e2e` job, and the Node that job runs it with.

To move to a newer Cerea, change the pin. The Go release is `GO_VERSION` in `.github/workflows/app.yml`.

## Locally

```sh
scripts/bundle-deps.sh "$(uname -m)" build/deps        # macOS or Linux; git, curl, jq, Go 1.24+
scripts/embed-deps.sh path/to/Cerea.app build/deps     # macOS; --hardened for a release build
```

Node is trimmed as Cerea's desktop app trims it (headers, manual pages, readme, changelog and corepack go).

## Signing

`embed-deps.sh` signs from the inside out, without `--deep`: a debug build's own libraries, then
galopin, then the app (with the Hardened Runtime when shipped).

Node is **not** signed again. The nodejs.org binary is signed by the Node.js Foundation with the Hardened
Runtime and the JIT entitlements V8 needs; signing it again would drop them, unless they were passed
again, and would change the hash recorded in `node/.node-sha256`. For the same reason nothing strips it.

## The signing certificate

Builds are signed with a certificate of our own when the repository has the secret `CEREA_SIGNING`,
and ad hoc otherwise. macOS remembers what the user allowed an app (folders, notifications) by its
signature: with the certificate an update is the same app, ad hoc it is a new one each time. It is
not notarisation: the first time, the user still needs **Open Anyway**.

- `scripts/make-signing-key.sh` makes the key, once, on the owner's Mac. The secret holds a password
  and a PKCS#12 file.
- `scripts/signing-keychain.sh` puts it in a keychain of its own for the signing step of the package
  job, and removes it afterwards. The build steps don't see the secret.
- Builds of pull requests are signed ad hoc.
- Whoever can push to the repository can use the key, so only the owner has that access. With more
  maintainers, move the secret to a protected GitHub environment, with a new key.
- With a new key, users grant the permissions once more.

## Releases

**Every Cerea release gets a release of this app**, at least a patch one, with that release's galopin
inside. When nothing else is ready:

- branch from the app's last release tag, not from work that is still going on;
- `scripts/follow-cerea.sh vX.Y.Z` sets the pin, the next patch version and the notes: commit that;
- then steps 2 and 3 below. The full run stays, because it tests the app against the new server.

For any release:

1. Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, and write `docs/releases/VERSION.md`.
2. Run the `app` workflow in full on that commit. Its `Cerea-mac` artifact has one zip per processor and
   `build.json`: version, commit, galopin and whether the certificate is in the signature.
3. Run `scripts/publish.sh RUN_ID --check`, then without `--check`, where `gh` is signed in as someone who may
   release. It builds nothing: it checks the run and releases the files it built, as `vVERSION` on its
   commit, with the notes and checksums. It refuses a build
   without our certificate, unless given `--adhoc`. The workflow itself can't release: it only reads the repository.
