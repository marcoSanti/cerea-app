/**
 * The page of the Mac app's document editor: the web interface's editor (`../web/markdownEditor.ts`,
 * copied unchanged) and the few calls that join it to the app.
 *
 * The app calls `window.cerea.*` with arguments that are data (`callAsyncJavaScript`), never script.
 * The page answers with typed messages to the `cereaEditor` handler, which the app checks again
 * (`EditorMessage` in CereaCore). The document is untrusted: it only ever reaches the editor as a
 * string of Markdown.
 */
import { createMarkdownEditor, type EditorLabels, type MarkdownEditor } from "../web/markdownEditor";
import { parseFileRef } from "../web/documentFiles";

interface Labels extends Record<string, unknown> {
	headings: string[];
	diagramError: string;
	pictureNotLoaded: string;
}

interface Opening {
	doc: number;
	markdown: string;
	labels: Labels;
	readOnly: boolean;
	/** Whether pictures can be added. */
	upload: boolean;
}

type Message = { type: string } & Record<string, unknown>;
declare global {
	interface Window {
		webkit?: { messageHandlers?: { cereaEditor?: { postMessage(message: Message): void } } };
		cerea: typeof api;
	}
}

const post = (message: Message) => window.webkit?.messageHandlers?.cereaEditor?.postMessage(message);

/**
 * How long after the last change the text is sent, and how long typing without a pause waits. Both
 * grow when writing the text was slow the last time, up to `SLOWEST`.
 */
const QUIET = 250;
const AT_MOST = 1000;
const SLOWEST = 5000;
/** A formula inside a sentence, while its editor is open. */
const FORMULA = ".milkdown-latex-inline-edit";
/** The picture's caption takes what is typed in it a second after the last key. */
const CAPTION = ".milkdown-image-block .caption-input";
const CAPTION_TAKES = 1200;
/** How long a picture waits for an input method's word to end; less than the app waits for an answer. */
const COMPOSITION_TAKES = 2000;
const root = () => document.getElementById("editor") as HTMLElement;

interface Session {
	doc: number;
	original: string;
	/** What the editor writes for the document as it was opened. */
	baseline: string;
	/** `composing`: an input method's word is open, in the text or in a formula (`../build.mjs`). */
	editor: MarkdownEditor & { composing(): boolean };
	readOnly: boolean;
	/** The document the editor holds, to tell a change from a move of the cursor. */
	seen: unknown;
	observer: MutationObserver;
	quiet: number;
	since: number;
	/** How long writing the text took the last time, in milliseconds. */
	cost: number;
	/** The text last written, and the document it was written from: writing it again is not free. */
	written: { node: unknown; markdown: string };
}

let session: Session | undefined;
let labels: Labels;
let upload = false;
/** One opening or closing at a time. */
let queue: Promise<unknown> = Promise.resolve();
const waiting = new Map<number, { resolve(ref: string): void; reject(err: Error): void }>();
let pictures = 0;
/** Settles once the app has been given every picture added so far. */
let handing: Promise<unknown> = Promise.resolve();
/** Rises with all that is said of the text, so that the app can tell an old answer from a new one. */
let seq = 0;

/** ProseMirror's own view of the document: replaced by every change, and by nothing else. */
function documentNode(): unknown {
	const dom = root().querySelector(".ProseMirror") as
		| (HTMLElement & { pmViewDesc?: { node?: unknown } })
		| null;
	return dom?.pmViewDesc?.node;
}

/** The text as it is to be saved: a document nothing was done to is exactly what was opened. */
function current(s: Session): string {
	const node = documentNode();
	if (node && node === s.written.node) return s.written.markdown;
	const started = performance.now();
	const written = s.editor.getMarkdown();
	s.cost = performance.now() - started;
	const markdown = written === s.baseline ? s.original : written;
	s.written = { node, markdown };
	return markdown;
}

function report(s: Session) {
	clearTimeout(s.quiet);
	s.quiet = 0;
	s.since = 0;
	const markdown = current(s);
	const said = { doc: s.doc, seq: ++seq, markdown };
	post({ type: "changed", ...said });
	return said;
}

/** Says, once for each pause, that words are held that have not been sent. */
function held(s: Session): number {
	const now = performance.now();
	if (!s.since) {
		s.since = now;
		post({ type: "pending", doc: s.doc, seq: ++seq });
	}
	clearTimeout(s.quiet);
	return now;
}

function look(s: Session) {
	if (session !== s) return;
	const node = documentNode();
	if (node === s.seen) return;
	s.seen = node;
	const now = held(s);
	const quiet = Math.min(SLOWEST, Math.max(QUIET, s.cost * 4));
	const atMost = Math.min(SLOWEST * 2, Math.max(AT_MOST, s.cost * 8));
	s.quiet = window.setTimeout(() => report(s), Math.max(0, Math.min(quiet, s.since + atMost - now)));
}

/** Takes into the document what a field of the editor has not handed over yet. */
function commit() {
	const field = document.activeElement;
	if (field?.matches(CAPTION)) field.dispatchEvent(new FocusEvent("blur"));
	// A formula inside a sentence is taken with its button.
	field
		?.closest(FORMULA)
		?.querySelector("button")
		?.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true, cancelable: true }));
}

/** A picture from anywhere but the chat is not loaded: a box that says so stands in its place. */
function placeholder(): string {
	const text = String(labels.pictureNotLoaded).replace(
		/[&<>"]/g,
		(c) => `&#${c.charCodeAt(0)};`
	);
	const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="320" height="64"><rect x="0.5" y="0.5" width="319" height="63" rx="6" fill="none" stroke="#8a8a8a"/><text x="160" y="37" font-family="-apple-system, sans-serif" font-size="13" text-anchor="middle" fill="#8a8a8a">${text}</text></svg>`;
	return `data:image/svg+xml,${encodeURIComponent(svg)}`;
}

function showImage(reference: string): string {
	const sha = parseFileRef(reference);
	if (sha) return `picture/${sha}`;
	if (reference === "" || /^data:image\//i.test(reference)) return reference;
	return placeholder();
}

function base64(file: File): Promise<string> {
	return new Promise((resolve, reject) => {
		const reader = new FileReader();
		reader.onload = () => {
			const url = String(reader.result);
			resolve(url.slice(url.indexOf(",") + 1));
		};
		reader.onerror = () => reject(new Error("unreadable"));
		reader.readAsDataURL(file);
	});
}

/**
 * Hands a picture to the app, after those before it, and answers once the app says where it goes.
 * The editor calls this for every picture of a paste before it waits for the first.
 */
function uploadImage(file: File): Promise<string> {
	const id = ++pictures;
	const placed = new Promise<string>((resolve, reject) => waiting.set(id, { resolve, reject }));
	const read = base64(file);
	handing = handing
		.then(() => read)
		.then(
			(data) => post({ type: "picture", id, name: file.name.slice(0, 200), data }),
			(err) => {
				post({ type: "pictureProblem", problem: "failed" });
				waiting.get(id)?.reject(err);
				waiting.delete(id);
			}
		);
	return placed;
}

function editorLabels(): EditorLabels {
	return {
		...(labels as unknown as EditorLabels),
		heading: (level: number) => labels.headings[level - 1] ?? "",
		diagramError: (reason: string) => labels.diagramError.replace("{reason}", () => reason),
	};
}

/** How often the document shows the picture of this reference. */
function uses(reference: string): number {
	const node = documentNode() as
		| { descendants(visit: (child: { attrs?: { src?: unknown } }) => void): void }
		| undefined;
	let count = 0;
	node?.descendants((child) => {
		if (child.attrs?.src === reference) count++;
	});
	return count;
}

async function drop() {
	const s = session;
	if (!s) return;
	session = undefined;
	clearTimeout(s.quiet);
	s.observer.disconnect();
	await s.editor.destroy();
	root().replaceChildren();
}

async function make(opening: Opening) {
	await drop();
	labels = opening.labels;
	upload = opening.upload;
	const editor = (await createMarkdownEditor(
		root(),
		opening.markdown,
		editorLabels(),
		upload
			? {
					uploadImage,
					showImage,
					// A picture the app could not store it says itself, and one it places itself is
					// no failure: of those, only the page's own are posted (`uploadImage`).
					onImageProblem: (problem) => {
						if (problem !== "failed") post({ type: "pictureProblem", problem });
					},
				}
			: { showImage }
	)) as Session["editor"];
	editor.setReadonly(opening.readOnly);
	const started = performance.now();
	const baseline = editor.getMarkdown();
	// What writing this document takes is known from the start, so that the first pause is right.
	const cost = performance.now() - started;
	const s: Session = {
		doc: opening.doc,
		original: opening.markdown,
		baseline,
		editor,
		readOnly: opening.readOnly,
		seen: documentNode(),
		observer: new MutationObserver(() => look(s)),
		quiet: 0,
		since: 0,
		cost,
		written: { node: documentNode(), markdown: opening.markdown },
	};
	session = s;
	s.observer.observe(root(), { subtree: true, childList: true, characterData: true, attributes: true });
}

const api = {
	/** Shows a document, in place of the one before. */
	open(opening: Opening): Promise<void> {
		const done = queue.then(() => make(opening));
		queue = done.catch(() => {});
		return done.then(
			() => post({ type: "ready", doc: opening.doc }),
			(err) => {
				post({ type: "error", message: String(err).slice(0, 500) });
				post({ type: "openFailed", doc: opening.doc });
			}
		);
	},
	/**
	 * What the editor holds now, without waiting for the pause in typing. It is posted as well: an
	 * answer that is too late for the caller still arrives.
	 */
	async flush(): Promise<{ doc: number; seq: number; markdown: string } | null> {
		await queue;
		// Pictures on their way to the app are there before this answers.
		await handing;
		const s = session;
		if (!s) return null;
		commit();
		s.seen = documentNode();
		return report(s);
	},
	/** What the editor itself writes for the document, for the tests of the page. */
	raw(): string | undefined {
		return session?.editor.getMarkdown();
	},
	setReadonly(value: boolean) {
		const s = session;
		if (!s) return;
		if (value) {
			// What a field still holds is taken while the document can be written to.
			commit();
			if (s.since || documentNode() !== s.seen) {
				s.seen = documentNode();
				report(s);
			}
		}
		s.readOnly = value;
		s.editor.setReadonly(value);
	},
	appearance(dark: boolean, colors: Record<string, string>) {
		const html = document.documentElement;
		html.classList.toggle("dark", dark);
		for (const [name, value] of Object.entries(colors)) html.style.setProperty(name, value);
	},
	/**
	 * The reference of a picture the app stored; answers whether it is in the text now. The editor puts
	 * no picture into an input method's word: the reference is given over once the word is done. Where
	 * that takes too long, or the document is locked or replaced meanwhile, the editor is told to leave
	 * the picture, and the app places it: it must never do so while the editor still will.
	 */
	async pictureAdded(id: number, reference: string): Promise<boolean> {
		const s = session;
		const until = performance.now() + COMPOSITION_TAKES;
		while (s && waiting.has(id) && s.editor.composing()) {
			if (performance.now() >= until) break;
			await new Promise((done) => setTimeout(done, 50));
			if (session !== s || s.readOnly) break;
		}
		const upload = waiting.get(id);
		if (!upload) return false;
		if (s && (session !== s || s.readOnly || s.editor.composing())) {
			api.pictureElsewhere(id);
			return false;
		}
		const before = uses(reference);
		upload.resolve(reference);
		waiting.delete(id);
		await new Promise((done) => setTimeout(done, 50));
		return uses(reference) > before;
	},
	/** The app places the picture itself, later: the page is not to. */
	pictureElsewhere(id: number) {
		// The editor goes on to the next one.
		waiting.get(id)?.reject(new Error("elsewhere"));
		waiting.delete(id);
	},
	pictureFailed(id: number) {
		api.pictureElsewhere(id);
	},
	focus() {
		session?.editor.focus();
	},
};

window.cerea = api;

// Cmd-click on a link of the text, and the address in the link's card, ask the app to open it. A plain
// click places the cursor. Nothing is ever opened here.
for (const kind of ["click", "auxclick"] as const) {
	document.addEventListener(
		kind,
		(event) => {
			if (!event.isTrusted || event.button === 2) return;
			const link = (event.target as Element | null)?.closest?.("a[href]");
			if (!link) return;
			const card = link.closest(".milkdown-link-preview");
			if (!card && !event.metaKey) return;
			event.preventDefault();
			const href = link.getAttribute("href") ?? "";
			if (href.length <= 4096) post({ type: "link", href });
		},
		true
	);
}

// Words in a caption are not in the document for a second, and those in a formula not before it is
// confirmed (or the app asks, which takes them).
document.addEventListener(
	"input",
	(event) => {
		const s = session;
		const field = event.target as Element | null;
		if (!s || !field?.closest) return;
		if (field.matches(CAPTION)) {
			held(s);
			s.quiet = window.setTimeout(() => report(s), CAPTION_TAKES);
		} else if (field.closest(FORMULA)) {
			held(s);
		}
	},
	true
);

// A sealed page has no clipboard of its own: a code block's Copy goes through the app.
Object.defineProperty(navigator, "clipboard", {
	configurable: true,
	value: {
		writeText(text: string) {
			post({ type: "copy", text: String(text) });
			return Promise.resolve();
		},
	},
});

window.addEventListener("error", (event) =>
	post({ type: "error", message: String(event.message).slice(0, 500) })
);
window.addEventListener("unhandledrejection", (event) =>
	post({ type: "error", message: String(event.reason).slice(0, 500) })
);

post({ type: "loaded" });
