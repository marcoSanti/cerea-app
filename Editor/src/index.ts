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

/** How long after the last change the text is sent, and how long typing without a pause waits. */
const QUIET = 250;
const AT_MOST = 1000;
const root = () => document.getElementById("editor") as HTMLElement;

interface Session {
	doc: number;
	original: string;
	/** What the editor writes for the document as it was opened. */
	baseline: string;
	editor: MarkdownEditor;
	/** The document the editor holds, to tell a change from a move of the cursor. */
	seen: unknown;
	observer: MutationObserver;
	quiet: number;
	since: number;
}

let session: Session | undefined;
let labels: Labels;
let upload = false;
/** One opening or closing at a time. */
let queue: Promise<unknown> = Promise.resolve();
const waiting = new Map<number, { resolve(ref: string): void; reject(err: Error): void }>();
let pictures = 0;

/** ProseMirror's own view of the document: replaced by every change, and by nothing else. */
function documentNode(): unknown {
	const dom = root().querySelector(".ProseMirror") as
		| (HTMLElement & { pmViewDesc?: { node?: unknown } })
		| null;
	return dom?.pmViewDesc?.node;
}

/** The text as it is to be saved: a document nothing was done to is exactly what was opened. */
function current(s: Session): string {
	const markdown = s.editor.getMarkdown();
	return markdown === s.baseline ? s.original : markdown;
}

function report(s: Session) {
	clearTimeout(s.quiet);
	s.quiet = 0;
	s.since = 0;
	post({ type: "changed", doc: s.doc, markdown: current(s) });
}

function look(s: Session) {
	if (session !== s) return;
	const node = documentNode();
	if (node === s.seen) return;
	s.seen = node;
	const now = performance.now();
	if (!s.since) {
		s.since = now;
		post({ type: "pending", doc: s.doc });
	}
	clearTimeout(s.quiet);
	s.quiet = window.setTimeout(() => report(s), Math.max(0, Math.min(QUIET, s.since + AT_MOST - now)));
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

async function uploadImage(file: File): Promise<string> {
	const data = await base64(file);
	const id = ++pictures;
	return new Promise((resolve, reject) => {
		waiting.set(id, { resolve, reject });
		post({ type: "picture", id, name: file.name.slice(0, 200), data });
	});
}

function editorLabels(): EditorLabels {
	return {
		...(labels as unknown as EditorLabels),
		heading: (level: number) => labels.headings[level - 1] ?? "",
		diagramError: (reason: string) => labels.diagramError.replace("{reason}", () => reason),
	};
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
	const editor = await createMarkdownEditor(
		root(),
		opening.markdown,
		editorLabels(),
		upload
			? {
					uploadImage,
					showImage,
					onImageProblem: (problem) => post({ type: "pictureProblem", problem }),
				}
			: { showImage }
	);
	editor.setReadonly(opening.readOnly);
	const s: Session = {
		doc: opening.doc,
		original: opening.markdown,
		baseline: editor.getMarkdown(),
		editor,
		seen: documentNode(),
		observer: new MutationObserver(() => look(s)),
		quiet: 0,
		since: 0,
	};
	session = s;
	s.observer.observe(root(), { subtree: true, childList: true, characterData: true, attributes: true });
}

const api = {
	/** Shows a document, in place of the one before. */
	open(opening: Opening): Promise<void> {
		const done = queue.then(() => make(opening));
		queue = done.catch((err) => post({ type: "error", message: String(err).slice(0, 500) }));
		return done.then(() => post({ type: "ready", doc: opening.doc }));
	},
	/** What the editor holds now, without waiting for the pause in typing. */
	async flush(): Promise<{ doc: number; markdown: string } | null> {
		await queue;
		const s = session;
		if (!s) return null;
		clearTimeout(s.quiet);
		s.quiet = 0;
		s.since = 0;
		s.seen = documentNode();
		return { doc: s.doc, markdown: current(s) };
	},
	/** What the editor itself writes for the document, for the tests of the page. */
	raw(): string | undefined {
		return session?.editor.getMarkdown();
	},
	setReadonly(value: boolean) {
		session?.editor.setReadonly(value);
	},
	appearance(dark: boolean, colors: Record<string, string>) {
		const html = document.documentElement;
		html.classList.toggle("dark", dark);
		for (const [name, value] of Object.entries(colors)) html.style.setProperty(name, value);
	},
	/** The reference of a picture the app stored; answers once it is in the text. */
	async pictureAdded(id: number, reference: string) {
		waiting.get(id)?.resolve(reference);
		waiting.delete(id);
		await new Promise((done) => setTimeout(done, 50));
	},
	pictureFailed(id: number) {
		waiting.get(id)?.reject(new Error("failed"));
		waiting.delete(id);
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
