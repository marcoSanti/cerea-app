// The `--agent` part of run.mjs: a computer of the test user that runs coding agents. A real galopin
// enrols through the server's own sign-in (drive.mjs answers the browser), is confirmed through the
// web's session and drives a real opencode, whose model calls go to the stand-in model under /agent.
// Everything is in a temporary folder; only processes started here are stopped.
import { execFileSync, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import {
	chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync,
	symlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export const AGENT_MODEL = "agent-model";

/** The files the folder starts with, committed. */
export const PROJECT_FILES = {
	"README.md": "# Demo project\n\nA folder for trying coding agents.\n",
	"greet.py": 'def greet(name):\n    return "Hello, " + name\n',
};

const sha256 = (path) => createHash("sha256").update(readFileSync(path)).digest("hex");
const cacheDir = () => {
	const dir = process.env.CEREA_DEPS_CACHE ?? join(tmpdir(), "cerea-deps");
	mkdirSync(join(dir, "downloads"), { recursive: true });
	return dir;
};

/** The opencode release this Cerea pins, checked against its own list of hashes. CEREA_OPENCODE_BIN
 * names one to use instead. */
function findOpencode() {
	if (process.env.CEREA_OPENCODE_BIN) return process.env.CEREA_OPENCODE_BIN;
	const version = readFileSync("src/lib/codeEnrollCommand.ts", "utf8").match(/OPENCODE_VERSION = "([0-9.]+)"/)?.[1];
	if (!version) throw new Error("no OPENCODE_VERSION in this Cerea checkout");
	const cpu = { x64: "x64", arm64: "arm64" }[process.arch];
	if (!cpu || !["linux", "darwin"].includes(process.platform)) throw new Error("no opencode for this system");
	const name = `opencode-${process.platform}-${cpu}${process.platform === "darwin" ? ".zip" : ".tar.gz"}`;
	const pins = readFileSync("src/lib/opencodeVersion.ts", "utf8");
	const hash = pins.match(new RegExp(`"${name.replaceAll(".", "\\.")}":\\s*"([0-9a-f]{64})"`))?.[1];
	if (!hash) throw new Error(`no hash for ${name} in this Cerea checkout`);
	const cache = cacheDir();
	const out = join(cache, `opencode-${version}-${cpu}`);
	const binary = join(out, "opencode");
	if (existsSync(binary)) return binary;
	const archive = join(cache, "downloads", `${version}-${name}`);
	if (!existsSync(archive) || sha256(archive) !== hash) {
		const url = `https://github.com/anomalyco/opencode/releases/download/v${version}/${name}`;
		execFileSync("curl", ["--fail", "--silent", "--show-error", "--location", "--proto", "=https", "--max-time", "600",
			"--retry", "2", "-o", `${archive}.part`, url], { stdio: "inherit" });
		if (sha256(`${archive}.part`) !== hash) throw new Error(`checksum mismatch for ${name}`);
		renameSync(`${archive}.part`, archive);
	}
	const part = mkdtempSync(join(cache, "unpack-"));
	if (name.endsWith(".zip")) execFileSync("unzip", ["-q", archive, "-d", part]);
	else execFileSync("tar", ["-xzf", archive, "-C", part]);
	chmodSync(join(part, "opencode"), 0o755);
	rmSync(out, { recursive: true, force: true });
	renameSync(part, out);
	return binary;
}

/** CEREA_GALOPIN_BIN, else built from the agent/ of this Cerea checkout, with its version. */
function findGalopin(dir) {
	if (process.env.CEREA_GALOPIN_BIN) return process.env.CEREA_GALOPIN_BIN;
	const version = JSON.parse(readFileSync("package.json", "utf8")).version;
	const out = join(dir, "bin", "galopin-built");
	const go = process.env.GO ?? (existsSync("/usr/local/go/bin/go") ? "/usr/local/go/bin/go" : "go");
	execFileSync(go, ["build", "-trimpath", `-ldflags=-X main.agentVersion=${version}`, "-o", out, "."], {
		cwd: "agent", stdio: "inherit", env: { ...process.env, CGO_ENABLED: "0" },
	});
	return out;
}

/** Processes whose command line names our own folder: those are ours, whatever group they are in. */
function leftovers(dir) {
	return execFileSync("ps", ["-A", "-ww", "-o", "pid=,command="], { encoding: "utf8", maxBuffer: 16e6 })
		.split("\n")
		.filter((line) => line.includes(dir + "/"))
		.map((line) => Number(line.trim().split(/\s+/)[0]))
		.filter((pid) => pid && pid !== process.pid);
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/**
 * Pairs, confirms and opens the folder. `web` is the signed-in web session's GET and POST. Returns
 * what a test needs and `stop`. `onStop` gets `stop` before anything is started.
 */
export async function startAgentComputer({ origin, get, post, patch, output, onStop }) {
	// As galopin writes paths (macOS's temporary folder is behind a link).
	const dir = realpathSync(mkdtempSync(join(tmpdir(), "cerea-agent-")));
	const children = [];
	let galopin;
	const stop = async () => {
		if (galopin && galopin.exitCode === null && galopin.signalCode === null) {
			const gone = new Promise((r) => galopin.once("exit", r));
			// Its own group, opencode and what opencode runs included.
			const signal = (name) => {
				try {
					process.kill(-galopin.pid, name);
				} catch {
					// Gone already.
				}
			};
			signal("SIGTERM");
			const force = setTimeout(() => signal("SIGKILL"), 10_000);
			await gone;
			clearTimeout(force);
			signal("SIGKILL");
		}
		for (const child of children) if (child.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
		for (let i = 0; i < 25 && leftovers(dir).length; i++) await sleep(200);
		for (const pid of leftovers(dir)) {
			console.error("run: killing a leftover process of the agent computer", pid);
			try {
				process.kill(pid, "SIGKILL");
			} catch {
				// Gone already.
			}
		}
		rmSync(dir, { recursive: true, force: true, maxRetries: 3 });
	};
	onStop(stop);

	for (const sub of ["bin", "home", "tmp", "galopin", "project"]) mkdirSync(join(dir, sub));
	// A link inside our folder, so that the engine's command line names it.
	const opencode = join(dir, "bin", "opencode");
	symlinkSync(findOpencode(), opencode);
	const galopinBin = join(dir, "bin", "galopin");
	symlinkSync(findGalopin(dir), galopinBin);

	const project = join(dir, "project");
	for (const [name, text] of Object.entries(PROJECT_FILES)) writeFileSync(join(project, name), text);
	const gitEnv = { ...process.env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_SYSTEM: "/dev/null" };
	const git = (...args) => execFileSync("git", ["-c", "user.name=Harness", "-c", "user.email=harness@example.org", ...args], { cwd: project, env: gitEnv, stdio: "ignore" });
	git("init", "-q", "-b", "main");
	git("add", ".");
	git("commit", "-q", "-m", "Start");

	// Nothing of the person who runs this: no config, sessions, keys or git settings of theirs.
	const home = join(dir, "home");
	// A commit made from the app needs a name, as on a person's own computer.
	writeFileSync(join(home, ".gitconfig"), "[user]\n\tname = Harness\n\temail = harness@example.org\n");
	const env = {
		PATH: process.env.PATH,
		LANG: process.env.LANG ?? "en_US.UTF-8",
		SHELL: "/bin/sh",
		HOME: home,
		TMPDIR: join(dir, "tmp"),
		XDG_CONFIG_HOME: join(home, ".config"),
		XDG_DATA_HOME: join(home, ".local", "share"),
		XDG_STATE_HOME: join(home, ".local", "state"),
		XDG_CACHE_HOME: join(home, ".cache"),
		NO_PROXY: "127.0.0.1,localhost",
		no_proxy: "127.0.0.1,localhost",
		// What opencode fetches on its own (provider packages) goes the way the rest of this run does.
		...Object.fromEntries(
			["HTTPS_PROXY", "https_proxy", "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS"].flatMap((key) =>
				process.env[key] ? [[key, process.env[key]]] : [],
			),
		),
	};
	const credentials = join(dir, "galopin", "credentials.json");
	const start = (args, options = {}) => {
		const child = spawn(galopinBin, args, { env, cwd: home, stdio: ["ignore", "pipe", "pipe"], ...options });
		child.stdout.on("data", (d) => output.push(d.toString()));
		child.stderr.on("data", (d) => output.push(d.toString()));
		return child;
	};

	// Enrol as the app does: galopin prints the sign-in address, the stand-in browser follows it.
	const enrol = start(["enroll", "--cerea", origin, "--creds", credentials, "--loopback", "--yes"], {
		env: { ...env, GALOPIN_NO_BROWSER: "1" },
	});
	children.push(enrol);
	let said = "";
	let drive;
	enrol.stderr.on("data", (d) => {
		said += d;
		const url = said.match(/^authorize-url: (\S+)\s*$/m)?.[1];
		if (!url || drive) return;
		drive = spawn(process.execPath, [new URL("./drive.mjs", import.meta.url).pathname, url], { stdio: "ignore" });
		children.push(drive);
	});
	const enrolled = await Promise.race([new Promise((r) => enrol.on("exit", r)), sleep(90_000).then(() => "timeout")]);
	if (enrolled !== 0) throw new Error(`galopin enroll: ${enrolled}\n${said.slice(-3000)}`);

	const before = new Set((await get("/api/v3/computers")).items.map((c) => c.id));
	galopin = start(["run", "--creds", credentials, "--opencode-bin", opencode, "--machine-name", "harness-computer"], {
		detached: true,
	});
	const computerWhere = async (what, check) => {
		const end = Date.now() + 90_000;
		while (Date.now() < end) {
			if (galopin.exitCode !== null) throw new Error(`galopin ended: ${galopin.exitCode}`);
			const found = (await get("/api/v3/computers")).items.find(check);
			if (found) return found;
			await sleep(300);
		}
		throw new Error(`waited 90 s for the computer to be ${what}`);
	};
	const pending = await computerWhere("listed", (c) => c.pending && !before.has(c.id));
	const computerId = pending.id;
	await post("/api/v3/computers/confirm", { headers: { "content-type": "application/json" }, data: { id: computerId } });
	await computerWhere("online", (c) => c.id === computerId && !c.pending && c.online);
	// The engine takes a moment longer than the link: until then the folder can't be opened or listed.
	let workspace;
	let engines;
	const end = Date.now() + 90_000;
	while (!engines?.length) {
		if (Date.now() > end) throw new Error("waited 90 s for the engine");
		engines = (await get(`/api/v3/agents/engines?computerId=${computerId}`)).items;
		if (!engines.length) await sleep(300);
	}
	const opened = await post("/api/v3/workspaces", {
		headers: { "content-type": "application/json" },
		data: { computerId, path: project },
	});
	workspace = await opened.json();

	// An agent computer also offers the user's chats its folders (the connector cerea-files), which
	// would make "cerea-files" ambiguous beside the computer a test connects. Off for chats.
	let files;
	const listed = Date.now() + 30_000;
	while (!files) {
		if (Date.now() > listed) throw new Error("waited 30 s for the computer's files connector");
		files = (await get("/api/v3/connectors?include=detail")).items.find((c) => c.computer?.id === computerId && c.computer?.server === "cerea-files");
		if (!files) await sleep(300);
	}
	await patch("/api/v3/connectors", { headers: { "content-type": "application/json" }, data: { id: files.id, enabled: false } });

	return { dir, computerId, workspaceId: workspace.id, folder: project, engineId: engines[0].id, engineVersion: engines[0].version, stop };
}
