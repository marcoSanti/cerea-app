// The heaviest symbols of the main thread in the text `sample` writes. Copied beside run.mjs.

/** Waiting for something to do, not work. */
const WAITING = /^(mach_msg|__psynch|__semwait|__select|kevent|__workq_kernreturn)/;

/** By the time in the symbol itself, and by the time in and under it for the app's own code. */
export function heaviest(text, name, top = 40) {
	const lines = text.split("\n");
	const graph = lines.findIndex((line) => line.startsWith("Call graph:"));
	const nodes = [];
	let main = false;
	for (const line of graph < 0 ? [] : lines.slice(graph + 1)) {
		if (line.startsWith("Total number in stack")) break;
		const found = /^( {4}[ +!:|]*)(\d+) (.*)$/.exec(line);
		if (!found) continue;
		const [, indent, count, rest] = found;
		if (indent.length === 4) {
			main = /com\.apple\.main-thread|Main Thread/.test(rest);
			continue;
		}
		if (!main) continue;
		const at = /^(.*?) {2}\(in ([^)]*)\)/.exec(rest);
		nodes.push({
			depth: indent.length,
			count: Number(count),
			symbol: at ? at[1] : rest.split("  ")[0],
			module: at ? at[2] : "?",
		});
	}
	if (!nodes.length) return `sample: no main thread in ${name}`;
	const self = new Map(), total = new Map(), path = [];
	const add = (map, node, count) => {
		const key = `${node.symbol}  (${node.module})`;
		map.set(key, (map.get(key) ?? 0) + count);
	};
	let all = 0, waiting = 0;
	for (const node of nodes) {
		while (path.length && path.at(-1).depth >= node.depth) path.pop();
		const parent = path.at(-1);
		if (parent) parent.own -= node.count;
		else all += node.count;
		node.own = node.count;
		// Counted once however deep it calls itself.
		if (!path.some((up) => up.symbol === node.symbol && up.module === node.module)) add(total, node, node.count);
		path.push(node);
	}
	for (const node of nodes) {
		if (node.own <= 0) continue;
		if (WAITING.test(node.symbol)) waiting += node.own;
		else add(self, node, node.own);
	}
	const list = (map, keep = () => true) =>
		[...map].filter(([key]) => keep(key)).sort((a, b) => b[1] - a[1]).slice(0, top)
			.map(([key, count]) => `${String(count).padStart(6)}  ${key.slice(0, 220)}`);
	return [
		`== ${name}: main thread, ${all} samples, ${waiting} of them waiting`,
		"-- heaviest by itself",
		...list(self),
		"-- the app's own, with what it calls",
		...list(total, (key) => /\((Cerea|CereaCore)[^)]*\)$/.test(key)),
	].join("\n");
}
