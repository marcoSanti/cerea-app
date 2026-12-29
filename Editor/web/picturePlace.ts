/**
 * Where a pasted or dropped picture goes. It arrives only once it is stored, and by then the user may
 * have selected a word, everything or a formula, which must not be replaced: the place is taken at
 * the moment of pasting and mapped through every change since. What was selected at a paste makes way
 * only when a picture really arrives: until then the document keeps it.
 */
import { editorViewCtx } from "@milkdown/kit/core";
import type { Editor } from "@milkdown/kit/core";
import type { Node as ProseNode, NodeType } from "@milkdown/kit/prose/model";
import { closeHistory } from "@milkdown/kit/prose/history";
import { GapCursor } from "@milkdown/kit/prose/gapcursor";
import {
	AllSelection,
	NodeSelection,
	Plugin,
	PluginKey,
	Selection,
	TextSelection,
} from "@milkdown/kit/prose/state";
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
	/** What the first picture to arrive replaces: the text selected at the paste. */
	replace?: Range;
}

interface Range {
	from: number;
	to: number;
	/**
	 * Where the paste left the cursor. After selecting everything this is inside the range, yet what
	 * goes in there (typed text, another paste's picture) is new and stays: it ends the range.
	 */
	caret: number;
}

type Marks = ReadonlyMap<object, Mark>;
const key = new PluginKey<Marks>("cereaPicturePlace");

/**
 * `range` after `tr`, or nothing once the user has edited inside it or selected in it again: what is
 * there then stays, and the picture only goes in beside it.
 */
function keptRange(
	range: Range,
	tr: Transaction,
	picture: boolean,
	selection?: Selection
): Range | undefined {
	let { from, to, caret } = range;
	for (const map of tr.mapping.maps) {
		let inside = false;
		let end = to;
		map.forEach((start, stop) => {
			// A picture of another paste ends the range where it goes, typed text at the cursor.
			if (picture && start < end && stop > from) end = start;
			else if (start >= caret && start < to) end = Math.min(end, caret);
			else if (start < to && stop > from) inside = true;
		});
		if (inside) return undefined;
		from = map.map(from, 1);
		to = map.map(end, -1);
		caret = map.map(caret, -1);
	}
	if (selection && selection.from < to && selection.to > from) return undefined;
	return from < to ? { from, to, caret } : undefined;
}

export const picturePlaces = () =>
	new Plugin<Marks>({
		key,
		state: {
			init: () => new Map(),
			apply(tr, marks, before, state) {
				const set = tr.getMeta(key) as [object, Partial<Mark> | undefined][] | undefined;
				// What plugins add to a change of their own accord is not the user's.
				const touched =
					!tr.getMeta("appendedTransaction") &&
					(tr.docChanged || !state.selection.eq(before.selection));
				if (!set && ((!tr.docChanged && !touched) || !marks.size)) return marks;
				const next = new Map<object, Mark>();
				// Only a selection the user made counts, not one these places set themselves.
				const selected = !set && !state.selection.eq(before.selection);
				// Text typed where the picture was pasted comes after it.
				for (const [id, mark] of marks) {
					next.set(id, {
						at: tr.mapping.map(mark.at, -1),
						untouched: mark.untouched && !touched,
						// Only putting a picture in, or forgetting a place, carries `set` here.
						replace:
							mark.replace &&
							keptRange(mark.replace, tr, !!set, selected ? state.selection : undefined),
					});
				}
				for (const [id, mark] of set ?? []) {
					// A change names only what it changes; a new place names everything.
					if (mark) next.set(id, { ...next.get(id), ...mark } as Mark);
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
	const fits = (depth: number, from: number, to = from) =>
		$pos.node(depth).canReplaceWith(from, to, type);
	if ($pos.parent.isTextblock) {
		const depth = $pos.depth - 1;
		const index = $pos.index(depth);
		const size = $pos.parent.content.size;
		if (!size && !caretInside && fits(depth, index, index + 1)) {
			// An empty line makes way.
			tr.replaceWith($pos.before(), $pos.after(), node);
			return $pos.before();
		}
		// Also before a line the user emptied and is still on.
		if ($pos.parentOffset === 0 && (size || caretInside) && fits(depth, index)) pos = $pos.before();
		else if (
			$pos.parentOffset > 0 &&
			$pos.parentOffset < size &&
			!$pos.parent.type.spec.code &&
			fits(depth, index + 1)
		) {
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
 * The cursor goes on behind the picture: into the paragraph there, or on a new line at the document's
 * end. Elsewhere (before a heading or a code block, which typing must not join) an empty line would be
 * written as `<br />`, so the cursor stands between the blocks, and typing makes the line.
 */
function cursorBehind(tr: Transaction, after: number) {
	const next = tr.doc.nodeAt(after);
	const paragraph = tr.doc.type.schema.nodes.paragraph;
	if (!next && after === tr.doc.content.size) tr.insert(after, paragraph.create());
	tr.setSelection(
		tr.doc.nodeAt(after)?.type === paragraph
			? TextSelection.create(tr.doc, after + 1)
			: new GapCursor(tr.doc.resolve(after))
	);
}

const FORMULA = ".milkdown-latex-inline-edit";

/**
 * A formula inside a sentence is open: any change to the document draws its editor anew from the
 * document, so what was typed in it goes in with the picture, and the new editor gets the keys. If
 * the formula closes instead, the text gets them.
 */
function keepFormula(view: EditorView, tr: Transaction): (() => void) | undefined {
	const root = view.dom.closest(".milkdown") ?? view.dom.parentElement ?? view.dom;
	const box = document.activeElement?.closest(FORMULA);
	const selection = view.state.selection;
	const typed = box?.querySelector(".ProseMirror")?.textContent;
	if (!box || !root.contains(box) || typed == null) return undefined;
	if (!(selection instanceof NodeSelection) || selection.node.type.name !== "math_inline") {
		return undefined;
	}
	if (typed !== selection.node.attrs.value)
		tr.setNodeAttribute(tr.mapping.map(selection.from), "value", typed);
	const old = box.querySelector(".ProseMirror");
	const focusNew = (tries: number) => {
		const field = root.querySelector<HTMLElement>(`${FORMULA} .ProseMirror`);
		if (!field || field === old) {
			if (tries) setTimeout(() => focusNew(tries - 1), 10);
			else if (document.activeElement === document.body) view.focus();
			return;
		}
		field.focus();
		window.getSelection()?.selectAllChildren(field);
		window.getSelection()?.collapseToEnd();
	};
	return () => {
		const now = view.state.selection;
		if (now instanceof NodeSelection && now.node.type.name === "math_inline") focusNew(20);
		else view.focus();
	};
}

export interface Place {
	put(view: EditorView, node: ProseNode): void;
	done(): void;
}

/**
 * Takes the place of a paste, at once. Text that is selected stays until a picture arrives, and only
 * then makes way (a selected picture, formula or table cells stay); the caret goes to its end
 * meanwhile. A drop goes where it was let go and takes nothing.
 */
export function takePlace(editor: Editor, drop?: DragEvent): Place {
	const id = {};
	editor.action((ctx) => {
		const view = ctx.get(editorViewCtx);
		const tr = view.state.tr;
		const selection = view.state.selection;
		// A selection in the text is not what a paste into a caption or a formula is about.
		const inText = view.hasFocus() || !!document.activeElement?.closest(".cm-editor");
		const replaces =
			!drop &&
			inText &&
			!selection.empty &&
			(selection instanceof TextSelection || selection instanceof AllSelection);
		if (replaces) {
			const end = Selection.findFrom(selection.$to, -1, true);
			if (end) tr.setSelection(end);
		}
		const dropped = drop && view.posAtCoords({ left: drop.clientX, top: drop.clientY })?.pos;
		const mark: Mark = {
			// Later pastes are made at the cursor set here: they must find this place to keep their order.
			at: dropped ?? (replaces ? tr.selection.to : selection.to),
			untouched: true,
			replace: replaces
				? { from: selection.from, to: selection.to, caret: tr.selection.to }
				: undefined,
		};
		view.dispatch(tr.setMeta(key, [[id, mark]]));
	});
	return {
		put(view, node) {
			const marks = key.getState(view.state);
			const mark = marks?.get(id);
			const tr = view.state.tr;
			const { from, to, empty } = view.state.selection;
			const untouched = !!mark?.untouched;
			const replace = mark?.replace;
			const caretInside = !replace && !untouched && empty && from === mark?.at;
			if (replace) tr.deleteRange(replace.from, replace.to);
			let at = replace ? tr.mapping.map(replace.from, -1) : (mark?.at ?? to);
			if (replace) {
				// Between list items no picture fits: the next place that has text, not behind the list.
				const $at = tr.doc.resolve(at);
				const index = $at.index();
				if (!$at.parent.isTextblock && !$at.parent.canReplaceWith(index, index, node.type)) {
					at = Selection.near($at, 1).from;
				}
			}
			const start = insert(tr, at, node, caretInside);
			const after = start + node.nodeSize;
			if (untouched) cursorBehind(tr, after);
			const moved: [object, Partial<Mark>][] = [[id, { at: after, untouched, replace: undefined }]];
			// Pictures of several pastes at the very same place keep the order of the pastes.
			let later = false;
			for (const [other, its] of marks ?? []) {
				if (other === id) later = true;
				else if (its.at !== mark?.at) continue;
				else if (later) moved.push([other, { at: after, untouched: its.untouched }]);
				else if (tr.mapping.map(its.at, -1) > start) moved.push([other, { at: start }]);
			}
			const refocus = keepFormula(view, tr);
			// An undo of its own: it must not take along what was typed just before.
			closeHistory(tr).setMeta(key, moved);
			view.dispatch(untouched ? tr.scrollIntoView() : tr);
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
