// Proves `run.mjs --agent` with the public API as an app uses it: sign in with PKCE, then computers,
// folders, a session, messages, the event stream, approvals, changes, stop, delete. Run it as
//
//     CEREA_RUN="node agent-check.mjs" node ... run.mjs --agent /path/to/cerea-app
//
// With RECORD=<folder> it also writes the stream of each step there, as received, with the temporary
// folder's path replaced (docs/mac-app.md, "A computer with a coding agent").
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { hostname } from "node:os";
import { dirname, join } from "node:path";

const server = process.env.CEREA_API_SERVER;
const control = process.env.CEREA_API_CONTROL;
const record = process.env.RECORD;
const started = Date.now();
const step = (what) => console.log(`check: ${((Date.now() - started) / 1000).toFixed(1).padStart(5)} s  ${what}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const tell = async (action, body = {}) => {
	const res = await fetch(`${control}/${action}`, { method: "POST", body: JSON.stringify(body) });
	assert.equal(res.status, 200, action);
	return res.json();
};
const scenario = (value) => tell("agentScenario", { scenario: value });

/** The app's sign-in, the stand-in browser answering. */
async function signIn() {
	const found = await (await fetch(`${server}/api/v3/discovery`)).json();
	const at = (path) => new URL(path, `${server}/`).href;
	const listener = createServer();
	await new Promise((r) => listener.listen(0, "127.0.0.1", r));
	const redirect = `http://127.0.0.1:${listener.address().port}/callback`;
	const verifier = randomBytes(32).toString("base64url");
	const client = "Cerea core test"; // the name drive.mjs expects on the consent page
	const url = new URL(at(found.signIn.authorize));
	url.search = new URLSearchParams({
		response_type: "code", client_id: client, device_name: "Test computer", redirect_uri: redirect,
		state: randomBytes(16).toString("base64url"), code_challenge_method: "S256",
		code_challenge: createHash("sha256").update(verifier).digest("base64url"),
	});
	const back = new Promise((r) => listener.once("request", (req, res) => (res.end("You can close this window."), r(new URL(req.url, redirect)))));
	const browser = spawn(process.execPath, [process.env.CEREA_SIGNIN_BROWSER, url.href], { stdio: "ignore" });
	const gone = new Promise((r) => browser.once("exit", r));
	const answer = await Promise.race([back, gone.then((code) => sleep(2000).then(() => Promise.reject(new Error(`sign-in browser ended: ${code}`))))]);
	const tokens = await (await fetch(at(found.signIn.token), {
		method: "POST",
		body: new URLSearchParams({ grant_type: "authorization_code", code: answer.searchParams.get("code"), client_id: client, redirect_uri: redirect, code_verifier: verifier }),
	})).json();
	await gone;
	listener.close();
	const headers = { authorization: `Bearer ${tokens.access_token}` };
	const address = (path) => at(`${found.apiBasePath}/${path}`);
	const call = async (method, path, body) => {
		const res = await fetch(address(path), {
			method,
			headers: { ...headers, ...(body ? { "content-type": "application/json" } : {}) },
			body: body && JSON.stringify(body),
		});
		const text = await res.text();
		if (!res.ok) throw new Error(`${method} ${path}: ${res.status} ${text.slice(0, 500)}`);
		return text ? JSON.parse(text) : undefined;
	};
	return { headers, address, get: (p) => call("GET", p), post: (p, b) => call("POST", p, b), del: (p) => call("DELETE", p) };
}

/** One connection to GET /agents/events: the text as received, and its events. */
async function follow(api, query, lastEventId) {
	const abort = new AbortController();
	const res = await fetch(api.address(`agents/events?${query}`), {
		headers: { ...api.headers, accept: "text/event-stream", ...(lastEventId ? { "last-event-id": lastEventId } : {}) },
		signal: abort.signal,
	});
	assert.equal(res.status, 200, "the stream opens");
	const stream = { raw: "", events: [], lastEventId: lastEventId ?? null, ended: false };
	let rest = "";
	const reading = (async () => {
		const decoder = new TextDecoder();
		for await (const chunk of res.body) {
			const text = decoder.decode(chunk, { stream: true });
			stream.raw += text;
			rest += text;
			let end;
			while ((end = rest.indexOf("\n\n")) >= 0) {
				const lines = rest.slice(0, end).split("\n");
				rest = rest.slice(end + 2);
				const field = (name) => lines.filter((l) => l.startsWith(`${name}:`)).map((l) => l.slice(name.length + 1).replace(/^ /, ""));
				const data = field("data").join("\n");
				const id = field("id")[0];
				if (id !== undefined) stream.lastEventId = id;
				if (data) stream.events.push({ event: field("event")[0] ?? "message", id, data: JSON.parse(data) });
			}
		}
	})().catch((error) => {
		if (!abort.signal.aborted) stream.failed = error;
	}).finally(() => (stream.ended = true));
	let seen = 0;
	/** The first event from where the last wait ended that passes. */
	stream.until = async (what, check, seconds = 60) => {
		const end = Date.now() + seconds * 1000;
		for (;;) {
			while (seen < stream.events.length) {
				const event = stream.events[seen++];
				if (check(event)) return event;
			}
			if (stream.ended || Date.now() > end) {
				throw new Error(`no ${what}; got ${JSON.stringify(stream.events.slice(-8)).slice(0, 2000)}`);
			}
			await sleep(20);
		}
	};
	stream.close = async () => {
		abort.abort();
		await reading;
	};
	return stream;
}

const finished = (e) => e.event === "state" && ["done", "failed"].includes(e.data.state);
/** The turn's last events (a part's end) may come just after `done`. */
const done = async (stream, seconds) => {
	const event = await stream.until("done", finished, seconds);
	await sleep(700);
	return event;
};
/** The text parts of the stream so far, folded just far enough for these checks. */
const textOf = (events) => events.map((e) => (e.event === "partDelta" ? e.data.text : e.event === "message" ? e.data.message.parts.filter((p) => p.type === "text").map((p) => p.text).join("") : "")).join("");

const api = await signIn();
step("signed in as an app");
const agent = await tell("agent");

const computers = (await api.get("computers?include=agents")).items;
const computer = computers.find((c) => c.id === agent.computerId);
assert.ok(computer && computer.online && !computer.pending && computer.agents.used, JSON.stringify(computers));
const folders = (await api.get(`workspaces?computerId=${computer.id}`)).items;
const folder = folders.find((f) => f.id === agent.workspaceId);
assert.equal(folder?.path, agent.folder);
assert.equal(folder.isGitRepo, true);
const engines = (await api.get(`agents/engines?computerId=${computer.id}`)).items;
assert.equal(engines[0].id, "opencode");
const of = `computerId=${computer.id}&engineId=opencode&workspaceId=${folder.id}`;
const models = (await api.get(`agents/engines/models?${of}`)).items;
const modes = (await api.get(`agents/engines/modes?${of}`)).items;
assert.ok(models.length && modes.some((m) => m.id === "build"));
step(`computer "${computer.name}" online, folder listed, opencode ${engines[0].version}, models ${models.map((m) => m.id)}`);

const newSession = async (title) => (await api.post("agents", { computerId: computer.id, workspaceId: folder.id, engineId: "opencode", modeId: "build", title })).agent;
const session = await newSession("Harness check");
const query = `computerId=${computer.id}&agentId=${session.id}`;
const send = (text) => api.post("agents/messages", { computerId: computer.id, agentId: session.id, text, pasted: false });
const fixtures = {};
const answers = {};
let stream = await follow(api, query);
/** The part of the current connection's text that came after `from`. */
const keep = (name, from = 0) => (fixtures[name] = stream.raw.slice(from));
await stream.until("ready", (e) => e.event === "ready");
await stream.until("caughtUp", (e) => e.event === "caughtUp");
keep("open");
step(`session started (${session.permissions}), stream caught up`);

// A reply in text.
await scenario({ content: ["The folder holds ", "a README ", "and greet.py."] });
let from = stream.raw.length;
await send("What is in this folder?");
await done(stream);
assert.match(textOf(stream.events), /README/);
keep("reply", from);
step("text reply followed to done");

const toolCall = (id, name, args) => ({ toolCalls: [{ id, name, arguments: JSON.stringify(args) }], finishReason: "tool_calls" });
/** Sends, waits for the open approval, reads it, accepts it, waits for the end. */
const asked = async (name, text) => {
	from = stream.raw.length;
	await send(text);
	const event = await stream.until("an open approval", (e) => e.event === "approval" && e.data.approval.state === "open");
	const list = (await api.get(`agents/approvals?computerId=${computer.id}`)).items;
	const card = list.find((a) => a.id === event.data.approval.id && a.agentId === session.id);
	assert.ok(card, `the approval is listed: ${JSON.stringify(list)}`);
	answers[name] = card;
	// "Allow once": nothing is remembered, so a later step asks again.
	const accept = card.actions.find((a) => a.action === "accept" && a.content?.scope === "once");
	assert.ok(accept, JSON.stringify(card.actions));
	await api.post("agents/approvals", { computerId: computer.id, agentId: card.agentId, id: card.id, action: accept.action, content: accept.content });
	await done(stream);
	keep(name, from);
	return card;
};

// A file edit that asks.
const file = join(agent.folder, "greet.py");
await scenario({ ...toolCall("call_edit", "edit", { path: file, oldString: '"Hello, "', newString: '"Good day, "' }), content: ["I changed ", "the greeting."] });
const card = await asked("edit-approval", "Change the greeting to Good day");
assert.match(readFileSync(file, "utf8"), /Good day, /);
step(`edit asked ("${card.title}"), accepted, greet.py changed`);

const messages = (await api.get(`agents/messages?${query}`)).items;
const lastAsked = messages.findLast((m) => m.role === "user");
for (const scope of ["turn", "session", "uncommitted"]) {
	const changes = await api.get(`agents/changes?${query}&scope=${scope}${scope === "turn" ? `&messageId=${lastAsked.id}` : ""}`);
	answers[`changes-${scope}`] = changes;
	const changed = changes.files.find((f) => f.path === "greet.py");
	assert.ok(changed?.newText.includes("Good day, ") && changed.oldText.includes("Hello, "), `${scope}: ${JSON.stringify(changes)}`);
	step(`changes of the ${scope}: ${changes.files.map((f) => `${f.status ?? "?"} ${f.path}`)} (source ${changes.source}, covers ${changes.scope})`);
}

// A shell command that asks.
await scenario({ ...toolCall("call_shell", "shell", { command: "echo harness > note.txt && cat greet.py" }), content: ["The command ran."] });
await asked("shell-approval", "Write a note");
assert.equal(readFileSync(join(agent.folder, "note.txt"), "utf8"), "harness\n");
step("shell command asked, accepted, ran");

// A long reply, cut and resumed with Last-Event-ID in the middle of it.
const words = Array.from({ length: 120 }, (_, i) => `word-${i} `);
await scenario({ content: words, chunkDelayMs: 50 });
from = stream.raw.length;
await send("Tell me a long story");
await stream.until("some of the reply", (e) => e.event === "partDelta" && e.data.text.includes("word-20 "));
const lastId = stream.lastEventId;
keep("long-before-cut", from);
await stream.close();
assert.ok(lastId, "an id to resume from");
await sleep(1500);
stream = await follow(api, query, lastId);
await done(stream);
keep("long-resumed");
const resumedReset = stream.events.some((e) => e.event === "reset");
assert.match(textOf(stream.events), /word-119 /);
step(`long reply cut after word-20, resumed with Last-Event-ID ${lastId}: ${resumedReset ? "a reset" : "no reset"}, to the end`);

// Stop a running turn.
await scenario({ content: words, chunkDelayMs: 100 });
from = stream.raw.length;
const beforeStop = stream.events.length;
await send("Another long one");
await stream.until("the reply starts", (e) => e.event === "partDelta" && e.data.text.includes("word-5 "));
await api.post("agents/stop", { computerId: computer.id, agentId: session.id });
const stopped = await done(stream, 30);
keep("stop", from);
assert.doesNotMatch(textOf(stream.events.slice(beforeStop)), /word-119 /);
step(`stopped a running turn: state ${stopped.data.state}${stopped.data.reason ? ` (${stopped.data.reason})` : ""}`);
await stream.close();

// What happened while nobody followed.
const idleId = stream.lastEventId;
await scenario({ content: ["Said while ", "you were away."] });
await send("Say something");
await sleep(3000);
stream = await follow(api, query, idleId);
await stream.until("caughtUp", (e) => e.event === "caughtUp");
assert.match(textOf(stream.events), /you were away/);
keep("resumed-after-a-turn");
step(`resumed after a turn nobody followed: ${stream.events.map((e) => e.event).join(" ")}`);
await stream.close();

// An id the server does not know.
stream = await follow(api, query, "0");
await stream.until("caughtUp", (e) => e.event === "caughtUp");
assert.equal(stream.events[0].event, "reset");
step(`reopened with an unknown id: reset, ${stream.events.filter((e) => e.event === "message").length} messages`);
await stream.close();

// A sub-agent, in its own session so that the script's routes are not confused by earlier turns.
const parent = await newSession("Harness sub-agent");
const parentQuery = `computerId=${computer.id}&agentId=${parent.id}`;
await scenario({
	...toolCall("call_sub", "subagent", { agent: "general", description: "Count the files", prompt: "CHILD-TASK: count the files" }),
	// The parent's next calls hold the tool's result; the child's holds only its task.
	routes: [
		{ contains: '"role":"tool"', scenario: { content: ["I asked ", "a sub-agent."], finishReason: "stop" } },
		{ contains: "CHILD-TASK", scenario: { content: ["There are ", "two files."], finishReason: "stop" } },
	],
});
stream = await follow(api, parentQuery);
await stream.until("caughtUp", (e) => e.event === "caughtUp");
from = stream.raw.length;
await api.post("agents/messages", { computerId: computer.id, agentId: parent.id, text: "Use a sub-agent", pasted: false });
await done(stream, 60);
await sleep(800);
keep("subagent", from);
const subagents = (await api.get(`agents/subagents?${parentQuery}`)).items;
assert.equal(subagents.length, 1, JSON.stringify(subagents));
step(`sub-agent ran: ${subagents[0].status}, "${subagents[0].title}"`);
await stream.close();

const calls = (await tell("agentRequests")).items;
assert.ok(calls.length && calls.every((c) => c.model === "agent-model"));
step(`${calls.length} model calls came from the agent`);

for (const id of [session.id, parent.id]) await api.del(`agents?computerId=${computer.id}&agentId=${id}`);
const left = (await api.get(`agents?computerId=${computer.id}&limit=500`)).items.map((a) => a.id);
assert.ok(!left.includes(session.id) && !left.includes(parent.id), JSON.stringify(left));
assert.match(readFileSync(file, "utf8"), /Good day, /);
step("sessions deleted, the folder's files stay");

if (record) {
	mkdirSync(record, { recursive: true });
	const root = dirname(agent.folder);
	const files = Object.entries(fixtures).map(([name, raw]) => [`${name}.sse`, raw]);
	files.push(["answers.json", JSON.stringify(answers, null, 1) + "\n"]);
	for (const [name, raw] of files) {
		const text = raw.replaceAll(root, "/work");
		for (const private_ of [root, "cerea-agent-", "/home/", "/Users/", "Bearer ", ...(hostname().length > 3 ? [hostname()] : [])]) {
			assert.ok(!text.includes(private_), `${name} holds ${private_}`);
		}
		writeFileSync(join(record, name), text);
	}
	step(`recorded ${files.length} files in ${record}`);
}
console.log("check: all passed");
