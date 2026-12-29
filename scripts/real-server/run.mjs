// Runs a built Cerea with its e2e stand-ins (database, model, sign-in provider) and then the Swift
// opt-in tests against it, or the program named in CEREA_RUN (the app itself). Copy this folder's files into the root of a Cerea checkout that was built
// (`npm run build`), then there:
//
//     node --experimental-strip-types --no-warnings run.mjs [--agent] /path/to/cerea-app [swift test filter]
//
// With --agent the test user also has a confirmed computer that runs coding agents (agent.mjs).
// With --parity, a checkout that also holds a build made with APP_BASE=/chat (as build-chat/) is served
// a second time from it, for signing in with an address that leaves /chat out.
// With --parity a document service runs too:
// the checkout's real one when CEREA_DOCUMENTS_PYTHON names a Python that has it installed, else its
// stand-in (tests/mock-documents.ts), whose files are not real Office files.
//
// The app under test sits behind a small TCP proxy, so that a test can cut every open connection.
// A second server runs behind a TLS proxy with a self-signed certificate, which `swap` replaces.
// A control address lets the Swift test seed data and start a reply through the web's own routes.
// The model sits behind a proxy too: the mock can't answer with what a tool returned, `echo` can.
// With CEREA_GOTENBERG set, the server has a document converter too: the stand-in in gotenberg.mjs.
// Only processes started here are stopped.
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { createServer as tlsServer } from "node:tls";
import { execFileSync, spawn } from "node:child_process";
import { createServer as httpServer, request as httpRequest } from "node:http";
import { createConnection, createServer as tcpServer } from "node:net";
import { randomUUID } from "node:crypto";
import { MongoClient, ObjectId } from "mongodb";
import { chromium } from "playwright/test";
import config from "./playwright.config.ts";
import { E2E_MONGO_URL, MOCK_OPENAI_ORIGIN } from "./tests/fixtures.ts";
import { startMockOidc } from "./tests/mock-oidc.ts";

import { AGENT_MODEL, startAgentComputer } from "./agent.mjs";
import { startGotenberg } from "./gotenberg.mjs";
import { seedOpening, seedRealData } from "./real-data.mjs";
import { heaviest } from "./sample-top.mjs";

const args = process.argv.slice(2);
const withAgent = args.includes("--agent");
const withParity = args.includes("--parity");
const [appRepo, filter = "APIReal"] = args.filter((arg) => !["--agent", "--parity"].includes(arg));
const documentsPython = process.env.CEREA_DOCUMENTS_PYTHON;
if (!appRepo) throw new Error("say where the cerea-app checkout is");

// CEREA_REAL_PORT moves every port of this script, to run beside another one. The stand-ins' own are
// theirs: MOCK_OPENAI_PORT, E2E_MONGO_PORT, MOCK_DOCUMENTS_PORT.
const BASE = Number(process.env.CEREA_REAL_PORT ?? 5321);
const APP_PORT = BASE + 1;
const CONTROL_PORT = BASE + 2;
const origin = `http://127.0.0.1:${BASE}`; // the proxy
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

// The database's files: it leaves them behind when it is stopped, some 300 MB a run.
const databaseDir = mkdtempSync(`${tmpdir()}/cerea-db-`);
const removeDatabase = () => rmSync(databaseDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });

const sockets = new Set();
// The next request matching `lose` reaches the server, and its answer is thrown away.
let lose;
const proxy = tcpServer((client) => {
	const server = createConnection(APP_PORT, "127.0.0.1");
	let lost;
	client.on("data", (d) => {
		if (!lose || !lose.match.test(d.toString("latin1"))) return;
		[lost, lose] = [lose, undefined];
	});
	server.prependListener("data", () => {
		if (!lost) return;
		client.destroy();
		server.destroy();
		lost.done();
	});
	for (const [a, b] of [[client, server], [server, client]]) {
		sockets.add(a);
		a.pipe(b);
		a.on("error", () => b.destroy());
		a.on("close", () => (sockets.delete(a), b.destroy()));
	}
});

// The HTTPS way in: its own server process, as its public address is another.
const TLS_PORT = BASE + 122;
const TLS_APP_PORT = BASE + 3;
const CHAT_APP_PORT = BASE + 5;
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

// The way to the mock model. With `echo` on, a turn that has a tool's result is answered here, with
// that result as the reply; everything else goes to the mock as it is.
const MODEL_PORT = BASE + 4;
let echoing = false;
/** The newest result a tool gave since the last thing the user said. */
const toolResult = (messages) => {
	const after = messages.slice(messages.findLastIndex((m) => m.role === "user") + 1);
	const content = after.findLast((m) => m.role === "tool")?.content;
	if (content === undefined) return undefined;
	return Array.isArray(content) ? content.map((part) => part.text ?? "").join("") : String(content);
};
// A coding agent's calls come under /agent (the address galopin is told to use), so they are told
// apart from chats' calls: they have their own script (`agentScenario`) and are listed.
const agentCalls = [];
/** What the gateway says to galopin before any chat call. */
const agentFacts = {
	"/v1/billing/groups": { data: [{ id: "harness", name: "harness", is_default: true }] },
	"/v1/models": {
		object: "list",
		data: [{ id: AGENT_MODEL, object: "model", display_name: "Agent model", kind: "chat", context_window: 128000, max_output_tokens: 8192, supported_features: ["tools"], input_modalities: ["text"] }],
	},
};
const noteAgentCall = (path, body) => {
	const asked = JSON.parse(body.toString() || "{}");
	const last = asked.messages?.at(-1);
	agentCalls.push({
		path,
		model: asked.model,
		stream: asked.stream === true,
		tools: (asked.tools ?? []).map((tool) => ({ name: tool.function?.name, parameters: tool.function?.parameters })),
		lastRole: last?.role,
		lastContent: JSON.stringify(last?.content ?? null).slice(0, 4000),
	});
};
const model = httpServer(async (req, res) => {
	const chunks = [];
	for await (const chunk of req) chunks.push(chunk);
	const body = Buffer.concat(chunks);
	const agent = req.url.startsWith("/agent/");
	if (agent) {
		req.url = req.url.slice("/agent".length);
		const facts = req.method === "GET" && agentFacts[req.url.split("?")[0]];
		if (facts) {
			res.writeHead(200, { "content-type": "application/json" });
			res.end(JSON.stringify(facts));
			return;
		}
		if (req.method === "POST") noteAgentCall(req.url, body);
		// The mock keeps one script per conversation id: the agent's is its own.
		req.headers["chatui-conversation-id"] = "agent";
	}
	if (!agent && echoing && req.method === "POST" && req.url.endsWith("/chat/completions")) {
		const asked = JSON.parse(body.toString());
		const result = asked.stream ? toolResult(asked.messages ?? []) : undefined;
		if (result !== undefined) {
			const chunk = (delta, finish_reason = null) =>
				`data: ${JSON.stringify({ id: "chatcmpl-echo", object: "chat.completion.chunk", created: 0, model: asked.model, choices: [{ index: 0, delta, finish_reason }] })}\n\n`;
			res.writeHead(200, { "content-type": "text/event-stream" });
			res.end(chunk({ role: "assistant", content: `The tool returned: ${result}` }) + chunk({}, "stop") + "data: [DONE]\n\n");
			return;
		}
	}
	const upstream = httpRequest(new URL(req.url, MOCK_OPENAI_ORIGIN), { method: req.method, headers: req.headers }, (answer) => {
		res.writeHead(answer.statusCode, answer.headers);
		answer.pipe(res);
	});
	upstream.on("error", () => res.destroy());
	res.on("close", () => upstream.destroy());
	upstream.end(body);
});

const GOTENBERG_PORT = BASE + 6;
let gotenberg;

let oidc, browser, control, web, app, serve, computer, stopAgent;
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
const patch = async (path, options) => {
	const res = await web.request.patch(`http://127.0.0.1:${APP_PORT}${path}`, { ...options, headers: { origin, ...options.headers }, timeout: 30_000 });
	if (!res.ok()) throw new Error(`${path}: ${res.status()} ${(await res.text()).slice(0, 300)}`);
};
const get = async (path) => {
	const res = await web.request.get(`http://127.0.0.1:${APP_PORT}${path}`, { timeout: 30_000 });
	if (!res.ok()) throw new Error(`${path}: ${res.status()} ${(await res.text()).slice(0, 300)}`);
	const body = await res.json();
	return body.json ?? body;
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
let losses = 0;
// The app's `--opening` run: its two chats, made once for all its launches, and the samples taken.
let openingChats;
const samples = [];
const actions = {
	seed,
	/** The chats of real-data.mjs; needs CEREA_GOTENBERG for the Office files' previews. */
	realData: () => seedRealData({ db, create }),
	opening: () => (openingChats ??= seedOpening({ db, create })),
	/** Samples the main thread of the app under test for 5 s, every millisecond, and answers once
	 * `sample` runs. The text stays in `file`; the heaviest symbols go to this log. */
	async sample({ pid, file }) {
		const tool = spawn("/usr/bin/sample", [String(Number(pid)), "6", "1", "-file", file]);
		tool.on("error", (e) => console.log("sample:", e.message));
		tool.stderr.on("data", (d) => console.log("sample:", String(d).slice(0, 300)));
		const running = new Promise((r) => {
			for (const stream of [tool.stdout, tool.stderr]) stream.on("data", r);
		});
		samples.push(new Promise((r) => tool.on("close", r)).then(() => {
			console.log(existsSync(file) ? heaviest(readFileSync(file, "utf8"), file) : `run: no sample at ${file}`);
		}));
		// It may say nothing until it is done.
		await Promise.race([running, new Promise((r) => setTimeout(r, 1000))]);
		return {};
	},
	/** Makes the stand-in converter fail, or not, and says what it was asked to convert. */
	converter({ fail }) {
		if (!gotenberg) throw new Error("run without CEREA_GOTENBERG");
		if (fail !== undefined) gotenberg.state.fail = fail;
		return { asked: gotenberg.state.asked };
	},
	/** What the server says of a chat's reply, and how many asks it lists as open anywhere. */
	async waitingState({ id }) {
		const [chat, asks] = await Promise.all([get(`/api/v3/conversations/${id}`), get("/api/v3/approvals?limit=100")]);
		return { status: chat.reply?.status ?? "none", asks: asks.items.length };
	},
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
			sub: "s", iss: "i", backends: [], policy: {}, credentialState: "ok", createdAt: new Date(), updatedAt: new Date(),
		});
		return {};
	},
	/** Tool calls ask the user first. */
	async manual() {
		const user = await db.collection("users").findOne({ hfUserId: "core-1" });
		const set = await db.collection("settings").updateMany({ userId: user._id }, { $set: { toolApprovalPolicy: "manual" } });
		if (!set.matchedCount) await db.collection("settings").insertOne({ userId: user._id, toolApprovalPolicy: "manual" });
		return {};
	},
	/** Another user of this server, who can be shared with. */
	async otherUser({ email }) {
		await db.collection("users").insertOne({
			_id: new ObjectId(), hfUserId: `other-${randomUUID()}`, name: "Friend", username: "friend", email,
			avatarUrl: "", createdAt: new Date(), updatedAt: new Date(),
		});
		return {};
	},
	/** The reply after a tool call is what the tool returned. */
	echo({ on }) {
		echoing = on;
		return {};
	},
	/** The user's computers and connectors, as the web has them. */
	computers: () => get("/api/v3/computers"),
	connectors: () => get("/api/v3/connectors?include=detail"),
	/** The user's Confirm of a computer with coding agents, which only the web interface can give. */
	confirmComputer: async ({ id }) => {
		await post("/api/v3/computers/confirm", { headers: { "content-type": "application/json" }, data: { id } });
		return {};
	},
	/** What the mock model answers next. */
	async scenario({ key, scenario: value }) {
		await scenario(key, value);
		return {};
	},
	/** The computer that runs coding agents (--agent). */
	agent() {
		if (!computer) throw new Error("run without --agent");
		const { computerId, workspaceId, folder, engineId, engineVersion } = computer;
		return { computerId, workspaceId, folder, engineId, engineVersion, model: AGENT_MODEL };
	},
	/** What the model answers the coding agent next (the mock's script, tool calls included, which
	 * are made once per script), whatever chats are told. */
	async agentScenario({ scenario: value }) {
		await scenario("agent", { nonStreamContent: "Agent session", finishReason: "stop", toolCallsOnce: true, ...value });
		return {};
	},
	/** The agent's model calls so far, oldest first. */
	agentRequests: () => ({ items: agentCalls }),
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
		await new Promise((r) => proxy.listen(BASE, "127.0.0.1", r));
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
	/** Loses the answer to the next request whose first line matches `request`: the server has done
	 * what was asked and the app does not hear of it. With `down` the server can't be reached after. */
	lose({ request, down }) {
		lose = {
			match: new RegExp(request),
			done: () => {
				losses++;
				if (down) void actions.down();
			},
		};
		return {};
	},
	/** How many answers `lose` has thrown away. */
	losses: () => ({ count: losses }),
	/** Breaks every connection of the app's, as a lost network does. */
	cut() {
		const count = sockets.size / 2;
		for (const socket of sockets) socket.destroy();
		return { cut: count };
	},
};

// Interrupted: the agent's computer runs in its own process group, which a signal to this one's does
// not reach. Ending the program under test leads to the usual end below; before there is one, only
// what was started is ended here.
let test;
for (const [signal, status] of [["SIGINT", 130], ["SIGTERM", 143], ["SIGHUP", 129]]) {
	process.on(signal, async () => {
		if (test) return void test.kill(signal);
		await stopAgent?.();
		for (const child of children) child.kill("SIGTERM");
		rmSync(certificates, { recursive: true, force: true });
		removeDatabase();
		process.exit(status);
	});
}

try {
	const env = [config.webServer].flat().find((s) => s?.env?.MONGODB_DB_NAME).env;
	const node = ["--experimental-strip-types", "--no-warnings"];
	start(process.execPath, [...node, "tests/fixtures.ts"], { ...process.env, TMPDIR: databaseDir });
	const dbEnd = Date.now() + 120_000;
	while (!output.join("").includes("[e2e-db] listening on")) {
		if (Date.now() > dbEnd) throw new Error("no database: " + output.join("").slice(-2000));
		await new Promise((r) => setTimeout(r, 100));
	}
	start(process.execPath, [...node, "tests/mock-openai.ts"]);
	await until(`${MOCK_OPENAI_ORIGIN}/__control/health`);
	if (withParity) {
		if (documentsPython) {
			const at = new URL(env.CHAT_DOCUMENTS_URL);
			start(documentsPython, ["-m", "cerea_documents"], {
				...process.env,
				CEREA_DOCUMENTS_HOST: at.hostname, CEREA_DOCUMENTS_PORT: at.port,
				CEREA_DOCUMENTS_SECRET: env.CHAT_DOCUMENTS_SECRET, CEREA_DOCUMENTS_LOG_LEVEL: "WARNING",
			});
		} else {
			start(process.execPath, [...node, "tests/mock-documents.ts"]);
		}
		// The documents service answers only with the secret; any answer means it listens.
		const end = Date.now() + 60_000;
		while (!(await fetch(env.CHAT_DOCUMENTS_URL).then(() => true, () => false))) {
			if (Date.now() > end) throw new Error("no document service: " + output.join("").slice(-2000));
			await new Promise((r) => setTimeout(r, 200));
		}
	}
	oidc = await startMockOidc(0, { browser: { sub: "core-1", name: "Core Tester", email: "core@example.org" } });
	const database = `api-real-${Date.now()}`;
	// The port the database took: another one when the usual port is still busy.
	const mongo = output.join("").match(/\[e2e-db\] listening on (mongodb:\/\/\S+?)\/?\s/)?.[1] ?? E2E_MONGO_URL;
	mongoClient = await new MongoClient(mongo, { directConnection: true }).connect();
	db = mongoClient.db(database);
	const server = (port, publicOrigin, entry = "server.js") =>
		start(process.execPath, [entry], {
			...process.env, ...env,
			HOST: "127.0.0.1", PORT: String(port), PUBLIC_ORIGIN: publicOrigin, ORIGIN: publicOrigin,
			MONGODB_URL: mongo, MONGODB_DB_NAME: database,
			COOKIE_NAME: "api-real",
			OPENID_CLIENT_ID: "cerea-e2e", OPENID_CLIENT_SECRET: "cerea-e2e-secret",
			OPENAI_BASE_URL: `http://127.0.0.1:${MODEL_PORT}${new URL(env.OPENAI_BASE_URL).pathname}`,
			// A computer pairs with the same stand-in provider, whose tokens are for the client that asked.
			CODE_MACHINE_ISSUER: oidc.issuer, CODE_MACHINE_AUDIENCE: "opencode-enrollment",
			// Where galopin is told to send its agent's model calls.
			...(withAgent ? { CODE_GATEWAY_ORIGIN: `http://127.0.0.1:${MODEL_PORT}/agent` } : {}),
			OPENID_PROVIDER_URL: oidc.issuer, OPENID_SCOPES: "openid profile email", OPENID_NAME_CLAIM: "name",
			CHAT_SECRET_KEY: "app-sign-in-e2e-secret-key",
			...(gotenberg ? { CHAT_GOTENBERG_URL: `http://127.0.0.1:${GOTENBERG_PORT}` } : {}),
		});
	await new Promise((r) => model.listen(MODEL_PORT, "127.0.0.1", r));
	if (process.env.CEREA_GOTENBERG) gotenberg = await startGotenberg(GOTENBERG_PORT);
	serve = () => (app = server(APP_PORT, origin));
	serve();
	let chatOrigin = "";
	if (withParity && existsSync("build-chat/handler.js")) {
		// Beside server.js, so that it finds the same modules; taken away when the run ends.
		writeFileSync("server-chat.js", readFileSync("server.js", "utf8").replaceAll("./build/", "./build-chat/"));
		server(CHAT_APP_PORT, `http://127.0.0.1:${CHAT_APP_PORT}`, "server-chat.js");
		await until(`http://127.0.0.1:${CHAT_APP_PORT}/chat/healthcheck`);
		chatOrigin = `http://127.0.0.1:${CHAT_APP_PORT}`;
	}
	if (process.env.CEREA_TLS) {
		server(TLS_APP_PORT, tlsOrigin);
		await listenSecure("first");
		await until(`http://127.0.0.1:${TLS_APP_PORT}/healthcheck`);
	}
	await new Promise((r) => proxy.listen(BASE, "127.0.0.1", r));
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
	await new Promise((r) => control.listen(CONTROL_PORT, "127.0.0.1", r));

	if (withAgent) {
		await actions.agentScenario({ scenario: { content: ["Hello from ", "the agent."] } });
		computer = await startAgentComputer({ origin, get, post, patch, output, onStop: (stop) => (stopAgent = stop) });
		console.log(`run: a computer with opencode ${computer.engineVersion} is paired and confirmed, folder ${computer.folder}`);
	}

	const [program, programArgs] = process.env.CEREA_RUN
		? ["/bin/sh", ["-c", process.env.CEREA_RUN]]
		: [process.env.SWIFT ?? "/opt/swift/usr/bin/swift", ["test", "--package-path", `${appRepo}/Core`, "--filter", filter]];
	test = spawn(program, programArgs,
		{
			env: {
				...process.env,
				CEREA_API_SERVER: origin,
				CEREA_API_CONTROL: `http://127.0.0.1:${CONTROL_PORT}`,
				...(withParity ? { CEREA_API_DOCUMENTS: documentsPython ? "real" : "stand-in", ...(chatOrigin ? { CEREA_API_CHAT: chatOrigin } : {}) } : {}),
				CEREA_SIGNIN_BROWSER: new URL("./drive.mjs", import.meta.url).pathname,
				...(computer
					? {
							CEREA_AGENT_COMPUTER: computer.computerId,
							CEREA_AGENT_WORKSPACE: computer.workspaceId,
							CEREA_AGENT_FOLDER: computer.folder,
							CEREA_AGENT_ENGINE: computer.engineId,
						}
					: {}),
			},
			stdio: "inherit",
		});
	children.push(test);
	code = await new Promise((r) => test.on("exit", (status) => r(status ?? 1)));
	await Promise.race([Promise.all(samples), new Promise((r) => setTimeout(r, 120_000))]);
} catch (error) {
	console.error(String(error), output.join("").slice(-3000));
} finally {
	rmSync("server-chat.js", { force: true });
	// The computer first, while the server it talks to is still up.
	await stopAgent?.();
	// What the server and its helpers said, for a failed walk.
	if (process.env.CEREA_SERVER_LOG) writeFileSync(process.env.CEREA_SERVER_LOG, output.join(""));
	await Promise.race([Promise.all(replies), new Promise((r) => setTimeout(r, 20_000))]);
	await browser?.close();
	await mongoClient?.close();
	control?.close();
	proxy.close();
	model.close();
	model.closeAllConnections();
	gotenberg?.server.close();
	gotenberg?.server.closeAllConnections();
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
	removeDatabase();
}
process.exit(code);
