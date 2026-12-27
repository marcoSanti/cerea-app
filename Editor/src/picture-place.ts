/**
 * Where a pasted or dropped picture goes. It arrives only once it is stored, and by then the user may
 * have selected a word, everything or a formula, which must not be replaced: the place is taken at
 * the moment of pasting and mapped through every change since.
 */
import { editorViewCtx } from "@milkdown/kit/core";
import type { Editor } from "@milkdown/kit/core";
import type { Node as ProseNode, NodeType } from "@milkdown/kit/prose/model";
import { GapCursor } from "@milkdown/kit/prose/gapcursor";
import { NodeSelection, Plugin, PluginKey, TextSelection } from "@milkdown/kit/prose/state";
import type { Transaction } from "@milkdown/kit/prose/state";
import type { EditorView } from "@milkdown/kit/prose/view";

interface Mark {
	/** Where the next picture goes. */
	at: number;
	/**
	 * Nothing was typed or selected since the paste: the cursor then goes on behind the pictures, and
	 * otherwise stays where the user took it.
	 */
	untouched: boolean;
}

type Marks = ReadonlyMap<object, Mark>;
const key = new PluginKey<Marks>("cereaPicturePlace");

export const picturePlaces = () =>
	new Plugin<Marks>({
		key,
		state: {
			init: () => new Map(),
			apply(tr, marks, before, state) {
				const set = tr.getMeta(key) as [object, Mark | undefined][] | undefined;
				// What plugins add to a change of their own accord is not the user's.
				const touched =
					!tr.getMeta("appendedTransaction") && (tr.docChanged || !state.selection.eq(before.selection));
				if (!set && ((!tr.docChanged && !touched) || !marks.size)) return marks;
				const next = new Map<object, Mark>();
				// Text typed where the picture was pasted comes after it.
				for (const [id, mark] of marks) {
					next.set(id, {
						at: tr.mapping.map(mark.at, -1),
						untouched: mark.untouched && !touched,
					});
				}
				for (const [id, mark] of set ?? []) {
					if (mark) next.set(id, mark);
					else next.delete(id);
				}
				return next;
			},
		},
	});

/** The end of the node at the outermost table around `pos`, if it is in one. */
function behindTable(doc: ProseNode, pos: number): number | undefined {
	const $pos = doc.resolve(pos);
	for (let depth = 1; depth <= $pos.depth; depth++) {
		if ($pos.node(depth).type.spec.tableRole === "table") return $pos.after(depth);
	}
	return undefined;
}

/** Puts `node` at or behind `at`, taking nothing away; answers where it starts. */
function insert(tr: Transaction, at: number, node: ProseNode, caretInside: boolean): number {
	const type: NodeType = node.type;
	let pos = behindTable(tr.doc, at) ?? at;
	let $pos = tr.doc.resolve(pos);
	const fits = (depth: number, from: number, to = from) => $pos.node(depth).canReplaceWith(from, to, type);
	if ($pos.parent.isTextblock) {
		const depth = $pos.depth - 1;
		const index = $pos.index(depth);
		const size = $pos.parent.content.size;
		if (!size && !caretInside && fits(depth, index, index + 1)) {
			// An empty line makes way.
			tr.replaceWith($pos.before(), $pos.after(), node);
			return $pos.before();
		}
		if ($pos.parentOffset === 0 && size && fits(depth, index)) pos = $pos.before();
		else if ($pos.parentOffset > 0 && $pos.parentOffset < size && !$pos.parent.type.spec.code && fits(depth, index + 1)) {
			tr.split(pos);
			pos += 1;
		} else pos = $pos.after();
		$pos = tr.doc.resolve(pos);
	}
	// Out of whatever cannot hold it.
	while ($pos.depth && !fits($pos.depth, $pos.index())) $pos = tr.doc.resolve($pos.after());
	tr.insert($pos.pos, node);
	return $pos.pos;
}

/**
 * The cursor goes on behind the picture: into the text there, or on a new line at the document's end.
 * Elsewhere an empty line would be written as `<br />`, so the cursor stands between the blocks, and
 * typing makes the line.
 */
function cursorBehind(tr: Transaction, after: number) {
	const next = tr.doc.nodeAt(after);
	const paragraph = tr.doc.type.schema.nodes.paragraph;
	if (!next && after === tr.doc.content.size) tr.insert(after, paragraph.create());
	tr.setSelection(
		tr.doc.nodeAt(after)?.isTextblock
			? TextSelection.create(tr.doc, after + 1)
			: new GapCursor(tr.doc.resolve(after))
	);
}

const FORMULA = ".milkdown-latex-inline-edit";

/**
 * A formula inside a sentence is open: any change to the document draws its editor anew from the
 * document, so what was typed in it goes in with the picture, and the new editor gets the keys.
 */
function keepFormula(view: EditorView, tr: Transaction): (() => void) | undefined {
	const box = document.activeElement?.closest(FORMULA);
	const selection = view.state.selection;
	const typed = box?.querySelector(".ProseMirror")?.textContent;
	if (!box || typed == null || !(selection instanceof NodeSelection)) return undefined;
	if (selection.node.type.name !== "math_inline") return undefined;
	if (typed !== selection.node.attrs.value) tr.setNodeAttribute(tr.mapping.map(selection.from), "value", typed);
	const old = box.querySelector(".ProseMirror");
	const focusNew = (tries: number) => {
		const field = document.querySelector<HTMLElement>(`${FORMULA} .ProseMirror`);
		if (!field || field === old) {
			if (tries) setTimeout(() => focusNew(tries - 1), 10);
			return;
		}
		field.focus();
		window.getSelection()?.selectAllChildren(field);
		window.getSelection()?.collapseToEnd();
	};
	return () => focusNew(20);
}

export interface Place {
	put(view: EditorView, node: ProseNode): void;
	done(): void;
}

/**
 * Takes the place of a paste, at once: what is selected in the text goes now, as with any paste (a
 * selected picture or formula stays). A drop goes where it was let go and takes nothing.
 */
export function takePlace(editor: Editor, drop?: DragEvent): Place {
	const id = {};
	editor.action((ctx) => {
		const view = ctx.get(editorViewCtx);
		const tr = view.state.tr;
		const selection = view.state.selection;
		// A selection in the text is not what a paste into a caption or a formula is about.
		const inText = view.hasFocus() || !!document.activeElement?.closest(".cm-editor");
		if (!drop && inText && view.editable && !(selection instanceof NodeSelection)) tr.deleteSelection();
		const dropped = drop && view.posAtCoords({ left: drop.clientX, top: drop.clientY })?.pos;
		const at = dropped ?? tr.selection.to;
		view.dispatch(tr.setMeta(key, [[id, { at, untouched: true }]]));
	});
	return {
		put(view, node) {
			const marks = key.getState(view.state);
			const mark = marks?.get(id);
			const tr = view.state.tr;
			const { from, to, empty } = view.state.selection;
			const untouched = !!mark?.untouched;
			const caretInside = !untouched && empty && from === mark?.at;
			const start = insert(tr, mark?.at ?? to, node, caretInside);
			const after = start + node.nodeSize;
			if (untouched) cursorBehind(tr, after);
			const moved: [object, Mark][] = [[id, { at: after, untouched }]];
			// A later paste at the very same place comes after this one.
			let later = false;
			for (const [other, its] of marks ?? []) {
				if (other === id) later = true;
				else if (later && its.at === mark?.at) moved.push([other, { at: after, untouched: its.untouched }]);
			}
			const refocus = keepFormula(view, tr);
			view.dispatch(untouched ? tr.setMeta(key, moved).scrollIntoView() : tr.setMeta(key, moved));
			refocus?.();
		},
		done() {
			try {
				editor.action((ctx) => {
					const view = ctx.get(editorViewCtx);
					view.dispatch(view.state.tr.setMeta(key, [[id, undefined]]));
				});
			} catch {
				// The editor is gone, and its places with it.
			}
		},
	};
}
