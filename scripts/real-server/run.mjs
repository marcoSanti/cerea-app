// Runs a built Cerea with its e2e stand-ins (database, model, sign-in provider) and then the Swift
// opt-in tests against it, or the program named in CEREA_RUN (the app itself). Copy this folder's files into the root of a Cerea checkout that was built
// (`npm run build`), then there:
//
//     node --experimental-strip-types --no-warnings run.mjs /path/to/cerea-app [swift test filter]
//
// The app under test sits behind a small TCP proxy, so that a test can cut every open connection.
// A second server runs behind a TLS proxy with a self-signed certificate, which `swap` replaces.
// A control address lets the Swift test seed data and start a reply through the web's own routes.
// Only processes started here are stopped.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { createServer as tlsServer } from "node:tls";
import { execFileSync, spawn } from "node:child_process";
import { createServer as httpServer } from "node:http";
import { createConnection, createServer as tcpServer } from "node:net";
import { randomUUID } from "node:crypto";
import { MongoClient, ObjectId } from "mongodb";
import { chromium } from "playwright/test";
import config from "./playwright.config.ts";
import { E2E_MONGO_URL, MOCK_OPENAI_ORIGIN } from "./tests/fixtures.ts";
import { startMockOidc } from "./tests/mock-oidc.ts";

const [, , appRepo, filter = "APIReal"] = process.argv;
if (!appRepo) throw new Error("say where the cerea-app checkout is");

const APP_PORT = 5322;
const origin = "http://127.0.0.1:5321"; // the proxy
const children = [];
const output = [];
const start = (cmd, args, env = process.env) => {
	const child = spawn(cmd, args, { env, stdio: ["ignore", "pipe", "pipe"] });
	child.stdout.on("data", (d) => output.push(d.toString()));
	child.stderr.on("data", (d) => output.push(d.toString()));
	children.push(child);
	return child;
};
const until = async (url) => {
	const end = Date.now() + 120_000;
	while (Date.now() < end) {
		if (await fetch(url).then((r) => r.ok, () => false)) return;
		await new Promise((r) => setTimeout(r, 200));
	}
	throw new Error(`not up: ${url}\n${output.join("").slice(-3000)}`);
};

const sockets = new Set();
const proxy = tcpServer((client) => {
	const server = createConnection(APP_PORT, "127.0.0.1");
	for (const [a, b] of [[client, server], [server, client]]) {
		sockets.add(a);
		a.pipe(b);
		a.on("error", () => b.destroy());
		a.on("close", () => (sockets.delete(a), b.destroy()));
	}
});

// The HTTPS way in: its own server process, as its public address is another.
const TLS_PORT = 5443;
const TLS_APP_PORT = 5324;
const tlsOrigin = `https://127.0.0.1:${TLS_PORT}`;
const certificates = mkdtempSync(`${tmpdir()}/cerea-tls-`);
const certificate = (name) => {
	const [key, cert] = [`${certificates}/${name}.key`, `${certificates}/${name}.pem`];
	execFileSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj", "/CN=127.0.0.1",
		"-addext", "subjectAltName=IP:127.0.0.1", "-keyout", key, "-out", cert], { stdio: "ignore" });
	return { key: readFileSync(key), cert: readFileSync(cert) };
};
const tlsSockets = new Set();
let secure;
/** A new server each time, so that no TLS session of the old certificate is resumed. */
const listenSecure = async (name) => {
	secure = tlsServer(certificate(name), (client) => {
		const server = createConnection(TLS_APP_PORT, "127.0.0.1");
		for (const [a, b] of [[client, server], [server, client]]) {
			tlsSockets.add(a);
			a.pipe(b);
			a.on("error", () => b.destroy());
			a.on("close", () => (tlsSockets.delete(a), b.destroy()));
		}
	});
	// A client that turns the certificate down ends the handshake.
	secure.on("tlsClientError", () => {});
	await new Promise((r) => secure.listen(TLS_PORT, "127.0.0.1", r));
};
const closeSecure = async () => {
	if (!secure?.listening) return;
	const closed = new Promise((r) => secure.close(r));
	for (const socket of tlsSockets) socket.destroy();
	await closed;
};

let oidc, browser, control, web, app, serve;
let mongoClient, db;
let code = 1;

// Past the proxy: cutting the app's connections must not abort the web's send.
const post = async (path, options) => {
	const res = await web.request.post(`http://127.0.0.1:${APP_PORT}${path}`, {
		...options,
		headers: { origin, ...options.headers },
		timeout: 120_000,
	});
	if (!res.ok()) throw new Error(`${path}: ${res.status()} ${(await res.text()).slice(0, 300)}`);
	return res;
};
const scenario = async (key, value) => {
	await fetch(`${MOCK_OPENAI_ORIGIN}/__control/scenario`, {
		method: "POST",
		body: JSON.stringify({ key, scenario: value }),
	});
};
/** The web's send; resolves when the whole reply has been streamed. Files travel as the page sends
 * them: parts named `base64;name`, holding base64. */
const send = (conversationId, data, files = []) => {
	const form = new FormData();
	form.append("data", JSON.stringify(data));
	for (const file of files) {
		form.append("files", new File([file.bytes.toString("base64")], `base64;${file.name}`, { type: file.mime }));
	}
	return post(`/conversation/${conversationId}`, { multipart: form }).then((r) => r.text());
};

const create = async (model = "test-org/test-model") => {
	const res = await post("/conversation", { headers: { "content-type": "application/json" }, data: { model } });
	const { conversationId } = await res.json();
	const page = await web.request.get(`http://127.0.0.1:${APP_PORT}/api/v2/conversations/${conversationId}`);
	const body = await page.json();
	const conv = body.json ?? body;
	const root = conv.rootMessageId ?? conv.messages?.find((m) => m.from === "system")?.id;
	if (!root) throw new Error(`no root message: ${JSON.stringify(body).slice(0, 300)}`);
	return { conversationId, root };
};

/** Chats as a person would have: several turns, a second answer, a file and an image. */
async function seed() {
	const content = (text) => ({ content: [text], finishReason: "stop" });
	await scenario("default", { content: ["Seeded ", "answer."], nonStreamContent: "Seeded title", finishReason: "stop" });
	const main = await create();
	let parent = main.root;
	const turns = [];
	for (let i = 1; i <= 3; i++) {
		const [userMessageId, assistantMessageId] = [randomUUID(), randomUUID()];
		await scenario(main.conversationId, content(`Answer number ${i} about marmalade.`));
		await send(main.conversationId, { inputs: `Question number ${i}`, id: parent, userMessageId, assistantMessageId });
		turns.push({ userMessageId, assistantMessageId });
		parent = assistantMessageId;
	}
	// A second answer to the last question.
	const again = randomUUID();
	await scenario(main.conversationId, content("Another answer about marmalade."));
	await send(main.conversationId, { id: turns[2].assistantMessageId, is_retry: true, assistantMessageId: again });

	const filed = await create();
	const text = Array.from({ length: 400 }, (_, i) => `line ${i} of the notes\n`).join("");
	const png =
		"iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEklEQVR4nGP4z8CAFWEXHbQSACj/P8Fu7N9hAAAAAElFTkSuQmCC";
	await send(filed.conversationId, { inputs: "Here are my notes and a picture", id: filed.root }, [
		{ name: "notes.txt", mime: "text/plain", bytes: Buffer.from(text) },
		{ name: "dot.png", mime: "image/png", bytes: Buffer.from(png, "base64") },
	]);

	const tagged = await create("test-org/artifact-tags");
	await scenario(tagged.conversationId, {
		reasoning: ["Let me ", "think."],
		reasoningField: "reasoning",
		content: ["Here it is:\n\n", '<artifact identifier="a1" type="code" language="python" title="Hi">', "\nprint('hi')\n", "</artifact>", "\n\nDone."],
		finishReason: "stop",
	});
	await send(tagged.conversationId, { inputs: "Make an artifact", id: tagged.root });

	const spare = [];
	for (let i = 0; i < 3; i++) {
		const chat = await create();
		await send(chat.conversationId, { inputs: `Spare chat ${i}`, id: chat.root });
		spare.push(chat.conversationId);
	}
	// A project to move chats into; the app cannot make one.
	const user = await db.collection("users").findOne({ hfUserId: "core-1" });
	const project = new ObjectId();
	await db.collection("projects").insertOne({
		_id: project, userId: user._id, name: "Kitchen", instructions: "", knowledgeBaseIds: [],
		indexPastChats: false, retrievalLimit: 6, shares: [], createdAt: new Date(), updatedAt: new Date(),
	});

	return { project: project.toString(), main: main.conversationId, filed: filed.conversationId, tagged: tagged.conversationId, spare, again, turns, notesBytes: Buffer.byteLength(text) };
}

const replies = [];
const actions = {
	seed,
	/** Starts a slow reply through the web and answers at once. */
	async reply({ conversationId, parentId }) {
		const [userMessageId, assistantMessageId] = [randomUUID(), randomUUID()];
		await scenario(conversationId, {
			reasoning: ["Thinking ", "slowly. "],
			reasoningField: "reasoning",
			content: Array.from({ length: 80 }, (_, i) => `tok-${i} è `),
			chunkDelayMs: 80,
			finishReason: "stop",
		});
		const sent = send(conversationId, { inputs: "Tell me slowly", id: parentId, userMessageId, assistantMessageId });
		replies.push(sent.catch((error) => console.error("run: the web send failed", String(error))));
		return { userMessageId, assistantMessageId, text: Array.from({ length: 80 }, (_, i) => `tok-${i} è `).join("") };
	},
	/** Makes the model's `agent_start` call ask the user first: manual approvals and a paired device
	 * that no machine answers. */
	async approvals() {
		const user = await db.collection("users").findOne({ hfUserId: "core-1" });
		const set = await db.collection("settings").updateMany({ userId: user._id }, { $set: { toolApprovalPolicy: "manual" } });
		if (!set.matchedCount) await db.collection("settings").insertOne({ userId: user._id, toolApprovalPolicy: "manual" });
		await db.collection("codeDevices").insertOne({
			_id: new ObjectId(), userId: user._id, machineId: `m-${randomUUID()}`, name: "a-paired-box", status: "paired",
			sub: "s", iss: "i", backends: [], policy: {}, credentialState: "ok", createdAt: new Date(),
		});
		return {};
	},
	/** What the mock model answers next. */
	async scenario({ key, scenario: value }) {
		await scenario(key, value);
		return {};
	},
	/** The TLS proxy comes back with another certificate. */
	async swap() {
		await closeSecure();
		await listenSecure("second");
		return {};
	},
	async release() {
		await fetch(`${MOCK_OPENAI_ORIGIN}/__control/release`, { method: "POST" });
		return {};
	},
	/** The server can't be reached until `up`. */
	async down() {
		for (const socket of sockets) socket.destroy();
		await new Promise((r) => proxy.close(r));
		return {};
	},
	async up() {
		await new Promise((r) => proxy.listen(5321, "127.0.0.1", r));
		return {};
	},
	/** Stops the server process and starts it again on the same database. */
	async restart() {
		const gone = new Promise((r) => app.once("exit", r));
		app.kill("SIGKILL");
		await gone;
		for (const socket of sockets) socket.destroy();
		serve();
		await until(`http://127.0.0.1:${APP_PORT}/healthcheck`);
		return {};
	},
	/** Breaks every connection of the app's, as a lost network does. */
	cut() {
		const count = sockets.size / 2;
		for (const socket of sockets) socket.destroy();
		return { cut: count };
	},
};

try {
	const env = [config.webServer].flat().find((s) => s?.env?.MONGODB_DB_NAME).env;
	const node = ["--experimental-strip-types", "--no-warnings"];
	start(process.execPath, [...node, "tests/fixtures.ts"]);
	const dbEnd = Date.now() + 120_000;
	while (!output.join("").includes("[e2e-db] listening on")) {
		if (Date.now() > dbEnd) throw new Error("no database: " + output.join("").slice(-2000));
		await new Promise((r) => setTimeout(r, 100));
	}
	start(process.execPath, [...node, "tests/mock-openai.ts"]);
	await until(`${MOCK_OPENAI_ORIGIN}/__control/health`);
	oidc = await startMockOidc(0, { browser: { sub: "core-1", name: "Core Tester", email: "core@example.org" } });
	const database = `api-real-${Date.now()}`;
	// The port the database took: another one when the usual port is still busy.
	const mongo = output.join("").match(/\[e2e-db\] listening on (mongodb:\/\/\S+?)\/?\s/)?.[1] ?? E2E_MONGO_URL;
	mongoClient = await new MongoClient(mongo, { directConnection: true }).connect();
	db = mongoClient.db(database);
	const server = (port, publicOrigin) =>
		start(process.execPath, ["server.js"], {
			...process.env, ...env,
			HOST: "127.0.0.1", PORT: String(port), PUBLIC_ORIGIN: publicOrigin, ORIGIN: publicOrigin,
			MONGODB_URL: mongo, MONGODB_DB_NAME: database,
			COOKIE_NAME: "api-real",
			OPENID_CLIENT_ID: "cerea-e2e", OPENID_CLIENT_SECRET: "cerea-e2e-secret",
			OPENID_PROVIDER_URL: oidc.issuer, OPENID_SCOPES: "openid profile email", OPENID_NAME_CLAIM: "name",
			CHAT_SECRET_KEY: "app-sign-in-e2e-secret-key",
		});
	serve = () => (app = server(APP_PORT, origin));
	serve();
	if (process.env.CEREA_TLS) {
		server(TLS_APP_PORT, tlsOrigin);
		await listenSecure("first");
		await until(`http://127.0.0.1:${TLS_APP_PORT}/healthcheck`);
	}
	await new Promise((r) => proxy.listen(5321, "127.0.0.1", r));
	await until(`${origin}/healthcheck`);
	console.log("run: Cerea is up at", origin);

	// The user's own web session, for seeding and sending.
	browser = await chromium.launch(
		(process.env.CHROMIUM ?? "/opt/pw-browsers/chromium") ? { executablePath: process.env.CHROMIUM ?? "/opt/pw-browsers/chromium" } : {},
	);
	web = await (await browser.newContext()).newPage();
	await web.goto(`${origin}/login?next=/`);
	await web.getByRole("button", { name: "Sign in", exact: true }).click();
	await web.waitForURL((url) => url.origin === origin && url.pathname === "/", { timeout: 30_000 });
	console.log("run: web session signed in");

	control = httpServer(async (req, res) => {
		let body = "";
		for await (const chunk of req) body += chunk;
		try {
			const result = await actions[req.url.slice(1)](body ? JSON.parse(body) : {});
			res.end(JSON.stringify(result));
		} catch (error) {
			console.error("run:", String(error));
			res.statusCode = 500;
			res.end("{}");
		}
	});
	await new Promise((r) => control.listen(5323, "127.0.0.1", r));

	const [program, args] = process.env.CEREA_RUN
		? ["/bin/sh", ["-c", process.env.CEREA_RUN]]
		: [process.env.SWIFT ?? "/opt/swift/usr/bin/swift", ["test", "--package-path", `${appRepo}/Core`, "--filter", filter]];
	const test = spawn(program, args,
		{
			env: {
				...process.env,
				CEREA_API_SERVER: origin,
				CEREA_API_CONTROL: "http://127.0.0.1:5323",
				CEREA_SIGNIN_BROWSER: new URL("./drive.mjs", import.meta.url).pathname,
			},
			stdio: "inherit",
		});
	children.push(test);
	code = await new Promise((r) => test.on("exit", r));
} catch (error) {
	console.error(String(error), output.join("").slice(-3000));
} finally {
	// What the server and its helpers said, for a failed walk.
	if (process.env.CEREA_SERVER_LOG) writeFileSync(process.env.CEREA_SERVER_LOG, output.join(""));
	await Promise.race([Promise.all(replies), new Promise((r) => setTimeout(r, 20_000))]);
	await browser?.close();
	await mongoClient?.close();
	control?.close();
	proxy.close();
	for (const socket of sockets) socket.destroy();
	await closeSecure();
	rmSync(certificates, { recursive: true, force: true });
	// Only what this script started.
	for (const child of children.reverse()) {
		if (child.exitCode !== null || child.signalCode !== null) continue;
		const gone = new Promise((r) => child.once("exit", r));
		child.kill("SIGTERM");
		const force = setTimeout(() => child.kill("SIGKILL"), 5000);
		await gone;
		clearTimeout(force);
	}
	await oidc?.close();
}
process.exit(code);
