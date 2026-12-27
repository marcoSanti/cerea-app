/**
 * The one Mermaid setup of Cerea's own pages (a Markdown document's read view, the editor's preview,
 * the server's export renderer, the shared-document page). The Mermaid artifact's sandboxed frame has
 * the same settings (`previewSrcdoc.ts`), loaded from the CDN because that frame has no build.
 *
 * - `securityLevel: "strict"`: Mermaid encodes the text of a diagram and turns off `click` callbacks and
 *   links that run script; the SVG is sanitised again by DOMPurify inside Mermaid.
 * - `htmlLabels: false`: labels are SVG text, never HTML in a `foreignObject` (HTML labels would also
 *   not survive an export to Word or the page of a PDF).
 * - `startOnLoad: false`: nothing is scanned or drawn but what the caller asks for.
 */
export interface MermaidSetup {
	startOnLoad: false;
	securityLevel: "strict";
	htmlLabels: false;
	theme: "neutral" | "dark";
	deterministicIds: true;
	flowchart: { htmlLabels: false };
	fontFamily: string;
}

export function mermaidSetup(dark: boolean): MermaidSetup {
	return {
		startOnLoad: false,
		securityLevel: "strict",
		htmlLabels: false,
		theme: dark ? "dark" : "neutral",
		deterministicIds: true,
		flowchart: { htmlLabels: false },
		fontFamily: "ui-sans-serif, system-ui, 'Liberation Sans', Arial, sans-serif",
	};
}

/** The language token of a fence's info string ("mermaid title=x" is "mermaid"). */
export function isMermaidLanguage(info: string | undefined | null): boolean {
	return (info ?? "").trim().split(/\s+/)[0].toLowerCase() === "mermaid";
}

/** A diagram bigger than this is shown as source (a pasted data file should not freeze a page). */
export const MAX_DIAGRAM_CHARS = 20_000;
