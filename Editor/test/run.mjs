/**
 * Tries the built page (../Mac/Resources/Editor) in a browser, under the policy and the guard scripts
 * the app puts on it (read from SealedPolicy.swift), with a stand-in for the app's side.
 *   npm test                    checks, and prints the time until a document is shown
 *   npm test -- --pictures DIR  also writes light and dark pictures there
 * Needs Playwright with its Chromium (`require("playwright")`); WebKit is used too when installed
 * (`BROWSER=webkit`).
 */
import { createRequire } from "node:module";
import { createServer } from "node:http";
import { readFileSync, existsSync, mkdirSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";

const require = createRequire(import.meta.url);
const playwright = require("playwright");
const here = dirname(fileURLToPath(import.meta.url));
const page_ = resolve(here, "../../Mac/Resources/Editor");
const policySource = readFileSync(resolve(here, "../../Core/Sources/CereaCore/Sealed/SealedPolicy.swift"), "utf8");
const csp = /editorPolicy = "([^"]+)"/.exec(policySource)[1];
const swiftString = (name) => {
	const found = new RegExp(`static let ${name} = (#?)"""\\n([\\s\\S]*?)\\n( *)"""\\1`).exec(policySource);
	assert(found, `${name} not found`);
	const [, raw, body, indent] = found;
	const text = body.split("\n").map((line) => line.slice(indent.length)).join("\n");
	return raw ? text : text.replace(/\\\\/g, "\\");
};
const guards = [swiftString("linkGuardScript"), swiftString("guardScript")];
const labels = JSON.parse(readFileSync(join(here, "labels.json"), "utf8"));

const PNG = Buffer.from(
	"iVBORw0KGgoAAAANSUhEUgAAAKAAAABQCAIAAAARP+ljAAABAklEQVR4nO3bUQ3CQBBAQUrQghC0IAstCKEOKqJBBD16eZkRcNnkZb82t6zbfqHrevYAjCVwnMBxAscJHCdwnMBxAscJHCdwnMBxAscJHCdw3O3sAQ7weH7GPf5+3cc9/gc2OE7gOIHjBI4TOE7gOIHjBI4TOE7gOIHjBI4TOE7guJ/Ohe5087PBcQLHCRwncJzAcQLHCRwncJzAcQLHCRwncJzAcQLHFX4XTmLO46kNjhM4TuA4geMEjhM4TuA4geMEjhM4TuA4geMEjhM4TuA4geMEjhM4TuA4geMEjhM4TuA4geMEjlvWbT97BgaywXECxwkcJ3CcwHECxwkcJ3DcF7qoDyvJk6kFAAAAAElFTkSuQmCC",
	"base64"
);
const TYPES = { html: "text/html", js: "text/javascript", css: "text/css", woff2: "font/woff2" };
const asked = [];
const server = createServer((req, res) => {
	const path = req.url.slice(1);
	asked.push(path);
	const origin = `http://127.0.0.1:${server.address().port}`;
	const headers = {
		"Content-Security-Policy": csp.replaceAll("cerea-sealed:", origin),
		"Access-Control-Allow-Origin": "*",
		"X-Content-Type-Options": "nosniff",
		"Cache-Control": "no-store",
	};
	if (/^picture\/[0-9a-f]{64}$/.test(path)) {
		res.writeHead(200, { ...headers, "Content-Type": "image/png" }).end(PNG);
	} else if (/^(index\.html|editor\.js|editor\.css|mermaid\.js|fonts\/[\w-]+\.woff2)$/.test(path)) {
		res.writeHead(200, { ...headers, "Content-Type": `${TYPES[path.split(".").pop()]}; charset=utf-8` }).end(readFileSync(join(page_, path)));
	} else {
		res.writeHead(404, headers).end();
	}
});
await new Promise((done) => server.listen(0, "127.0.0.1", done));
const origin = `http://127.0.0.1:${server.address().port}`;

const browser = await playwright[process.env.BROWSER ?? "chromium"].launch();
const outside = [];
const violations = [];
const errors = [];

async function openPage({ width = 520, height = 700, dark = false } = {}) {
	const context = await browser.newContext({ viewport: { width, height }, colorScheme: dark ? "dark" : "light" });
	const page = await context.newPage();
	await page.addInitScript(() => {
		window.__messages = [];
		window.webkit = { messageHandlers: { cereaEditor: { postMessage: (m) => window.__messages.push(m) } } };
		document.addEventListener("securitypolicyviolation", (e) =>
			window.__messages.push({ type: "violation", what: `${e.violatedDirective} ${e.blockedURI}` })
		);
	});
	for (const content of guards) await page.addInitScript({ content });
	// A request the policy refuses is reported too, as failed with "csp": it never leaves.
	const away = (r) => !r.url().startsWith(origin) && !r.url().startsWith("data:");
	context.on("requestfailed", (r) => {
		if (away(r) && r.failure()?.errorText !== "csp") outside.push(`${r.url()} ${r.failure()?.errorText}`);
	});
	context.on("requestfinished", (r) => {
		if (away(r)) outside.push(r.url());
	});
	page.on("pageerror", (e) => errors.push(String(e)));
	page.on("popup", () => outside.push("a window"));
	await page.goto(`${origin}/index.html`);
	await page.waitForFunction(() => window.__messages.some((m) => m.type === "loaded"));
	if (dark) await page.evaluate(() => window.cerea.appearance(true, {}));
	return page;
}

let doc = 0;
async function open(page, markdown, more = {}) {
	const opening = { doc: ++doc, markdown, labels, readOnly: false, upload: true, ...more };
	await page.evaluate((o) => window.cerea.open(o), opening);
	await page.waitForFunction((n) => window.__messages.some((m) => m.type === "ready" && m.doc === n), opening.doc);
}
const messages = (page, type) => page.evaluate((t) => window.__messages.filter((m) => m.type === t), type);
const flush = (page) => page.evaluate(() => window.cerea.flush());
const raw = (page) => page.evaluate(() => window.cerea.raw());

const hash = "ab".repeat(32);
const long = Array.from({ length: 700 }, (_, i) => `## Part ${i}\n\nThe tide turns twice a day, and the *harbour master* writes each turn down, with \`code ${i}\` and [a link](https://example.org/${i}).\n\n- one of ${i}\n- two of ${i}\n`).join("\n");
const documents = {
	headings: "# One\n\n## Two\n\n### Three\n\nSetext\n======\n\nSecond\n------\n\n#### Four ####\n\nText.\n",
	lists: "- a\n- b\n  - nested\n\n* star\n* list\n\n1. first\n2. second\n\n3) third\n\n+ plus\n",
	tasks: "- [ ] open\n- [x] done\n",
	tables: "| Left | Centre | Right |\n|:-----|:------:|------:|\n| a    |   b    |     c |\n| `x`  | **y**  | z \\| w |\n\nAfter.\n\n|a|b|\n|-|-|\n|1|2|\n",
	code: "```python\ndef f():\n    return 1\n```\n\n~~~\ntilde <b>not bold</b>\n~~~\n\n    indented\n\nInline `code`.\n",
	math: "Inline $E = mc^2$ here.\n\n$$\n\\int_0^1 x\\,dx\n$$\n",
	mermaid: "Before.\n\n```mermaid\ngraph TD\n  A[Start] --> B[End]\n```\n\nAfter.\n",
	links: "[inline](https://example.org/a \"t\"), <https://example.org/auto>, https://example.org/bare and [ref][r].\n\n[r]: https://example.org/ref\n\nFootnote[^1].\n\n[^1]: The note.\n",
	html: "<div onclick=\"window.__ran=1\">block</div>\n\nText <span style=\"color:red\">inline</span> <br> end.\n\n<script>window.__ran = 2</script>\n\n<img src=\"https://outside.invalid/x.png\" onerror=\"window.__ran=3\">\n\n<iframe src=\"https://outside.invalid/\"></iframe>\n\n<!-- comment -->\n",
	hostileLinks: "[js](javascript:window.__ran=4) ![d](https://outside.invalid/p.png) ![rel](other.png)\n\n![block](https://outside.invalid/q.png)\n\n```mermaid\nflowchart TD\n  A@{ img: \"https://outside.invalid/m.png\", label: \"x\" }\n  click A \"https://outside.invalid/c\"\n```\n\n$\\includegraphics{https://outside.invalid/k.png} \\href{https://outside.invalid/h}{h}$\n",
	frontMatter: "---\ntitle: A: \"b\"\ntags: [x, y]\n---\n\n# Body\n\nText.\n",
	pictures: `![the chat's](cerea-file:${hash})\n\nIn a line ![small](cerea-file:${hash}) of text.\n\n![captioned](cerea-file:${hash} "A caption")\n\n![outside](https://outside.invalid/a.png)\n`,
	together: '<script>window.__ran = 1</script>\n\n<img src="https://outside.invalid/html.png" onerror="window.__ran = 2"> <iframe src="https://outside.invalid/f"></iframe>\n\n<link rel="preconnect" href="https://outside.invalid">\n\n![image](https://outside.invalid/image.png) [script](javascript:window.__ran=3) [link](https://outside.invalid/link)\n\n$x$',
	crlf: "# Title\r\n\r\nOne line.\r\nThe same paragraph.\r\n\r\n- a\r\n- b\r\n\r\n```\r\ncode\r\n```\r\n",
	noNewline: "# Title\n\nNo newline at the end.",
	manyNewlines: "Text.\n\n\n\n\nMore.\n\n\n",
	empty: "",
	oddities: "> quote\n> more\n\n---\n\n***\n\nHard  \nbreak and\\\nanother. Escaped \\* star, &amp; entity, a_b_c.\n\nTrailing spaces   \n\n__bold__ _italic_ ~~gone~~\n",
	long,
};

const times = [];
{
	const page = await openPage();
	for (const [name, markdown] of Object.entries(documents)) {
		const started = Date.now();
		await open(page, markdown);
		times.push([name, Date.now() - started]);
		// Whatever draws itself a moment later, and a click that only places the cursor.
		await page.waitForTimeout(name === "long" || name === "mermaid" ? 1500 : 500);
		if (markdown && name !== "long") await page.locator(".ProseMirror").click({ position: { x: 3, y: 3 } });
		await page.waitForTimeout(400);
		const now = await flush(page);
		assert.equal(now.markdown, markdown, `${name}: untouched`);
		const written = await raw(page);
		if (written !== markdown) console.log(`note: ${name}: the editor alone writes it differently:`, JSON.stringify(written).slice(0, 300));
		const changed = (await messages(page, "changed")).filter((m) => m.doc === doc && m.markdown !== markdown);
		assert.deepEqual(changed, [], `${name}: opening it changed it`);
	}
	assert.equal(await page.evaluate(() => window.__ran), undefined, "script of a document ran");
	for (const m of await messages(page, "violation")) violations.push(m.what);
	await page.context().close();
}
console.log("ok: every document is byte for byte what was opened, and opening changes nothing");

// Only the touched block changes.
async function edited(markdown, text, typed = " EDITED") {
	const page = await openPage();
	await open(page, markdown);
	await page.waitForTimeout(300);
	const target = page.locator(".ProseMirror").getByText(text, { exact: false }).first();
	await target.click();
	await page.keyboard.press("End");
	await page.keyboard.type(typed);
	await page.waitForFunction(() => window.__messages.some((m) => m.type === "pending"));
	await page.waitForFunction(() => window.__messages.some((m) => m.type === "changed"));
	const now = (await flush(page)).markdown;
	await page.context().close();
	return now;
}
const mixed = "---\ntitle: kept\n---\n\nSetext\n======\n\n* star\n* list\n\nChange this line.\n\n|a|b|\n|-|-|\n|1|2|\n\n~~~\ntilde\n~~~\n\n<div>html</div>\n\n__bold__ and a [ref][r].\n\n[r]: https://example.org/ref\n";
for (const [name, markdown] of [["a mixed document", mixed], ["CRLF", mixed.replaceAll("\n", "\r\n")], ["no final newline", mixed.trimEnd()]]) {
	const after = await edited(markdown, "Change this line.");
	assert.equal(after, markdown.replace("Change this line.", "Change this line. EDITED"), `${name}: only the touched block`);
}
{
	const after = await edited(long, "one of 350");
	assert.equal(after, long.replace("- one of 350\n", "- one of 350 EDITED\n"), "200 KB: only the touched block");
}
console.log("ok: an edit changes the touched block only, also with CRLF, front matter and 200 KB");

{
	const page = await openPage();
	await open(page, "Fixed.\n", { readOnly: true });
	await page.locator(".ProseMirror").click();
	await page.keyboard.type("no");
	assert.equal((await flush(page)).markdown, "Fixed.\n", "read only");
	await page.evaluate(() => window.cerea.setReadonly(false));
	await page.locator(".ProseMirror p").click();
	await page.keyboard.press("End");
	await page.keyboard.type(" yes");
	// Asked at once, before the pause after typing.
	assert.equal((await flush(page)).markdown, "Fixed. yes\n", "flush");
	await page.keyboard.press("Control+z");
	assert.equal((await flush(page)).markdown, "Fixed.\n", "undo");
	// A picture: the page hands it over, and takes the reference it is given.
	await page.locator(".ProseMirror p").click();
	await page.evaluate((png) => {
		const data = new DataTransfer();
		data.items.add(new File([Uint8Array.from(atob(png), (c) => c.charCodeAt(0))], "shot.png", { type: "image/png" }));
		document.querySelector(".ProseMirror p").dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
	}, PNG.toString("base64"));
	await page.waitForFunction(() => window.__messages.some((m) => m.type === "picture"));
	const [picture] = await messages(page, "picture");
	assert.equal(picture.name, "shot.png");
	assert.equal(picture.data, PNG.toString("base64"));
	await page.evaluate(({ id, ref }) => window.cerea.pictureAdded(id, ref), { id: picture.id, ref: `cerea-file:${hash}` });
	assert.match((await flush(page)).markdown, new RegExp(`!\\[[^\\]]*\\]\\(cerea-file:${hash}`), "picture in the text");
	await page.waitForFunction(() => [...document.querySelectorAll(".ProseMirror img")].some((i) => i.naturalWidth === 160));

	// Links: a plain click places the cursor, Cmd-click asks, and nothing is opened.
	await open(page, "Go to [the site](https://example.org/x) now.\n");
	const link = page.locator(".ProseMirror a", { hasText: "the site" });
	await link.click();
	assert.deepEqual(await messages(page, "link"), []);
	await link.click({ modifiers: ["Meta"] });
	assert.deepEqual((await messages(page, "link")).map((m) => m.href), ["https://example.org/x"]);
	// The card comes a moment after the pointer rests on the link.
	const card = page.locator(".milkdown-link-preview a");
	await page.mouse.move(5, 600);
	const at = await link.boundingBox();
	for (let i = 0; i < 20 && !(await card.count()); i++) {
		await page.mouse.move(at.x + at.width / 2 + (i % 2) * 3, at.y + at.height / 2, { steps: 3 });
		await page.waitForTimeout(300);
	}
	await card.first().click({ timeout: 5000 });
	assert.equal((await messages(page, "link")).length, 2, "the link's card asks too");
	assert.equal(page.url(), `${origin}/index.html`);

	// Copy of a code block goes through the app.
	await open(page, "```\nto copy\n```\n");
	await page.locator(".copy-button").first().click();
	await page.waitForFunction(() => window.__messages.some((m) => m.type === "copy"));
	assert.equal((await messages(page, "copy"))[0].text, "to copy");

	// The diagrams' library is loaded with the first diagram only.
	const before = asked.length;
	await open(page, "Plain.\n");
	assert(!asked.slice(before).includes("mermaid.js"));
	await open(page, documents.mermaid);
	await page.locator(".preview svg").first().waitFor({ timeout: 15000 });
	for (const m of await messages(page, "violation")) violations.push(m.what);
	await page.context().close();
}
console.log("ok: read only, flush, undo, pictures, links, copy, diagrams");

// What a field has not handed over yet, what arrives late, and what cannot be shown.
{
	const page = await openPage();
	const picture = `![shot](cerea-file:${hash} "old")\n\nText.\n`;
	await open(page, picture);
	const caption = page.locator(".milkdown-image-block .caption-input");
	await caption.click();
	await page.keyboard.press("End");
	const from = (await messages(page, "pending")).length;
	await page.keyboard.type(" and new");
	assert((await messages(page, "pending")).length > from, "typing in a caption is said");
	// Asked at once, before the caption takes it by itself.
	let now = await flush(page);
	assert.equal(now.markdown, picture.replace('"old"', '"old and new"'), "caption");
	assert(await caption.evaluate((el) => el === document.activeElement), "the keyboard stays in the caption");
	await page.keyboard.type("!");
	await page.waitForFunction(() => window.__messages.some((m) => m.type === "changed" && m.markdown.includes("old and new!")));

	// The editor's own listener looks at its editor 200 ms after a change, also when that one is gone
	// by then: it is let finish before each next document.
	await page.waitForTimeout(400);

	// A formula inside a sentence that was not confirmed.
	await open(page, "Sum $a$ here.\n");
	await page.locator(".ProseMirror [data-type=math_inline]").click();
	await page.locator(".milkdown-latex-inline-edit .ProseMirror").click();
	await page.keyboard.press("End");
	await page.keyboard.type("+b");
	assert.equal((await flush(page)).markdown, "Sum $a+b$ here.\n", "formula");

	await page.waitForTimeout(400);

	// Every flush is posted too, so that one that answers too late still arrives, and the numbers rise.
	await open(page, "Words.\n");
	await page.locator(".ProseMirror p").click();
	await page.keyboard.press("End");
	await page.keyboard.type(" more");
	const first = await flush(page);
	const second = await flush(page);
	assert(second.seq > first.seq, "the number rises");
	const posted = (await messages(page, "changed")).filter((m) => m.doc === doc);
	assert(posted.some((m) => m.seq === first.seq && m.markdown === "Words. more\n"), "a flush is posted");
	const seqs = (await page.evaluate(() => window.__messages)).map((m) => m.seq).filter(Boolean);
	assert.deepEqual(seqs, [...seqs].sort((a, b) => a - b), "in order");

	// A picture the app places itself (the document was locked, or the view left) is not put in.
	await page.evaluate((png) => {
		const data = new DataTransfer();
		data.items.add(new File([Uint8Array.from(atob(png), (c) => c.charCodeAt(0))], "shot.png", { type: "image/png" }));
		document.querySelector(".ProseMirror p").dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
	}, PNG.toString("base64"));
	await page.waitForFunction(() => window.__messages.some((m) => m.type === "picture"));
	const id = (await messages(page, "picture"))[0].id;
	await page.evaluate(() => window.cerea.setReadonly(true));
	await page.evaluate((i) => window.cerea.pictureElsewhere(i), id);
	assert.equal(await page.evaluate(({ i, ref }) => window.cerea.pictureAdded(i, ref), { i: id, ref: `cerea-file:${hash}` }), false);
	assert.equal((await flush(page)).markdown, "Words. more\n", "no picture");
	assert.deepEqual(await messages(page, "pictureProblem"), []);

	// A document that cannot be shown is said with its number.
	await page.waitForTimeout(400);
	await page.evaluate((o) => window.cerea.open(o).catch(() => {}), { doc: ++doc, markdown: "x", labels: null, readOnly: false, upload: false });
	assert.deepEqual((await messages(page, "openFailed")).map((m) => m.doc), [doc]);
	for (const m of await messages(page, "violation")) violations.push(m.what);
	await page.context().close();
}
console.log("ok: caption and formula, late answers, a picture placed elsewhere, a document that cannot be shown");

// Several pictures at once: the app has them all before it answers any, so that none is lost when the
// document is left; those it places itself do not stop the others, and the others keep their order.
{
	const page = await openPage();
	const paste = (names) => page.evaluate(({ png, names }) => {
		const data = new DataTransfer();
		for (const name of names) data.items.add(new File([Uint8Array.from(atob(png), (c) => c.charCodeAt(0))], name, { type: "image/png" }));
		document.querySelector(".ProseMirror p").dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
	}, { png: PNG.toString("base64"), names });
	const ref = (n) => `cerea-file:${String(n).repeat(64)}`;
	await open(page, "Text.\n");
	await page.locator(".ProseMirror p").click();
	await paste(["one.png", "two.png", "three.png", "four.png"]);
	// Asked at once, as a view that is left does: the pictures are handed over first.
	await flush(page);
	const sent = await messages(page, "picture");
	assert.deepEqual(sent.map((m) => m.name), ["one.png", "two.png", "three.png", "four.png"], "all handed over, in order");
	await page.evaluate((id) => window.cerea.pictureElsewhere(id), sent[0].id);
	const placed = [];
	for (const [i, picture] of sent.entries()) {
		if (i) placed.push(await page.evaluate(({ id, r }) => window.cerea.pictureAdded(id, r), { id: picture.id, r: ref(i) }));
	}
	assert.deepEqual(placed, [true, true, true]);
	const text = (await flush(page)).markdown;
	assert.deepEqual([...text.matchAll(/cerea-file:(\d)/g)].map((m) => m[1]), ["1", "2", "3"], text);
	assert.deepEqual(await messages(page, "pictureProblem"), [], "placing elsewhere is no failure");
	for (const m of await messages(page, "violation")) violations.push(m.what);
	await page.context().close();
}
// What is typed in a caption when the document is locked is taken, and typing in a formula is said.
{
	const page = await openPage();
	const picture = `![shot](cerea-file:${hash} "old")\n\nText.\n`;
	await open(page, picture);
	await page.locator(".milkdown-image-block .caption-input").click();
	await page.keyboard.press("End");
	await page.keyboard.type(" kept");
	await page.evaluate(() => window.cerea.setReadonly(true));
	assert((await messages(page, "changed")).some((m) => m.doc === doc && m.markdown.includes("old kept")), "taken on lock");
	await page.waitForTimeout(400);
	await open(page, "Sum $a$ here.\n");
	await page.locator(".ProseMirror [data-type=math_inline]").click();
	await page.locator(".milkdown-latex-inline-edit .ProseMirror").click();
	await page.waitForTimeout(400);
	const before = (await messages(page, "pending")).filter((m) => m.doc === doc).length;
	await page.keyboard.press("End");
	await page.keyboard.type("+b");
	assert((await messages(page, "pending")).filter((m) => m.doc === doc).length > before, "typing in a formula is said");
	for (const m of await messages(page, "violation")) violations.push(m.what);
	await page.context().close();
}
console.log("ok: several pictures at once, a caption on locking, typing in a formula");

// A picture arrives after its upload: it goes where it was pasted, and takes nothing away.
{
	const page = await openPage();
	const ref = (n) => `cerea-file:${String(n).repeat(64)}`;
	const paste = (names) => page.evaluate(({ png, names }) => {
		const data = new DataTransfer();
		for (const name of names) data.items.add(new File([Uint8Array.from(atob(png), (c) => c.charCodeAt(0))], name, { type: "image/png" }));
		(document.activeElement ?? document.body).dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
	}, { png: PNG.toString("base64"), names });
	/** Shows `markdown`, puts the cursor at the end of the line with `at`, and pastes `count` pictures. */
	const pasteAt = async (markdown, at, count = 1, before = async () => {}) => {
		await page.waitForTimeout(400);
		await open(page, markdown);
		await page.locator(".ProseMirror").getByText(at).first().click();
		await page.keyboard.press("End");
		await before();
		const had = (await messages(page, "picture")).length;
		await paste(Array.from({ length: count }, (_, i) => `${i}.png`));
		await flush(page);
		return (await messages(page, "picture")).slice(had).map((m) => m.id);
	};
	const arrive = async (ids) => {
		for (const [i, id] of ids.entries()) {
			assert.equal(await page.evaluate(({ id, r }) => window.cerea.pictureAdded(id, r), { id, r: ref(i + 1) }), true);
		}
		return (await flush(page)).markdown;
	};
	const image = (n) => `![${n - 1}](${ref(n)})`;
	const selectBack = async (count) => {
		for (let i = 0; i < count; i++) await page.keyboard.press("Shift+ArrowLeft");
	};

	// A word that is double-clicked while the picture is on its way.
	let ids = await pasteAt("First line.\n\nSecond words here.\n", "First line.");
	await page.locator(".ProseMirror").getByText("Second words here.").dblclick();
	assert.equal(await arrive(ids), `First line.\n\n${image(1)}\n\nSecond words here.\n`, "a word selected");

	// Everything selected, and typing afterwards at the end.
	ids = await pasteAt("First line.\n\nLast.\n", "First line.");
	await page.keyboard.press("Control+a");
	assert.equal(await arrive(ids), `First line.\n\n${image(1)}\n\nLast.\n`, "everything selected");

	// A formula being edited: it keeps what was typed, and the keys.
	await page.waitForTimeout(400);
	await open(page, "First line.\n\nSum $a$ here.\n");
	await page.locator(".ProseMirror").getByText("First line.").click();
	await page.keyboard.press("End");
	await paste(["0.png"]);
	await flush(page);
	const formulaId = (await messages(page, "picture")).at(-1).id;
	await page.locator(".ProseMirror [data-type=math_inline]").click();
	await page.locator(".milkdown-latex-inline-edit .ProseMirror").click();
	await page.keyboard.press("End");
	await page.keyboard.type("+b");
	assert.equal(await page.evaluate(({ id, r }) => window.cerea.pictureAdded(id, r), { id: formulaId, r: ref(1) }), true);
	await page.waitForTimeout(400);
	await page.keyboard.type("+c");
	assert.equal((await flush(page)).markdown, `First line.\n\n${image(1)}\n\nSum $a+b+c$ here.\n`, "a formula being edited");

	// What was selected at the paste stays until the picture arrives, and makes way then.
	ids = await pasteAt("Take this word\n", "Take this word", 1, () => selectBack(5));
	assert.equal((await flush(page)).markdown, "Take this word\n", "kept until the picture is there");
	assert.match(await arrive(ids), /^Take this ?\n\n!\[0\]\([^)]*\)\n$/, "replaced on arrival");

	// One the app places itself takes nothing away.
	ids = await pasteAt("Take this word\n", "Take this word", 1, () => selectBack(5));
	await page.evaluate((id) => window.cerea.pictureElsewhere(id), ids[0]);
	assert.equal((await flush(page)).markdown, "Take this word\n", "placed elsewhere, the selection stays");

	// Typing goes on where the picture was pasted: it lands before what was typed on a new line.
	ids = await pasteAt("Start.\n\nEnd.\n", "Start.");
	await page.keyboard.press("Enter");
	await page.keyboard.type("Typed meanwhile.");
	assert.equal(await arrive(ids), `Start.\n\n${image(1)}\n\nTyped meanwhile.\n\nEnd.\n`, "typing meanwhile");
	await page.keyboard.type(" on");
	assert.equal((await flush(page)).markdown, `Start.\n\n${image(1)}\n\nTyped meanwhile. on\n\nEnd.\n`, "the cursor stays");

	// Two pictures in a list item stay in it.
	ids = await pasteAt("- one\n- two\n", "one", 2);
	const list = await arrive(ids);
	assert.match(list, new RegExp(`^- one\\n\\n  !\\[0\\]\\(${ref(1)}\\)\\n\\n  !\\[1\\]\\(${ref(2)}\\)\\n(\\n)?- two\\n$`), `a list item: ${JSON.stringify(list)}`);

	await page.keyboard.type("x");
	const typed = (await flush(page)).markdown;
	assert.match(typed, /!\[1\]\([^)]*\)\n\n  x\n(\n)?- two\n$/, `typing behind them: ${JSON.stringify(typed)}`);

	// A table is not split.
	const table = "| a   | b   |\n| --- | --- |\n| cc  | d   |\n";
	ids = await pasteAt(`${table}\nAfter.\n`, "cc", 2);
	assert.equal(await arrive(ids), `${table}\n${image(1)}\n\n${image(2)}\n\nAfter.\n`, "a table cell");

	// A selected picture stays, and the new one goes after it.
	await page.waitForTimeout(400);
	await open(page, `![old](${ref(9)})\n\nText.\n`);
	await page.locator(".milkdown-image-block img").click();
	await paste(["0.png"]);
	await flush(page);
	const after = await arrive([(await messages(page, "picture")).at(-1).id]);
	assert.match(after, new RegExp(`^!\\[old\\][^\\n]*\\n\\n!\\[0\\]\\(${ref(1)}\\)\\n\\nText\\.\\n$`), `after a selected picture: ${JSON.stringify(after)}`);

	// A dropped picture lands where it was let go.
	await page.waitForTimeout(400);
	await open(page, "Above.\n\nBelow.\n");
	await page.locator(".ProseMirror").getByText("Below.").click();
	await page.keyboard.press("End");
	await page.keyboard.press("Shift+Home");
	const box = await page.locator(".ProseMirror p").first().boundingBox();
	await page.evaluate(({ png, x, y }) => {
		const data = new DataTransfer();
		data.items.add(new File([Uint8Array.from(atob(png), (c) => c.charCodeAt(0))], "0.png", { type: "image/png" }));
		document.querySelector(".ProseMirror p").dispatchEvent(new DragEvent("drop", { dataTransfer: data, clientX: x, clientY: y, bubbles: true, cancelable: true }));
	}, { png: PNG.toString("base64"), x: box.x + box.width - 2, y: box.y + box.height / 2 });
	await flush(page);
	assert.equal(await arrive([(await messages(page, "picture")).at(-1).id]), `Above.\n\n${image(1)}\n\nBelow.\n`, "a drop");
	for (const m of await messages(page, "violation")) violations.push(m.what);
	await page.context().close();
}
console.log("ok: a picture goes where it was pasted, past selections, lists and tables; only the selection makes way");

// While an input method's word is open no picture goes in. The answer to the app is final: it comes
// once the word is done, or says that the app is to place the picture, and then the page never does.
{
	const page = await openPage();
	const ref = `cerea-file:${hash}`;
	const compose = (selector, type) => page.evaluate(({ selector, type }) =>
		document.querySelector(selector).dispatchEvent(new CompositionEvent(type, { bubbles: true })), { selector, type });
	const pasted = async (markdown, text) => {
		await page.waitForTimeout(400);
		await open(page, markdown);
		await page.locator(".ProseMirror").getByText(text).first().click();
		await page.keyboard.press("End");
		const had = (await messages(page, "picture")).length;
		await page.evaluate((png) => {
			const data = new DataTransfer();
			data.items.add(new File([Uint8Array.from(atob(png), (c) => c.charCodeAt(0))], "0.png", { type: "image/png" }));
			document.querySelector(".ProseMirror p").dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
		}, PNG.toString("base64"));
		await flush(page);
		return (await messages(page, "picture")).slice(had)[0].id;
	};
	const added = (id) => page.evaluate(({ id, ref }) => window.cerea.pictureAdded(id, ref), { id, ref });
	const count = async () => (await flush(page)).markdown.split(ref).length - 1;

	// A word that is done soon: the answer waits for it.
	let id = await pasted("Text.\n", "Text.");
	await compose(".ProseMirror", "compositionstart");
	let answer = added(id);
	await page.waitForTimeout(500);
	assert.equal(await count(), 0, "not into the word");
	await compose(".ProseMirror", "compositionend");
	assert.equal(await answer, true, "in once the word is done");
	assert.equal(await count(), 1);

	// A word that stays open: the app's to place, and the page leaves it also afterwards.
	id = await pasted("Text.\n", "Text.");
	await compose(".ProseMirror", "compositionstart");
	let started = Date.now();
	assert.equal(await added(id), false, "a long word");
	assert(Date.now() - started < 3_000, "within the app's wait");
	await compose(".ProseMirror", "compositionend");
	await page.waitForTimeout(300);
	assert.equal(await count(), 0, "never put in later");

	// Locked while it waits.
	id = await pasted("Text.\n", "Text.");
	await compose(".ProseMirror", "compositionstart");
	answer = added(id);
	await page.waitForTimeout(200);
	await page.evaluate(() => window.cerea.setReadonly(true));
	started = Date.now();
	assert.equal(await answer, false, "locked");
	await compose(".ProseMirror", "compositionend");
	await page.waitForTimeout(300);
	assert.equal(await count(), 0, "never put into a locked document");

	// A word open in a formula is waited for too.
	id = await pasted("First.\n\nSum $a$ here.\n", "First.");
	await page.locator(".ProseMirror [data-type=math_inline]").click();
	await page.locator(".milkdown-latex-inline-edit .ProseMirror").click();
	await compose(".milkdown-latex-inline-edit .ProseMirror", "compositionstart");
	answer = added(id);
	await page.waitForTimeout(500);
	assert.equal(await count(), 0, "not while the formula composes");
	await compose(".milkdown-latex-inline-edit .ProseMirror", "compositionend");
	assert.equal(await answer, true);
	assert.equal(await count(), 1);
	assert.deepEqual(await messages(page, "pictureProblem"), [], "none of it is a failure");
	for (const m of await messages(page, "violation")) violations.push(m.what);
	await page.context().close();
}
console.log("ok: a picture waits for an input method, and the app is told truly whether it is in");

// The longest document the app gives the editor (`EditorPage.longest`), a quarter over, with lists
// and tables: it opens and hands its text back within the app's waits.
{
	const longest = Number(/static let longest = ([\d_]+)/.exec(readFileSync(resolve(here, "../../Core/Sources/CereaCore/Sealed/EditorPage.swift"), "utf8"))[1].replaceAll("_", ""));
	const part = (i) => `## Part ${i}\n\nThe *harbour master* writes each turn down, see [a link](https://example.org/${i}).\n\n- one of ${i} with **bold**\n- two of ${i}\n  - nested ${i}\n\n1. first\n2. second\n\n| Station | High | Low |\n|---|---|---|\n| North ${i} | 06:10 | 12:25 |\n| South | 07:00 | 13:00 |\n\n`;
	let big = "";
	for (let i = 0; big.length < 150_000; i++) big += part(i);
	assert(longest <= big.length);
	const page = await openPage();
	let started = Date.now();
	await open(page, big);
	const opened = Date.now() - started;
	await page.locator(".ProseMirror h2").first().click();
	await page.keyboard.press("End");
	await page.keyboard.type("x");
	started = Date.now();
	assert((await flush(page)).markdown.startsWith("## Part 0x\n"));
	const flushed = Date.now() - started;
	console.log(`${big.length} bytes of lists and tables: open ${opened} ms, flush after typing ${flushed} ms`);
	assert(opened < 10_000 && flushed < 3_000, "within the app's waits");
	await page.context().close();

	// Typing in a document of that size stays comfortable: from a key to the next frame, with keys
	// 120 ms apart. `EditorPage.longest` is set from this: at it a key takes under about 100 ms here
	// (Chromium, and WebKit on Linux; the bound below leaves room for a busy machine). Lists and
	// tables are what costs; running text takes a fraction of it.
	let limit = "";
	for (let i = 0; limit.length < longest; i++) limit += part(i);
	const typing = await openPage();
	await open(typing, limit);
	await typing.waitForTimeout(1500);
	await typing.locator(".ProseMirror h2").first().click();
	await typing.keyboard.press("End");
	await typing.waitForTimeout(800);
	await typing.evaluate(() => {
		window.__keys = [];
		document.addEventListener("keydown", () => {
			const at = performance.now();
			requestAnimationFrame(() => setTimeout(() => window.__keys.push(performance.now() - at)));
		}, true);
	});
	for (let i = 0; i < 20; i++) {
		await typing.keyboard.press("x");
		await typing.waitForTimeout(120);
	}
	await typing.waitForFunction(() => window.__keys.length >= 20);
	const keys = (await typing.evaluate(() => window.__keys)).sort((a, b) => a - b);
	// A save while the page is writing the text waits for that one writing, not for a second one.
	started = Date.now();
	const both = await typing.evaluate(() => Promise.all([window.cerea.flush(), window.cerea.flush()]));
	const saved = Date.now() - started;
	assert.equal(both[0].markdown, both[1].markdown);
	console.log(`${limit.length} bytes, a key: median ${Math.round(keys[10])} ms, worst ${Math.round(keys.at(-1))} ms; a save then ${saved} ms`);
	assert(keys[10] < 150, "typing at the limit");
	assert(saved < 3_000, "a save within the app's wait");
	await typing.context().close();
}

assert.deepEqual(outside, [], "requests left the page");
assert.deepEqual(errors, [], "errors of the page");
console.log("ok: no request left the page");
console.log("blocked by the policy:", [...new Set(violations)]);

const startup = [];
for (let i = 0; i < 5; i++) {
	const started = Date.now();
	const page = await openPage();
	const loaded = Date.now() - started;
	await open(page, documents.tables);
	startup.push([loaded, Date.now() - started]);
	await page.context().close();
}
console.log("start, ms (page loaded, document shown):", startup.map((s) => s.join("/")).join(" "));
console.log("open in a loaded page, ms:", times.map(([n, t]) => `${n} ${t}`).join(", "));

const pictures = process.argv.indexOf("--pictures");
if (pictures > 0) {
	const folder = resolve(process.argv[pictures + 1]);
	mkdirSync(folder, { recursive: true });
	const sample = `---\ntitle: kept\n---\n\n# Field notes\n\nThe tide turns **twice** a day, with *care* and \`code\`, see [the table](https://example.org/t).\n\n- [x] Measure\n- [ ] Write it down\n\n| Station | High | Low |\n|---|---|---|\n| North | 06:10 | 12:25 |\n\n> A quote.\n\n\`\`\`mermaid\ngraph LR\n  A[Tide] --> B[Harbour]\n\`\`\`\n\n$$\nh(t) = A\\sin(\\omega t)\n$$\n\n![a chart](cerea-file:${hash})\n\n![outside](https://outside.invalid/a.png)\n`;
	for (const dark of [false, true]) {
		const page = await openPage({ width: 420, height: 1250, dark });
		await open(page, sample);
		await page.locator(".preview svg").first().waitFor({ timeout: 15000 });
		await page.waitForTimeout(600);
		await page.screenshot({ path: join(folder, `editor-${dark ? "dark" : "light"}.png`) });
		await page.context().close();
	}
	console.log("pictures in", folder);
}
await browser.close();
server.close();
