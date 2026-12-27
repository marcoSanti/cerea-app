/**
 * LaTeX for the editor's code block. Choosing it as the language of a code block makes the block an
 * equation on its own line (written `$$ ... $$` in the Markdown) shown with its rendered preview.
 * Crepe lists no language unless it is given some, so without this the language list is empty.
 * The syntax colouring is CodeMirror's own LaTeX mode, loaded only when such a block is shown.
 */
import { LanguageDescription } from "@codemirror/language";

export const latexLanguage = LanguageDescription.of({
	name: "LaTeX",
	alias: ["latex", "tex"],
	extensions: ["tex", "ltx"],
	load: async () => {
		const { languages } = await import("@codemirror/language-data");
		const found = languages.find((language) => language.name === "LaTeX");
		if (!found) throw new Error("LaTeX mode missing");
		return found.load();
	},
});
