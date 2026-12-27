/**
 * Builds the document editor's page into ../Mac/Resources/Editor, which is committed: building the app
 * needs no Node. Run it through ../scripts/build-editor.sh.
 */
import { build } from "esbuild";
import { copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const out = resolve(here, "../Mac/Resources/Editor");
const at = (path) => resolve(here, path);

const replaced = (map) => ({
	name: "replaced",
	setup(build) {
		for (const [name, file] of Object.entries(map)) {
			const filter = new RegExp(`^${name.replace(/[/@.]/g, "\\$&")}$`);
			build.onResolve({ filter }, () => ({ path: at(file) }));
		}
		// Only the .woff2 of each KaTeX font: WebKit needs no other.
		build.onResolve({ filter: /\.(woff|ttf)$/ }, () => ({ path: "data:,", external: true }));
	},
});

/**
 * What the app needs other than the web interface does, made while building so that `web/` stays a
 * copy. Each text must stand in the file exactly once: a newer editor that differs stops the build.
 */
const CHANGES = [
	// Crepe's "markdown updated" writes the whole document after each pause in typing, and the app
	// asks for the text itself: it is listened to only when `onChange` is called.
	[
		`	builder.on((api) => {
		api.markdownUpdated((_ctx: Ctx, md: string) => {
			for (const fn of listeners) fn(front + md);
		});
	});
`,
		"",
	],
	[
		`		onChange: (fn) => void listeners.push(fn),`,
		`		onChange: (fn) => {
			if (!listeners.length) {
				builder.on((api) => {
					api.markdownUpdated((_ctx: Ctx, md: string) => {
						for (const listener of listeners) listener(front + md);
					});
				});
			}
			listeners.push(fn);
		},`,
	],
	// The drawn cursor is one more thing to place with every key.
	[`		featureConfigs: {
`, `		featureConfigs: {
			[Crepe.Feature.Cursor]: { virtual: false },
`],
	// A picture arrives once it is stored: it goes where it was pasted or dropped, whatever is
	// selected by then (`src/picture-place.ts`).
	[
		`				view.dispatch(view.state.tr.replaceSelectionWith(node).scrollIntoView());
`,
		`				place.put(view, node);
`,
	],
	[
		`import type { Ctx } from "@milkdown/kit/ctx";
`,
		`import type { Ctx } from "@milkdown/kit/ctx";
import { picturePlaces, takePlace, type Place } from "../src/picture-place";
`,
	],
	[
		`	await builder.create();
`,
		`	builder.editor.use($prose(picturePlaces));
	await builder.create();
`,
	],
	[
		`	const insertPictures = async (files: File[]) => {
`,
		`	const insertPictures = async (files: File[], place: Place) => {
`,
	],
	[
		`		event.preventDefault();
		event.stopPropagation();
		void insertPictures(files);
	};
	const onDragOver`,
		`		event.preventDefault();
		event.stopPropagation();
		void insertPictures(files, takePlace(builder.editor));
	};
	const onDragOver`,
	],
	[
		`		event.preventDefault();
		event.stopPropagation();
		void insertPictures(files);
	};
	const focusEditor`,
		`		event.preventDefault();
		event.stopPropagation();
		void insertPictures(files, takePlace(builder.editor, event));
	};
	const focusEditor`,
	],
	// All pictures of a paste or a drop are handed over before the first one is waited for, so that
	// leaving the document loses none; they are still placed in their order.
	[
		`		for (const file of files) {
			let src: string;
			try {
				src = await uploadChecked(file);
			} catch {
				continue;
			}
`,
		`		const handed = files.map((file) => {
			const stored = uploadChecked(file);
			stored.catch(() => {});
			return [file, stored] as const;
		});
		for (const [file, stored] of handed) {
			let src: string;
			try {
				src = await stored;
			} catch {
				continue;
			}
`,
	],
	[
		`				place.put(view, node);
			});
		}
`,
		`				place.put(view, node);
			});
		}
		place.done();
`,
	],
];
const changed = {
	name: "changed",
	setup(build) {
		build.onLoad({ filter: /[\\/]web[\\/]markdownEditor\.ts$/ }, ({ path }) => {
			let contents = readFileSync(path, "utf8");
			for (const [from, to] of CHANGES) {
				const parts = contents.split(from);
				if (parts.length !== 2) throw new Error(`web/markdownEditor.ts no longer has, once:\n${from}`);
				contents = parts.join(to);
			}
			return { contents, loader: "ts" };
		});
	},
};

rmSync(out, { recursive: true, force: true });
mkdirSync(out, { recursive: true });

const common = {
	absWorkingDir: here,
	bundle: true,
	format: "iife",
	platform: "browser",
	target: "safari17",
	minify: true,
	legalComments: "none",
	charset: "utf8",
	metafile: true,
	logLevel: "warning",
	nodePaths: [at("node_modules")],
	define: {
		"process.env.NODE_ENV": '"production"',
		__VUE_OPTIONS_API__: "true",
		__VUE_PROD_DEVTOOLS__: "false",
		__VUE_PROD_HYDRATION_MISMATCH_DETAILS__: "false",
	},
};

const editor = await build({
	...common,
	entryPoints: { editor: "src/index.ts", app: "src/app.css" },
	outdir: out,
	loader: { ".woff2": "file" },
	assetNames: "fonts/[name]",
	plugins: [changed, replaced({ mermaid: "src/mermaid-lazy.ts", "@codemirror/language-data": "src/latex-languages.ts" })],
});
const mermaid = await build({
	...common,
	entryPoints: { mermaid: "src/mermaid-global.ts" },
	outdir: out,
	plugins: [replaced({})],
});

// One style sheet: the page's reset and colours, then the editor's own.
const sheet = readFileSync(join(out, "app.css"), "utf8") + readFileSync(join(out, "editor.css"), "utf8");
writeFileSync(join(out, "editor.css"), sheet.replace(/,url\(data:,\) format\("(woff|truetype)"\)/g, ""));
rmSync(join(out, "app.css"));
copyFileSync(at("src/index.html"), join(out, "index.html"));

// The licences of everything that is in the files above.
const OSI = new Set(["MIT", "ISC", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "0BSD", "MPL-2.0", "BlueOak-1.0.0", "Unlicense"]);
// A package whose manifest says nothing and whose licence file does.
const READ = { khroma: "MIT" };
const packages = new Map();
// Packages that declare MIT and ship no licence text: the holder, to write the text out with.
const MIT_HOLDERS = { fastdom: "Wilson Page", "remark-math": "Junyoung Choi" };
const mit = (holder) => `MIT License

Copyright (c) ${holder}

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.`;
for (const input of [...Object.keys(editor.metafile.inputs), ...Object.keys(mermaid.metafile.inputs)]) {
	const found = /^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//.exec(input);
	if (found) packages.set(found[1], null);
}
const entries = new Map();
const refused = [];
for (const folder of packages.keys()) {
	const manifest = JSON.parse(readFileSync(join(here, folder, "package.json"), "utf8"));
	const license = READ[manifest.name] ?? manifest.license ?? manifest.licenses?.map((l) => l.type).join(" OR ") ?? "";
	const parts = license.replace(/[()]/g, "").split(/\s+(?:OR|AND)\s+/);
	// "A OR B" is fine when one of them is; "A AND B" needs both.
	const fine = license.includes(" OR ") ? parts.some((p) => OSI.has(p)) : parts.every((p) => OSI.has(p));
	if (!fine) refused.push(`${manifest.name}: ${license || "none"}`);
	let text = readdirSync(join(here, folder))
		.filter((name) => /^(licen[cs]e|copying|notice)/i.test(name) && statSync(join(here, folder, name)).isFile())
		.sort()
		.map((name) => readFileSync(join(here, folder, name), "utf8").replace(/\r\n/g, "\n").trim())
		.join("\n\n");
	if (!text && license === "MIT" && MIT_HOLDERS[manifest.name]) text = mit(MIT_HOLDERS[manifest.name]);
	if (!text) refused.push(`${manifest.name}: no licence text`);
	const author = typeof manifest.author === "string" ? manifest.author : manifest.author?.name;
	entries.set(`${manifest.name} ${manifest.version}`, `${license}${author ? `, ${author}` : ""}\n\n${text}`.trim());
}
if (refused.length) throw new Error(`Licences to look at:\n${refused.join("\n")}`);
// Packages with the same text are listed together.
const texts = new Map();
for (const [name, text] of [...entries].sort()) texts.set(text, [...(texts.get(text) ?? []), name]);
writeFileSync(
	join(out, "LICENSES.txt"),
	"The document editor's page holds these packages, each under its own licence.\n" +
		[...texts].map(([text, names]) => `\n${"-".repeat(72)}\n${names.join("\n")}\n\n${text}\n`).join("")
);

let total = 0;
const walk = (dir) => {
	for (const name of readdirSync(dir).sort()) {
		const path = join(dir, name);
		if (statSync(path).isDirectory()) walk(path);
		else {
			total += statSync(path).size;
			console.log(`${(statSync(path).size / 1024).toFixed(0).padStart(6)} KB  ${path.slice(out.length + 1)}`);
		}
	}
};
walk(out);
console.log(`${(total / 1024 / 1024).toFixed(2)} MB, ${entries.size} packages`);
