/**
 * The pane's document editor: Milkdown's Crepe (MIT) in place, never a source view. Everything here
 * is loaded on the first Edit (one lazy chunk), so a chat that never edits a document never
 * fetches it. Every Crepe feature is on (fixed top bar, selection toolbar, slash menu, lists,
 * tasks, tables, links, images, code blocks, math) except AI, which would call a model from the
 * browser. `preserveSource` keeps every block the user did not touch byte-identical.
 */
import type { Ctx } from "@milkdown/kit/ctx";
import { isMermaidLanguage } from "./mermaid/config";
import { isDark, renderDiagram } from "./mermaid/render";

/**
 * A document that starts with a front-matter block (`---` ... `---`): the block is set aside before
 * the editor sees the text and put back in front of what the editor writes, so it is never shown
 * as a rule and a heading, never edited and never rewritten.
 */
export function splitFrontMatter(markdown: string): { front: string; body: string } {
	const match = /^---[ \t]*\r?\n[\s\S]*?\r?\n(?:---|\.\.\.)[ \t]*(?:\r?\n|$)/.exec(markdown);
	if (!match) return { front: "", body: markdown };
	return { front: match[0], body: markdown.slice(match[0].length) };
}

/** What can go wrong adding a picture. */
export type ImageProblem = "too_large" | "unsupported" | "failed";

export interface EditorHooks {
	/**
	 * Stores a picture added by hand (insert, paste, drop) as a file of the chat and answers its
	 * `cerea-file:` reference (`utils/documentFiles.ts`). Absent: pictures cannot be added.
	 */
	uploadImage?: (file: File) => Promise<string>;
	/** Where the page shows the picture a reference names (a `cerea-file:` reference or any address). */
	showImage?: (reference: string) => string;
	/** A picture could not be added. */
	onImageProblem?: (problem: ImageProblem) => void;
}

/** The most one picture may weigh: the same limit as an attachment of the chat. */
export const MAX_IMAGE_BYTES = 30 * 1024 * 1024;
const IMAGE_TYPES = new Set(["image/png", "image/jpeg", "image/gif", "image/webp"]);

export interface EditorLabels {
	toolbar: string;
	more: string;
	imageUpload: string;
	imagePlaceholder: string;
	imageCaption: string;
	placeholder: string;
	paragraph: string;
	heading: (level: number) => string;
	text: string;
	quote: string;
	divider: string;
	lists: string;
	bulletList: string;
	orderedList: string;
	taskList: string;
	advanced: string;
	codeBlock: string;
	table: string;
	image: string;
	/** The Σ buttons: an equation inside a sentence. */
	inlineEquation: string;
	/** The slash-menu entry for an equation on its own line (a code block in LaTeX). */
	equationBlock: string;
	bold: string;
	italic: string;
	strikethrough: string;
	code: string;
	link: string;
	linkConfirm: string;
	linkPlaceholder: string;
	/** The code block's preview (a drawn diagram, a formula): its heading and the Hide / Edit toggle. */
	preview: string;
	previewHide: string;
	previewEdit: string;
	diagramDrawing: string;
	diagramError: (reason: string) => string;
	diagramErrorGeneric: string;
}

export interface MarkdownEditor {
	/** The Markdown as the document stands now (untouched blocks as they were written). */
	getMarkdown(): string;
	setReadonly(value: boolean): void;
	destroy(): Promise<void>;
	/** Called on every change with the new Markdown. */
	onChange(fn: (markdown: string) => void): void;
	/** Focus the document. */
	focus(): void;
}

export async function createMarkdownEditor(
	root: HTMLElement,
	markdown: string,
	labels: EditorLabels,
	hooks: EditorHooks = {}
): Promise<MarkdownEditor> {
	const { front, body } = splitFrontMatter(markdown);
	const uploadChecked = async (file: File): Promise<string> => {
		if (!hooks.uploadImage) throw new Error("no upload");
		if (!IMAGE_TYPES.has(file.type)) {
			hooks.onImageProblem?.("unsupported");
			throw new Error("unsupported");
		}
		if (file.size > MAX_IMAGE_BYTES) {
			hooks.onImageProblem?.("too_large");
			throw new Error("too large");
		}
		try {
			return await hooks.uploadImage(file);
		} catch (err) {
			hooks.onImageProblem?.("failed");
			throw err;
		}
	};
	const [
		{ Crepe },
		{ $prose },
		{ Plugin, NodeSelection, TextSelection },
		core,
		latex,
		{ picturePlaces, takePlace },
	] = await Promise.all([
		import("@milkdown/crepe"),
		import("@milkdown/kit/utils"),
		import("@milkdown/kit/prose/state"),
		import("@milkdown/kit/core"),
		import("./latexLanguage"),
		import("./picturePlace"),
		import("./markdownEditorTheme.css"),
	]);
	const insertInlineEquation = makeInlineEquation(core, { NodeSelection, TextSelection });
	const headingOptions = [
		{ label: labels.paragraph, level: null },
		...[1, 2, 3, 4, 5, 6].map((level) => ({ label: labels.heading(level), level })),
	];
	const builder = new Crepe({
		root,
		defaultValue: body,
		preserveSource: true,
		features: { [Crepe.Feature.TopBar]: true, [Crepe.Feature.AI]: false },
		featureConfigs: {
			[Crepe.Feature.TopBar]: {
				headingOptions,
				// Σ is an equation inside a sentence in both toolbars; an equation on its own line is a
				// code block in LaTeX (its language list, the slash menu's "Equation block").
				buildTopBar: (builder: { getGroup: (key: string) => { group: { items: unknown[] } } }) =>
					useInlineEquation(builder.getGroup("block").group.items, "math", insertInlineEquation),
			},
			[Crepe.Feature.CodeMirror]: {
				languages: [latex.latexLanguage],
				// A mermaid block shows its diagram under the source (the formula blocks do the same).
				renderPreview: (language: string, content: string, apply: (value: string | null) => void) =>
					previewDiagram(language, content, apply, labels),
				previewLabel: labels.preview,
				previewLoading: labels.diagramDrawing,
				previewToggleText: (previewOnly: boolean) =>
					previewOnly ? labels.previewEdit : labels.previewHide,
			},
			[Crepe.Feature.Toolbar]: {
				latexLabel: labels.inlineEquation,
				buildToolbar: (builder: { getGroup: (key: string) => { group: { items: unknown[] } } }) =>
					useInlineEquation(
						builder.getGroup("function").group.items,
						"latex",
						insertInlineEquation
					),
				boldLabel: labels.bold,
				italicLabel: labels.italic,
				strikethroughLabel: labels.strikethrough,
				codeLabel: labels.code,
				linkLabel: labels.link,
			},
			[Crepe.Feature.Placeholder]: { text: labels.placeholder, mode: "doc" },
			[Crepe.Feature.LinkTooltip]: {
				confirmButton: labels.linkConfirm,
				inputPlaceholder: labels.linkPlaceholder,
			},
			[Crepe.Feature.ImageBlock]: {
				// A picture added by hand is stored as a file of the chat and the document holds its
				// reference (`cerea-file:<hash>`), never the picture's bytes and never an address that
				// stops working when the page closes. The page shows the reference through `showImage`.
				onUpload: uploadChecked,
				inlineOnUpload: uploadChecked,
				blockOnUpload: uploadChecked,
				proxyDomURL: (url: string) => hooks.showImage?.(url) ?? url,
				inlineUploadButton: labels.imageUpload,
				blockUploadButton: labels.imageUpload,
				inlineUploadPlaceholderText: labels.imagePlaceholder,
				blockUploadPlaceholderText: labels.imagePlaceholder,
				blockCaptionPlaceholderText: labels.imageCaption,
			},
			[Crepe.Feature.BlockEdit]: {
				textGroup: {
					label: labels.text,
					text: { label: labels.paragraph },
					h1: { label: labels.heading(1) },
					h2: { label: labels.heading(2) },
					h3: { label: labels.heading(3) },
					h4: { label: labels.heading(4) },
					h5: { label: labels.heading(5) },
					h6: { label: labels.heading(6) },
					quote: { label: labels.quote },
					divider: { label: labels.divider },
				},
				listGroup: {
					label: labels.lists,
					bulletList: { label: labels.bulletList },
					orderedList: { label: labels.orderedList },
					taskList: { label: labels.taskList },
				},
				advancedGroup: {
					label: labels.advanced,
					image: { label: labels.image },
					codeBlock: { label: labels.codeBlock },
					table: { label: labels.table },
					math: { label: labels.equationBlock, icon: EQUATION_BLOCK_ICON },
				},
			} as never,
		},
	});

	const listeners: Array<(markdown: string) => void> = [];
	builder.on((api) => {
		api.markdownUpdated((_ctx: Ctx, md: string) => {
			for (const fn of listeners) fn(front + md);
		});
	});
	// Crepe's table view answers a click in another cell by selecting the cell's whole content (one
	// animation frame later), so typing right after the click replaces the cell's words, or adds to
	// them when it came within that frame. A click in a cell places the caret, as in any text.
	builder.editor.use(
		$prose(
			() =>
				new Plugin({
					appendTransaction(_transactions, oldState, newState) {
						const selection = newState.selection;
						if (!(selection instanceof NodeSelection)) return null;
						const cell = selection.$from.parent.type.name;
						if (selection.node.type.name !== "paragraph") return null;
						if (cell !== "table_cell" && cell !== "table_header") return null;
						const placed = oldState.selection;
						const sameCell =
							placed instanceof TextSelection &&
							placed.$from.parent === selection.$from.parent &&
							newState.doc.eq(oldState.doc);
						return newState.tr.setSelection(
							sameCell
								? TextSelection.create(newState.doc, placed.from, placed.to)
								: TextSelection.create(newState.doc, selection.to - 1)
						);
					},
				})
		)
	);
	builder.editor.use($prose(picturePlaces));
	await builder.create();

	// Pictures pasted or dropped into the text are stored the same way (Crepe handles neither).
	// They arrive later: where they go is taken now (`picturePlace.ts`).
	let destroyed = false;
	// The open formula is an editor of its own: the text's `composing` does not tell of it.
	let composingFormula: Element | null = null;
	const onCompositionStart = (event: CompositionEvent) => {
		const target = event.target as Element;
		if (target.closest(".milkdown-latex-inline-edit")) composingFormula = target;
	};
	const onCompositionOver = (event: Event) => {
		if (event.target === composingFormula) composingFormula = null;
	};
	const composing = () =>
		builder.editor.action((ctx) => {
			const view = ctx.get(core.editorViewCtx);
			// A read-only document ends no composition, so it is not waited for.
			return view.editable && (view.composing || !!composingFormula?.isConnected);
		});
	const insertPictures = async (files: File[], drop?: DragEvent) => {
		// Files that will all be refused take no place, so the selection stays.
		const place = files.some((f) => IMAGE_TYPES.has(f.type) && f.size <= MAX_IMAGE_BYTES)
			? takePlace(builder.editor, drop)
			: undefined;
		const [{ editorViewCtx }, { imageBlockSchema }] = await Promise.all([
			import("@milkdown/kit/core"),
			import("@milkdown/kit/component/image-block"),
		]);
		for (const file of files) {
			let src: string;
			try {
				src = await uploadChecked(file);
			} catch {
				if (destroyed) return;
				continue;
			}
			// A change to the text in the middle of an input method's word writes that word twice.
			while (!destroyed && composing()) await new Promise((resolve) => setTimeout(resolve, 50));
			if (destroyed) return;
			builder.editor.action((ctx) => {
				const view = ctx.get(editorViewCtx);
				const node = imageBlockSchema.type(ctx).create({
					src,
					alt: file.name.replace(/\.[^.]+$/, ""),
				});
				place?.put(view, node);
			});
		}
		place?.done();
	};
	// A read-only document takes no picture (the browser is still kept from opening the file).
	const editable = () => builder.editor.action((ctx) => ctx.get(core.editorViewCtx).editable);
	const pictureFiles = (list: FileList | null | undefined) =>
		[...(list ?? [])].filter((f) => f.type.startsWith("image/"));
	const onPaste = (event: ClipboardEvent) => {
		const files = pictureFiles(event.clipboardData?.files);
		if (!files.length || !hooks.uploadImage) return;
		event.preventDefault();
		event.stopPropagation();
		if (editable()) void insertPictures(files);
	};
	const onDragOver = (event: DragEvent) => {
		if (hooks.uploadImage && event.dataTransfer?.types.includes("Files")) event.preventDefault();
	};
	const onDrop = (event: DragEvent) => {
		const files = pictureFiles(event.dataTransfer?.files);
		if (!files.length || !hooks.uploadImage) return;
		event.preventDefault();
		event.stopPropagation();
		if (editable()) void insertPictures(files, event);
	};
	const focusEditor = () => (root.querySelector(".ProseMirror") as HTMLElement | null)?.focus();
	const stopOperable = makeToolbarOperable(root, labels, focusEditor);
	const stopFit = makeToolbarFit(root, labels, focusEditor);
	const stopBelow = makeSelectionToolbarBelow(root);
	const stopToolbar = () => {
		stopBelow();
		stopFit();
		stopOperable();
	};
	root.addEventListener("paste", onPaste, true);
	root.addEventListener("dragover", onDragOver, true);
	root.addEventListener("drop", onDrop, true);
	root.addEventListener("compositionstart", onCompositionStart, true);
	root.addEventListener("compositionend", onCompositionOver, true);
	root.addEventListener("focusout", onCompositionOver, true);

	return {
		getMarkdown: () => front + builder.getMarkdown(),
		setReadonly: (value) => void builder.setReadonly(value),
		destroy: async () => {
			destroyed = true;
			stopToolbar();
			root.removeEventListener("paste", onPaste, true);
			root.removeEventListener("dragover", onDragOver, true);
			root.removeEventListener("drop", onDrop, true);
			root.removeEventListener("compositionstart", onCompositionStart, true);
			root.removeEventListener("compositionend", onCompositionOver, true);
			root.removeEventListener("focusout", onCompositionOver, true);
			await builder.destroy();
		},
		onChange: (fn) => void listeners.push(fn),
		focus: () => (root.querySelector(".ProseMirror") as HTMLElement | null)?.focus(),
	};
}

/** The wait after the last keystroke before a diagram is drawn again. */
export const DIAGRAM_DEBOUNCE_MS = 350;

const escapeText = (text: string) => text.replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`);

/**
 * The preview of a mermaid code block (Crepe's `renderPreview`): the diagram, drawn again a moment after
 * the source stops changing. `undefined` tells Crepe the answer comes later through `apply`; any other
 * language has no preview from here (the formula blocks have theirs). Crepe sanitises the SVG itself.
 */
export function previewDiagram(
	language: string,
	content: string,
	apply: (value: string | null) => void,
	labels: Pick<EditorLabels, "diagramError" | "diagramErrorGeneric">
): null | undefined {
	if (!isMermaidLanguage(language)) return null;
	if (content.trim().length === 0) return null;
	const dark = isDark();
	setTimeout(() => {
		void renderDiagram(content, dark).then((made) => {
			apply(
				made.ok
					? made.svg
					: `<p class="diagram-error" role="alert">${escapeText(
							made.error ? labels.diagramError(made.error) : labels.diagramErrorGeneric
						)}</p>`
			);
		});
	}, DIAGRAM_DEBOUNCE_MS);
	return undefined;
}

/**
 * Crepe's fixed top bar is made of real buttons, but they act on `pointerdown` only and have no
 * names: a keyboard (Enter, Space) or a screen reader does nothing. This names every button (the
 * order is Crepe's own), tells the toolbar and its toggles apart (`aria-pressed`, `aria-expanded`),
 * and turns a keyboard activation (a `click` with no pointer, `detail` 0) into the pointerdown the
 * button listens to. Escape closes the heading list. Returns the function that undoes it.
 */
function makeToolbarOperable(
	root: HTMLElement,
	labels: EditorLabels,
	focusEditor: () => void
): () => void {
	const names = [
		labels.bold,
		labels.italic,
		labels.strikethrough,
		labels.code,
		labels.bulletList,
		labels.orderedList,
		labels.taskList,
		labels.link,
		labels.image,
		labels.table,
		labels.codeBlock,
		labels.inlineEquation,
		labels.quote,
		labels.divider,
	];
	const annotate = () => {
		const bar = root.querySelector<HTMLElement>(".milkdown-top-bar");
		if (!bar) return;
		const set = (el: Element, name: string, value: string) => {
			if (el.getAttribute(name) !== value) el.setAttribute(name, value);
		};
		set(bar, "role", "toolbar");
		set(bar, "aria-label", labels.toolbar);
		bar.querySelectorAll<HTMLElement>(".top-bar-item").forEach((button, i) => {
			const name = names[i];
			if (name) {
				set(button, "aria-label", name);
				set(button, "title", name);
			}
			set(button, "aria-pressed", String(button.classList.contains("active")));
		});
		const heading = bar.querySelector<HTMLElement>(".top-bar-heading-button");
		if (heading) {
			set(heading, "aria-haspopup", "true");
			set(heading, "aria-expanded", String(!!bar.querySelector(".top-bar-heading-dropdown")));
			set(heading, "title", labels.text);
		}
	};
	annotate();
	const observer = new MutationObserver(annotate);
	observer.observe(root, {
		subtree: true,
		childList: true,
		attributes: true,
		attributeFilter: ["class"],
	});
	const press = (event: MouseEvent) => {
		if (event.detail !== 0) return;
		const button = (event.target as Element | null)?.closest<HTMLElement>(
			".milkdown-top-bar .top-bar-item, .milkdown-top-bar .top-bar-heading-button, .milkdown-top-bar .top-bar-heading-option"
		);
		if (!button) return;
		event.preventDefault();
		button.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true, cancelable: true }));
		if (!button.classList.contains("top-bar-heading-button")) focusEditor();
	};
	const escape = (event: KeyboardEvent) => {
		if (event.key !== "Escape") return;
		const bar = root.querySelector(".milkdown-top-bar");
		if (!bar?.contains(event.target as Node) || !bar.querySelector(".top-bar-heading-dropdown")) {
			return;
		}
		event.preventDefault();
		event.stopPropagation();
		root.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }));
		bar.querySelector<HTMLElement>(".top-bar-heading-button")?.focus();
	};
	root.addEventListener("click", press, true);
	root.addEventListener("keydown", escape, true);
	return () => {
		observer.disconnect();
		root.removeEventListener("click", press, true);
		root.removeEventListener("keydown", escape, true);
	};
}

/**
 * The fixed top bar is one row at every width: what does not fit leaves the row (`hidden`) and shows
 * in a "more" (the three dots) menu that sits at the row's end. The menu lists the same buttons by
 * name and presses the real (hidden) button, so a button works the same either way and Crepe's own
 * DOM is never moved. The bar is measured again when the pane is resized.
 */
function makeToolbarFit(
	root: HTMLElement,
	labels: EditorLabels,
	focusEditor: () => void
): () => void {
	let bar: HTMLElement | null = null;
	let more: HTMLButtonElement | null = null;
	let menu: HTMLElement | null = null;
	let frame = 0;

	const closeMenu = () => {
		menu?.remove();
		menu = null;
		more?.setAttribute("aria-expanded", "false");
	};
	const openMenu = (hidden: HTMLElement[]) => {
		if (!bar || !more) return;
		closeMenu();
		menu = document.createElement("div");
		menu.className = "cerea-top-bar-more-menu";
		menu.setAttribute("role", "menu");
		menu.setAttribute("aria-label", labels.more);
		for (const original of hidden) {
			const item = document.createElement("button");
			item.type = "button";
			item.className = "cerea-top-bar-more-item";
			item.setAttribute("role", "menuitem");
			const icon = original.querySelector("svg")?.cloneNode(true);
			if (icon) item.appendChild(icon);
			const name = document.createElement("span");
			name.textContent = original.getAttribute("aria-label") ?? "";
			item.appendChild(name);
			item.addEventListener("click", (event) => {
				event.preventDefault();
				original.dispatchEvent(
					new PointerEvent("pointerdown", { bubbles: true, cancelable: true })
				);
				closeMenu();
				focusEditor();
			});
			menu.appendChild(item);
		}
		bar.appendChild(menu);
		more.setAttribute("aria-expanded", "true");
		menu.querySelector<HTMLElement>("button")?.focus();
	};

	const fit = () => {
		frame = 0;
		bar = root.querySelector<HTMLElement>(".milkdown-top-bar");
		const inner = bar?.querySelector<HTMLElement>(".top-bar-inner");
		if (!bar || !inner) return;
		if (!more) {
			more = document.createElement("button");
			more.type = "button";
			more.className = "cerea-top-bar-more";
			more.setAttribute("aria-haspopup", "menu");
			more.setAttribute("aria-expanded", "false");
			more.setAttribute("aria-label", labels.more);
			more.title = labels.more;
			more.innerHTML =
				'<svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true"><circle cx="5" cy="12" r="1.8"/><circle cx="12" cy="12" r="1.8"/><circle cx="19" cy="12" r="1.8"/></svg>';
			more.addEventListener("click", () => {
				if (menu) closeMenu();
				else openMenu([...inner.querySelectorAll<HTMLElement>(".top-bar-item[data-overflow]")]);
			});
		}
		if (more.parentElement !== bar) bar.appendChild(more);
		const kids = [...inner.children] as HTMLElement[];
		for (const kid of kids) kid.removeAttribute("data-overflow");
		more.hidden = true;
		const room = inner.clientWidth;
		const fits = () =>
			kids.every((k) => k.offsetLeft + k.offsetWidth - kids[0].offsetLeft <= room + 0.5);
		if (fits()) {
			closeMenu();
			return;
		}
		more.hidden = false;
		const reserve = more.offsetWidth + 8;
		// Keep items from the left while they fit beside the "more" button; the rest are hidden.
		let keep = kids.length;
		const limit = room - reserve;
		for (let i = 0; i < kids.length; i++) {
			if (kids[i].offsetLeft + kids[i].offsetWidth - kids[0].offsetLeft > limit) {
				keep = i;
				break;
			}
		}
		for (let i = keep; i < kids.length; i++) kids[i].setAttribute("data-overflow", "");
		// A divider with nothing after it in the row is dropped as well.
		for (let i = keep - 1; i >= 0 && kids[i].classList.contains("top-bar-divider"); i--) {
			kids[i].setAttribute("data-overflow", "");
		}
		if (menu) closeMenu();
	};
	const schedule = () => {
		if (!frame) frame = requestAnimationFrame(fit);
	};
	const resize = new ResizeObserver(schedule);
	resize.observe(root);
	// The bar is drawn after the editor is created: look again when it appears.
	const appear = new MutationObserver(() => {
		const found = root.querySelector<HTMLElement>(".milkdown-top-bar");
		if (found && found !== bar) schedule();
	});
	appear.observe(root, { childList: true, subtree: true });
	schedule();

	const outside = (event: Event) => {
		if (!menu) return;
		const target = event.target as Node | null;
		if (target && (menu.contains(target) || more?.contains(target))) return;
		closeMenu();
	};
	const escape = (event: KeyboardEvent) => {
		if (event.key !== "Escape" || !menu) return;
		event.preventDefault();
		event.stopPropagation();
		closeMenu();
		more?.focus();
	};
	document.addEventListener("pointerdown", outside, true);
	root.addEventListener("keydown", escape, true);
	return () => {
		if (frame) cancelAnimationFrame(frame);
		resize.disconnect();
		appear.disconnect();
		document.removeEventListener("pointerdown", outside, true);
		root.removeEventListener("keydown", escape, true);
		closeMenu();
		more?.remove();
	};
}

/** An equation on its own line: a framed line with a fraction bar (not the Σ of the inline equation). */
const EQUATION_BLOCK_ICON = `<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32" viewBox="0 0 24 24"><path fill="currentColor" d="M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2m0 2v12h14V6zm3 5.25h8v1.5H8zM12 7.5a1 1 0 1 1 0 2a1 1 0 0 1 0-2m0 7a1 1 0 1 1 0 2a1 1 0 0 1 0-2"/></svg>`;

const MATH_INLINE = "math_inline";
/**
 * What an equation that is still empty holds: one space. Crepe's formula editor cannot open on
 * nothing at all, and a formula that is only spaces writes nothing to the Markdown.
 */
const EMPTY_EQUATION = " ";
/** Text that is already a formula: a backslash, a `^` or a `_` (a LaTeX command, a power, an index). */
const LOOKS_LIKE_LATEX = /[\\^_]/;

/** Replaces what a Crepe toolbar item does with `run`, keeping its icon, label and place. */
function useInlineEquation(items: unknown[], key: string, run: (ctx: Ctx) => void) {
	const item = (items as Array<{ key?: string; onRun?: (ctx: Ctx) => void }>).find(
		(it) => it.key === key
	);
	if (item) item.onRun = run;
}

/**
 * The Σ button. One meaning in both toolbars: an equation inside the sentence.
 * - A formula is selected: it turns back into its text (Crepe's own toggle).
 * - Text is selected and already reads as LaTeX (a `\`, `^` or `_`): it becomes the formula.
 * - Otherwise (no selection, or ordinary words selected): an empty formula starts at the cursor, or
 *   after the selected words, and its editor opens. Prose never turns into math by itself.
 */
function makeInlineEquation(
	core: typeof import("@milkdown/kit/core"),
	state: {
		NodeSelection: typeof import("@milkdown/kit/prose/state").NodeSelection;
		TextSelection: typeof import("@milkdown/kit/prose/state").TextSelection;
	}
) {
	return (ctx: Ctx) => {
		const view = ctx.get(core.editorViewCtx);
		const type = ctx.get(core.schemaCtx).nodes[MATH_INLINE];
		if (!type) return;
		const toggle = () => ctx.get(core.commandsCtx).call("ToggleLatex");
		const { selection } = view.state;
		if (selection instanceof state.NodeSelection) {
			if (selection.node.type === type) toggle();
			return;
		}
		if (!(selection instanceof state.TextSelection)) return;
		const text = view.state.doc.textBetween(selection.from, selection.to);
		if (text && LOOKS_LIKE_LATEX.test(text) && selection.$from.sameParent(selection.$to)) {
			toggle();
			return;
		}
		const at = selection.to;
		const $at = selection.$to;
		if (!$at.parent.canReplaceWith($at.index(), $at.index(), type)) return;
		const tr = view.state.tr.insert(at, type.create({ value: EMPTY_EQUATION }));
		view.dispatch(tr.setSelection(state.NodeSelection.create(tr.doc, at)).scrollIntoView());
		// The formula's editor opens with the node selected: put the cursor in it.
		// It is drawn a moment after the selection, and a button that was pressed may give the focus
		// back to the text in the meantime: look for it for about a second.
		let tries = 60;
		const focusFormula = () => {
			const box = document.querySelector<HTMLElement>(".milkdown-latex-inline-edit .ProseMirror");
			if (box) box.focus();
			if ((!box || document.activeElement !== box) && --tries > 0)
				requestAnimationFrame(focusFormula);
		};
		requestAnimationFrame(focusFormula);
	};
}

/**
 * Crepe puts the selection toolbar above the selection, which covers the line above the one being
 * edited. It sits just below the selected text instead (Crepe's own placement is kept when there is
 * no room below). Crepe positions the bar with `top` on every update; this runs right after each one.
 */
function makeSelectionToolbarBelow(root: HTMLElement): () => void {
	const GAP = 8;
	const place = (bar: HTMLElement) => {
		if (bar.dataset.show !== "true") return;
		const selection = root.ownerDocument.defaultView?.getSelection();
		if (!selection?.rangeCount) return;
		const rects = [...selection.getRangeAt(0).getClientRects()].filter((r) => r.height > 0);
		const last = rects.at(-1);
		if (!last) return;
		const box = bar.getBoundingClientRect();
		const wanted = last.bottom + GAP;
		if (wanted + box.height > window.innerHeight - 4) return;
		const delta = wanted - box.top;
		if (Math.abs(delta) < 0.5) return;
		bar.style.top = `${(parseFloat(bar.style.top) || 0) + delta}px`;
	};
	const observer = new MutationObserver((records) => {
		for (const record of records) {
			const target = record.target as HTMLElement;
			if (target.classList?.contains("milkdown-toolbar")) place(target);
		}
	});
	observer.observe(root, {
		subtree: true,
		attributes: true,
		attributeFilter: ["style", "data-show"],
	});
	return () => observer.disconnect();
}
