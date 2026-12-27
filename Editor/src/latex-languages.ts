/**
 * In place of `@codemirror/language-data`, which would bundle every language: the editor offers LaTeX
 * only (`web/latexLanguage.ts`), as in the web interface.
 */
import { LanguageDescription, LanguageSupport, StreamLanguage } from "@codemirror/language";
import { stex } from "@codemirror/legacy-modes/mode/stex";

export const languages = [
	LanguageDescription.of({
		name: "LaTeX",
		load: async () => new LanguageSupport(StreamLanguage.define(stex)),
	}),
];
