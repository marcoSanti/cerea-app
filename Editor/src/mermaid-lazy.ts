/**
 * What `import("mermaid")` gets in the editor's bundle: the library is a file of its own, loaded with
 * the first diagram. The default export is a promise-like of it, which the caller's `then` follows.
 */
let loading: Promise<unknown> | undefined;

function load(): Promise<unknown> {
	return (loading ??= new Promise((resolve, reject) => {
		const script = document.createElement("script");
		script.src = "mermaid.js";
		script.onload = () => resolve((window as unknown as { __mermaid: unknown }).__mermaid);
		script.onerror = () => {
			loading = undefined;
			script.remove();
			reject(new Error("The diagrams could not be loaded."));
		};
		document.head.appendChild(script);
	}));
}

export default {
	then(resolve: (library: unknown) => void, reject: (err: unknown) => void) {
		load().then(resolve, reject);
	},
};
