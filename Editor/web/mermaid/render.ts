/**
 * Draws a Mermaid diagram in the page: the bundled library (no CDN, nothing fetched), loaded on the first
 * diagram only (a separate chunk), one diagram at a time (Mermaid keeps global state while it renders).
 */
import { MAX_DIAGRAM_CHARS, mermaidSetup } from "./config";

export type DiagramResult = { ok: true; svg: string } | { ok: false; error: string };

type MermaidApi = typeof import("mermaid").default;

let loading: Promise<MermaidApi> | undefined;
let configured: boolean | undefined;
let queue: Promise<unknown> = Promise.resolve();
let counter = 0;

async function library(): Promise<MermaidApi> {
	loading ??= import("mermaid").then((module) => module.default);
	return loading;
}

/** The first line of Mermaid's error, without its position pointer art. */
export function shortError(err: unknown): string {
	const text = err instanceof Error ? err.message : typeof err === "string" ? err : "";
	const line = text
		.split("\n")
		.map((s) => s.trim())
		.find((s) => s.length > 0);
	return (line ?? "").replace(/[:\s]+$/, "").slice(0, 200);
}

/** Whether the page is in its dark theme (the app puts `dark` on the root element). */
export function isDark(): boolean {
	return typeof document !== "undefined" && document.documentElement.classList.contains("dark");
}

/** Draws `code`. Never throws: a diagram that does not parse is `{ ok: false, error }`. */
export function renderDiagram(code: string, dark: boolean = isDark()): Promise<DiagramResult> {
	if (code.length > MAX_DIAGRAM_CHARS) {
		return Promise.resolve({ ok: false, error: "The diagram is too long." });
	}
	const run = async (): Promise<DiagramResult> => {
		try {
			const mermaid = await library();
			if (configured !== dark) {
				mermaid.initialize(mermaidSetup(dark));
				configured = dark;
			}
			await mermaid.parse(code);
			const { svg } = await mermaid.render(`cerea-diagram-${++counter}`, code);
			return { ok: true, svg };
		} catch (err) {
			// A failed render leaves its error drawing in the page; take it away.
			document.getElementById(`dcerea-diagram-${counter}`)?.remove();
			return { ok: false, error: shortError(err) };
		}
	};
	const next = queue.then(run, run);
	queue = next;
	return next;
}
